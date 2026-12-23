package com.reflect.app.session

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import com.reflect.app.capture.ScreenCaptureController
import com.reflect.app.signaling.SignalingClient
import com.reflect.app.webrtc.ConnectionStats
import com.reflect.app.webrtc.PeerTransport
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONObject
import org.webrtc.EglBase
import org.webrtc.IceCandidate
import org.webrtc.PeerConnection
import org.webrtc.VideoTrack

enum class AppScreen {
    HOME,
    SHARE_WAITING,
    JOIN_CODE,
    CONNECTING,
    SHARING,
    VIEWER,
    SETTINGS
}

data class PendingJoinRequest(
    val viewerId: String,
    val viewerLabel: String
)

data class ReflectUiState(
    val screen: AppScreen = AppScreen.HOME,
    val isHost: Boolean = false,
    val wsUrl: String = "ws://43.142.245.121:3000/ws",
    val stunUrl: String = "stun:43.142.245.121:3478",
    val code: String = "",
    val shareLink: String = "",
    val statusText: String = "",
    val errorText: String = "",
    val pendingJoin: PendingJoinRequest? = null,
    val stats: ConnectionStats = ConnectionStats(),
    val showStats: Boolean = false
)

class SessionManager(
    private val context: Context,
    private val onRequestScreenCapture: () -> Unit
) {
    private val _uiState = MutableStateFlow(ReflectUiState())
    val uiState: StateFlow<ReflectUiState> = _uiState.asStateFlow()

    val eglBase: EglBase = EglBase.create()
    private val captureController = ScreenCaptureController(context)
    private var signaling: SignalingClient? = null
    private var transport: PeerTransport? = null

    private var sessionId: String = ""
    private var peerSecret: String = ""
    private var iceServers: List<String> = listOf("stun:43.142.245.121:3478")
    private var reconnectAttempts = 0
    private val mainHandler = Handler(Looper.getMainLooper())
    private var remoteTrackCallback: ((VideoTrack) -> Unit)? = null

    fun setRemoteTrackListener(listener: (VideoTrack) -> Unit) {
        remoteTrackCallback = listener
    }

    fun navigate(screen: AppScreen) {
        _uiState.value = _uiState.value.copy(screen = screen, errorText = "")
    }

    fun updateSettings(wsUrl: String, stunUrl: String) {
        if (!stunUrl.trim().lowercase().startsWith("stun:")) {
            _uiState.value = _uiState.value.copy(errorText = "Only stun: URLs are allowed (TURN forbidden).")
            return
        }
        _uiState.value = _uiState.value.copy(
            wsUrl = wsUrl.trim(),
            stunUrl = stunUrl.trim(),
            errorText = "",
            screen = AppScreen.HOME
        )
    }

    fun startHostSession() {
        cleanupSession(keepScreen = false)
        _uiState.value = _uiState.value.copy(
            isHost = true,
            screen = AppScreen.SHARE_WAITING,
            statusText = "Creating session...",
            errorText = ""
        )
        connectSignaling(isHost = true, joinCode = null, joinToken = null)
    }

    fun startViewerSession(codeOrToken: String, isToken: Boolean = false) {
        cleanupSession(keepScreen = false)
        _uiState.value = _uiState.value.copy(
            isHost = false,
            screen = AppScreen.CONNECTING,
            statusText = "Connecting to signaling...",
            errorText = ""
        )
        connectSignaling(
            isHost = false,
            joinCode = if (isToken) null else codeOrToken.trim(),
            joinToken = if (isToken) codeOrToken.trim() else null
        )
    }

    fun respondToJoinRequest(accepted: Boolean) {
        val req = _uiState.value.pendingJoin ?: return
        _uiState.value = _uiState.value.copy(pendingJoin = null)
        signaling?.send(
            "confirm_viewer",
            JSONObject().apply {
                put("viewerId", req.viewerId)
                put("accepted", accepted)
            },
            sessionId
        )
    }

    fun onScreenCaptureResult(resultCode: Int, data: Intent?) {
        if (resultCode != android.app.Activity.RESULT_OK || data == null) {
            _uiState.value = _uiState.value.copy(
                screen = AppScreen.CONNECTING,
                errorText = "Screen capture permission denied."
            )
            endSession("permission_denied")
            return
        }

        captureController.prepareAndCreateCapturer(
            resultData = data,
            onProjectionStopped = {
                mainHandler.post { endSession("system_stopped") }
            },
            onReady = { capturer ->
                val (w, h) = computeCaptureSize()
                android.util.Log.d("Reflect", "Foreground service ready, attaching ScreenCapturerAndroid ${w}x${h}")
                transport?.attachScreenCapturer(context, capturer, w, h, 30)
                transport?.createOffer(
                    onSdpReady = { sdp ->
                        android.util.Log.d("Reflect", "Sending signal_offer len=${sdp.length}")
                        signaling?.send("signal_offer", JSONObject().put("sdp", sdp), sessionId)
                    },
                    onError = { err ->
                        android.util.Log.e("Reflect", "createOffer error: $err")
                        mainHandler.post {
                            _uiState.value = _uiState.value.copy(errorText = err)
                            endSession("offer_failed")
                        }
                    }
                )
            }
        )
    }

    fun onOrientationChanged(isLandscape: Boolean) {
        val (w, h) = computeCaptureSize(forceLandscape = isLandscape)
        captureController.changeFormat(w, h, 30)
    }

    private fun computeCaptureSize(forceLandscape: Boolean? = null): Pair<Int, Int> {
        val dm = context.resources.displayMetrics
        val rawW = dm.widthPixels
        val rawH = dm.heightPixels
        val shortSide = minOf(rawW, rawH).coerceAtLeast(1)
        val longSide = maxOf(rawW, rawH).coerceAtLeast(1)
        val scale = minOf(1.0, 720.0 / shortSide)
        val scaledShort = ((shortSide * scale).toInt() and 1.inv()).coerceAtLeast(2)
        val scaledLong = ((longSide * scale).toInt() and 1.inv()).coerceAtLeast(2)
        val landscape = forceLandscape ?: (rawW > rawH)
        return if (landscape) scaledLong to scaledShort else scaledShort to scaledLong
    }

    fun toggleStats() {
        _uiState.value = _uiState.value.copy(showStats = !_uiState.value.showStats)
    }

    fun endSession(reason: String = "user_ended") {
        if (sessionId.isNotEmpty()) {
            signaling?.send("end_session", JSONObject().put("reason", reason), sessionId)
        }
        cleanupSession(keepScreen = false)
        _uiState.value = _uiState.value.copy(screen = AppScreen.HOME, statusText = "")
    }

    private fun connectSignaling(isHost: Boolean, joinCode: String?, joinToken: String?) {
        signaling = SignalingClient(
            url = _uiState.value.wsUrl,
            onMessage = { type, sid, payload -> handleSignalMessage(type, sid, payload) },
            onOpen = {
                if (reconnectAttempts > 0 && sessionId.isNotEmpty() && peerSecret.isNotEmpty()) {
                    signaling?.send(
                        "rejoin_session",
                        JSONObject().apply {
                            put("sessionId", sessionId)
                            put("role", if (isHost) "host" else "viewer")
                            put("peerSecret", peerSecret)
                        }
                    )
                } else if (isHost) {
                    signaling?.send("create_session", JSONObject().put("deviceName", Build.MODEL))
                } else {
                    signaling?.send(
                        "join_session",
                        JSONObject().apply {
                            if (!joinCode.isNullOrEmpty()) put("code", joinCode)
                            if (!joinToken.isNullOrEmpty()) put("token", joinToken)
                            put("viewerLabel", Build.MODEL)
                        }
                    )
                }
            },
            onClosed = { clean ->
                if (clean) return@SignalingClient
                if (sessionId.isEmpty()) {
                    _uiState.value = _uiState.value.copy(
                        statusText = "Connection failed",
                        errorText = "Unable to reach signaling server."
                    )
                    cleanupSession(keepScreen = true)
                } else if (reconnectAttempts < 3 && peerSecret.isNotEmpty()) {
                    reconnectAttempts++
                    _uiState.value = _uiState.value.copy(statusText = "Reconnecting ($reconnectAttempts/3)...")
                    mainHandler.postDelayed({ signaling?.connect() }, 2000)
                } else {
                    _uiState.value = _uiState.value.copy(errorText = "Signaling connection lost.")
                    cleanupSession(keepScreen = true)
                }
            }
        )
        signaling?.connect()
    }

    private fun handleSignalMessage(type: String, sid: String?, payload: JSONObject) {
        android.util.Log.d("Reflect", "WS recv type=$type sid=$sid")
        when (type) {
            "session_created" -> {
                sessionId = payload.optString("sessionId")
                peerSecret = payload.optString("peerSecret")
                val code = payload.optString("code")
                val token = payload.optString("token")
                iceServers = parseIceServers(payload)
                _uiState.value = _uiState.value.copy(
                    code = code,
                    shareLink = "https://reflect.shiverlight.date/?token=$token",
                    statusText = "Waiting for viewer..."
                )
            }
            "join_requested" -> {
                _uiState.value = _uiState.value.copy(
                    pendingJoin = PendingJoinRequest(
                        viewerId = payload.optString("viewerId"),
                        viewerLabel = payload.optString("viewerLabel", "Viewer")
                    )
                )
            }
            "join_pending" -> {
                sessionId = payload.optString("sessionId", sid ?: "")
                peerSecret = payload.optString("peerSecret")
                val hostLabel = payload.optString("hostLabel", "Host")
                _uiState.value = _uiState.value.copy(statusText = "Waiting for $hostLabel to accept...")
            }
            "join_rejected" -> {
                _uiState.value = _uiState.value.copy(errorText = "Host declined join request.")
                cleanupSession(keepScreen = true)
            }
            "session_ready" -> {
                sessionId = payload.optString("sessionId", sid ?: sessionId)
                iceServers = parseIceServers(payload)
                initTransport(_uiState.value.isHost)
                if (_uiState.value.isHost) {
                    _uiState.value = _uiState.value.copy(screen = AppScreen.SHARING, statusText = "Authorizing screen capture...")
                    onRequestScreenCapture()
                } else {
                    _uiState.value = _uiState.value.copy(screen = AppScreen.CONNECTING, statusText = "Establishing P2P connection...")
                }
            }
            "signal_offer" -> {
                val sdp = payload.optString("sdp")
                transport?.handleOffer(
                    sdp = sdp,
                    onAnswerReady = { ans ->
                        signaling?.send("signal_answer", JSONObject().put("sdp", ans), sessionId)
                    },
                    onError = { err ->
                        mainHandler.post {
                            _uiState.value = _uiState.value.copy(errorText = err)
                            cleanupSession(keepScreen = true)
                        }
                    }
                )
            }
            "signal_answer" -> {
                val sdp = payload.optString("sdp")
                transport?.handleAnswer(sdp) { err ->
                    mainHandler.post {
                        _uiState.value = _uiState.value.copy(errorText = err)
                        cleanupSession(keepScreen = true)
                    }
                }
            }
            "signal_ice" -> {
                val cand = payload.optString("candidate")
                val sdpMid = payload.optString("sdpMid", "")
                val idx = payload.optInt("sdpMLineIndex", 0)
                transport?.addRemoteIce(IceCandidate(sdpMid, idx, cand))
            }
            "session_ended" -> {
                cleanupSession(keepScreen = false)
                _uiState.value = _uiState.value.copy(screen = AppScreen.HOME, statusText = "")
            }
            "error" -> {
                val code = payload.optString("code")
                val msg = payload.optString("message")
                _uiState.value = _uiState.value.copy(errorText = "$code: $msg")
                cleanupSession(keepScreen = true)
            }
        }
    }

    private fun initTransport(isHost: Boolean) {
        transport?.dispose()
        transport = PeerTransport(
            context = context,
            eglBase = eglBase,
            stunUrls = iceServers,
            isHost = isHost,
            onIceCandidate = { cand ->
                signaling?.send(
                    "signal_ice",
                    JSONObject().apply {
                        put("candidate", cand.sdp)
                        put("sdpMid", cand.sdpMid)
                        put("sdpMLineIndex", cand.sdpMLineIndex)
                    },
                    sessionId
                )
            },
            onConnectionStateChange = { pcState ->
                mainHandler.post {
                    when (pcState) {
                        PeerConnection.PeerConnectionState.CONNECTED -> {
                            _uiState.value = _uiState.value.copy(
                                screen = if (isHost) AppScreen.SHARING else AppScreen.VIEWER,
                                statusText = "P2P Connected"
                            )
                        }
                        PeerConnection.PeerConnectionState.FAILED -> {
                            _uiState.value = _uiState.value.copy(
                                screen = AppScreen.CONNECTING,
                                errorText = "Direct P2P connection failed (relay disabled)."
                            )
                            endSession("p2p_failed")
                        }
                        PeerConnection.PeerConnectionState.DISCONNECTED -> {
                            _uiState.value = _uiState.value.copy(statusText = "Reconnecting P2P...")
                        }
                        else -> Unit
                    }
                }
            },
            onRemoteVideoTrack = { track ->
                mainHandler.post { remoteTrackCallback?.invoke(track) }
            },
            onRelayDetected = {
                mainHandler.post {
                    _uiState.value = _uiState.value.copy(errorText = "Relay ICE candidate rejected.")
                    endSession("relay_forbidden")
                }
            },
            onStats = { stats ->
                mainHandler.post { _uiState.value = _uiState.value.copy(stats = stats) }
            }
        )
    }

    private fun parseIceServers(payload: JSONObject): List<String> {
        val arr = payload.optJSONArray("iceServers") ?: return listOf(_uiState.value.stunUrl)
        val out = mutableListOf<String>()
        for (i in 0 until arr.length()) {
            val urls = arr.optJSONObject(i)?.optJSONArray("urls") ?: continue
            for (j in 0 until urls.length()) {
                val u = urls.optString(j)
                if (u.lowercase().startsWith("stun:")) out.add(u)
            }
        }
        return if (out.isEmpty()) listOf(_uiState.value.stunUrl) else out
    }

    private fun cleanupSession(keepScreen: Boolean) {
        captureController.stop()
        transport?.dispose()
        transport = null
        signaling?.close()
        signaling = null
        sessionId = ""
        peerSecret = ""
        reconnectAttempts = 0
        if (!keepScreen) {
            _uiState.value = _uiState.value.copy(pendingJoin = null, code = "", shareLink = "")
        }
    }

    fun destroy() {
        cleanupSession(keepScreen = false)
        eglBase.release()
    }
}
