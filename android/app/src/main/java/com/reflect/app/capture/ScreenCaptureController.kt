package com.reflect.app.capture

import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjection
import org.webrtc.ScreenCapturerAndroid
import org.webrtc.VideoCapturer

/**
 * Encapsulates Android MediaProjection + ForegroundService lifecycle.
 * Ensures ForegroundService(mediaProjection) is active before creating the capturer.
 */
class ScreenCaptureController(private val context: Context) {
    private var capturer: ScreenCapturerAndroid? = null
    private var isStarted = false

    fun prepareAndCreateCapturer(
        resultData: Intent,
        onProjectionStopped: () -> Unit,
        onReady: (VideoCapturer) -> Unit
    ) {
        ScreenCaptureService.start(context) {
            val callback = object : MediaProjection.Callback() {
                override fun onStop() {
                    onProjectionStopped()
                }
            }
            val created = ScreenCapturerAndroid(resultData, callback).also {
                capturer = it
                isStarted = true
            }
            onReady(created)
        }
    }

    fun changeFormat(width: Int, height: Int, fps: Int) {
        if (isStarted) {
            capturer?.changeCaptureFormat(width, height, fps)
        }
    }

    fun stop() {
        if (isStarted) {
            runCatching { capturer?.stopCapture() }
            runCatching { capturer?.dispose() }
            capturer = null
            isStarted = false
        }
        ScreenCaptureService.stop(context)
    }
}
