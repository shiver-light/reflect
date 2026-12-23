package com.reflect.app.webrtc

import android.content.Context
import org.webrtc.*
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

data class ConnectionStats(
    val state: String = "new",
    val width: Int = 0,
    val height: Int = 0,
    val fps: Int = 0,
    val bitrateKbps: Int = 0,
    val rttMs: Int = 0,
    val candidateType: String = "-"
)

class PeerTransport(
    context: Context,
    private val eglBase: EglBase,
    stunUrls: List<String>,
    private val isHost: Boolean,
    private val onIceCandidate: (IceCandidate) -> Unit,
    private val onConnectionStateChange: (PeerConnection.PeerConnectionState) -> Unit,
    private val onRemoteVideoTrack: (VideoTrack) -> Unit,
    private val onRelayDetected: () -> Unit,
    private val onStats: (ConnectionStats) -> Unit
) {
    private val factory: PeerConnectionFactory
    private var peerConnection: PeerConnection? = null
    private var videoSource: VideoSource? = null
    private var localVideoTrack: VideoTrack? = null
    private var surfaceTextureHelper: SurfaceTextureHelper? = null
    private val iceLock = Any()
    private val pendingIce = mutableListOf<IceCandidate>()
    @Volatile
    private var remoteDescSet = false

    private val statsScheduler: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor()
    private var prevBytes: Long = 0
    private var prevTsMs: Double = 0.0

    init {
        PeerConnectionFactory.initialize(
            PeerConnectionFactory.InitializationOptions.builder(context.applicationContext)
                .createInitializationOptions()
        )
        Logging.enableLogToDebugOutput(Logging.Severity.LS_INFO)

        val encoderFactory = DefaultVideoEncoderFactory(eglBase.eglBaseContext, true, true)
        val decoderFactory = DefaultVideoDecoderFactory(eglBase.eglBaseContext)

        factory = PeerConnectionFactory.builder()
            .setVideoEncoderFactory(encoderFactory)
            .setVideoDecoderFactory(decoderFactory)
            .createPeerConnectionFactory()

        val validStun = stunUrls.filter { it.trim().lowercase().startsWith("stun:") }
        val iceServers = listOf(PeerConnection.IceServer.builder(validStun).createIceServer())
        val rtcConfig = PeerConnection.RTCConfiguration(iceServers).apply {
            sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN
            iceTransportsType = PeerConnection.IceTransportsType.ALL
        }

        peerConnection = factory.createPeerConnection(rtcConfig, object : PeerConnection.Observer {
            override fun onSignalingChange(p0: PeerConnection.SignalingState?) {}
            override fun onIceConnectionChange(p0: PeerConnection.IceConnectionState?) {}
            override fun onIceConnectionReceivingChange(p0: Boolean) {}
            override fun onIceGatheringChange(p0: PeerConnection.IceGatheringState?) {}
            override fun onIceCandidatesRemoved(p0: Array<out IceCandidate>?) {}
            override fun onAddStream(p0: MediaStream?) {}
            override fun onRemoveStream(p0: MediaStream?) {}
            override fun onDataChannel(p0: DataChannel?) {}
            override fun onRenegotiationNeeded() {}

            override fun onIceCandidate(candidate: IceCandidate) {
                runCatching {
                    android.util.Log.d("Reflect", "onIceCandidate: ${candidate.sdp.take(40)}")
                    if (isRelayCandidate(candidate.sdp)) return
                    onIceCandidate(candidate)
                }.onFailure { android.util.Log.e("Reflect", "onIceCandidate error", it) }
            }

            override fun onConnectionChange(newState: PeerConnection.PeerConnectionState) {
                runCatching {
                    android.util.Log.d("Reflect", "onConnectionChange: $newState")
                    onConnectionStateChange(newState)
                    if (newState == PeerConnection.PeerConnectionState.CONNECTED) {
                        startStatsLoop()
                    }
                }.onFailure { android.util.Log.e("Reflect", "onConnectionChange error", it) }
            }

            override fun onTrack(transceiver: RtpTransceiver?) {
                runCatching {
                    val track = transceiver?.receiver?.track()
                    android.util.Log.d("Reflect", "onTrack: $track")
                    if (track is VideoTrack) {
                        onRemoteVideoTrack(track)
                    }
                }.onFailure { android.util.Log.e("Reflect", "onTrack error", it) }
            }
        })

        if (!isHost) {
            peerConnection?.addTransceiver(
                MediaStreamTrack.MediaType.MEDIA_TYPE_VIDEO,
                RtpTransceiver.RtpTransceiverInit(RtpTransceiver.RtpTransceiverDirection.RECV_ONLY)
            )
        }
    }

    fun attachScreenCapturer(context: Context, capturer: VideoCapturer, width: Int = 1280, height: Int = 720, fps: Int = 30) {
        surfaceTextureHelper = SurfaceTextureHelper.create("ReflectCaptureThread", eglBase.eglBaseContext)
        videoSource = factory.createVideoSource(true)
        capturer.initialize(surfaceTextureHelper, context.applicationContext, videoSource?.capturerObserver)
        capturer.startCapture(width, height, fps)

        localVideoTrack = factory.createVideoTrack("reflect_screen_v0", videoSource)
        localVideoTrack?.setEnabled(true)
        val sender = peerConnection?.addTrack(localVideoTrack, listOf("reflect_stream"))

        sender?.parameters?.let { params ->
            params.encodings.forEach { enc ->
                enc.maxBitrateBps = 2_500_000
                enc.minBitrateBps = 400_000
                enc.maxFramerate = fps
            }
            sender.parameters = params
        }
    }

    fun createOffer(onSdpReady: (String) -> Unit, onError: (String) -> Unit) {
        val constraints = MediaConstraints().apply {
            mandatory.add(MediaConstraints.KeyValuePair("OfferToReceiveVideo", "false"))
            mandatory.add(MediaConstraints.KeyValuePair("OfferToReceiveAudio", "false"))
        }
        peerConnection?.createOffer(object : SdpObserver {
            override fun onCreateSuccess(desc: SessionDescription) {
                peerConnection?.setLocalDescription(simpleObserver({ onSdpReady(desc.description) }, onError), desc)
            }
            override fun onSetSuccess() {}
            override fun onCreateFailure(err: String?) { onError(err ?: "createOffer failed") }
            override fun onSetFailure(err: String?) { onError(err ?: "setLocalDescription failed") }
        }, constraints)
    }

    fun handleOffer(sdp: String, onAnswerReady: (String) -> Unit, onError: (String) -> Unit) {
        val offer = SessionDescription(SessionDescription.Type.OFFER, sdp)
        peerConnection?.setRemoteDescription(simpleObserver({
            flushPendingIce()
            val constraints = MediaConstraints()
            peerConnection?.createAnswer(object : SdpObserver {
                override fun onCreateSuccess(desc: SessionDescription) {
                    peerConnection?.setLocalDescription(simpleObserver({ onAnswerReady(desc.description) }, onError), desc)
                }
                override fun onSetSuccess() {}
                override fun onCreateFailure(err: String?) { onError(err ?: "createAnswer failed") }
                override fun onSetFailure(err: String?) { onError(err ?: "setLocalDescription failed") }
            }, constraints)
        }, onError), offer)
    }

    fun handleAnswer(sdp: String, onError: (String) -> Unit) {
        val answer = SessionDescription(SessionDescription.Type.ANSWER, sdp)
        peerConnection?.setRemoteDescription(simpleObserver({
            flushPendingIce()
        }, onError), answer)
    }

    fun addRemoteIce(candidate: IceCandidate) {
        if (isRelayCandidate(candidate.sdp)) {
            onRelayDetected()
            return
        }
        synchronized(iceLock) {
            if (!remoteDescSet) {
                pendingIce.add(candidate)
                return
            }
        }
        peerConnection?.addIceCandidate(candidate)
    }

    private fun flushPendingIce() {
        val toAdd: List<IceCandidate>
        synchronized(iceLock) {
            remoteDescSet = true
            toAdd = pendingIce.toList()
            pendingIce.clear()
        }
        toAdd.forEach { peerConnection?.addIceCandidate(it) }
    }

    private fun startStatsLoop() {
        statsScheduler.scheduleAtFixedRate({
            peerConnection?.getStats { report ->
                var width = 0
                var height = 0
                var fps = 0
                var bitrateKbps = 0
                var rttMs = 0
                var candType = "-"

                val localCandidates = mutableMapOf<String, String>()
                var selectedPairId: String? = null

                report.statsMap.values.forEach { stat ->
                    when (stat.type) {
                        "local-candidate" -> {
                            localCandidates[stat.id] = stat.members["candidateType"]?.toString() ?: "unknown"
                        }
                        "transport" -> {
                            selectedPairId = stat.members["selectedCandidatePairId"]?.toString()
                        }
                        "outbound-rtp", "inbound-rtp" -> {
                            val kind = stat.members["kind"]?.toString()
                            if (kind == "video") {
                                width = (stat.members["frameWidth"] as? Number)?.toInt() ?: width
                                height = (stat.members["frameHeight"] as? Number)?.toInt() ?: height
                                fps = (stat.members["framesPerSecond"] as? Number)?.toInt() ?: fps
                                val bytes = ((stat.members["bytesSent"] ?: stat.members["bytesReceived"]) as? Number)?.toLong() ?: 0L
                                val ts = stat.timestampUs / 1000.0
                                if (prevTsMs > 0 && ts > prevTsMs) {
                                    bitrateKbps = (((bytes - prevBytes) * 8) / (ts - prevTsMs)).toInt()
                                }
                                prevBytes = bytes
                                prevTsMs = ts
                            }
                        }
                    }
                }

                report.statsMap.values.forEach { stat ->
                    if (stat.type == "candidate-pair" &&
                        ((selectedPairId != null && stat.id == selectedPairId) ||
                            (stat.members["nominated"] == true && stat.members["state"] == "succeeded"))
                    ) {
                        val rttSec = (stat.members["currentRoundTripTime"] as? Number)?.toDouble() ?: 0.0
                        rttMs = (rttSec * 1000).toInt()
                        val localId = stat.members["localCandidateId"]?.toString()
                        candType = localCandidates[localId] ?: "direct"
                        if (candType == "relay") {
                            onRelayDetected()
                        }
                    }
                }

                onStats(
                    ConnectionStats(
                        state = peerConnection?.connectionState()?.name ?: "UNKNOWN",
                        width = width,
                        height = height,
                        fps = fps,
                        bitrateKbps = bitrateKbps,
                        rttMs = rttMs,
                        candidateType = candType
                    )
                )
            }
        }, 1, 1, TimeUnit.SECONDS)
    }

    fun dispose() {
        statsScheduler.shutdownNow()
        runCatching { localVideoTrack?.dispose() }
        runCatching { videoSource?.dispose() }
        runCatching { surfaceTextureHelper?.dispose() }
        runCatching { peerConnection?.close() }
        runCatching { peerConnection?.dispose() }
        runCatching { factory.dispose() }
        peerConnection = null
        localVideoTrack = null
        videoSource = null
        surfaceTextureHelper = null
    }

    companion object {
        fun isRelayCandidate(sdp: String): Boolean {
            val lower = sdp.lowercase()
            return lower.contains(" typ relay") || lower.startsWith("typ relay")
        }

        private fun simpleObserver(onOk: () -> Unit, onErr: (String) -> Unit) = object : SdpObserver {
            override fun onCreateSuccess(p0: SessionDescription?) {}
            override fun onSetSuccess() = onOk()
            override fun onCreateFailure(err: String?) = onErr(err ?: "SDP create failure")
            override fun onSetFailure(err: String?) = onErr(err ?: "SDP set failure")
        }
    }
}
