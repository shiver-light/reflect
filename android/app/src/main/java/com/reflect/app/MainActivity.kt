package com.reflect.app

import android.content.res.Configuration
import android.media.projection.MediaProjectionManager
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.reflect.app.session.SessionManager
import com.reflect.app.ui.ReflectRoot
import com.reflect.app.ui.ReflectTheme
import org.webrtc.VideoTrack

class MainActivity : ComponentActivity() {

    private lateinit var sessionManager: SessionManager
    private var remoteTrack by mutableStateOf<VideoTrack?>(null)

    private val screenCaptureLauncher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        sessionManager.onScreenCaptureResult(result.resultCode, result.data)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        sessionManager = SessionManager(
            context = applicationContext,
            onRequestScreenCapture = {
                val mgr = getSystemService(MediaProjectionManager::class.java)
                screenCaptureLauncher.launch(mgr.createScreenCaptureIntent())
            }
        )
        sessionManager.setRemoteTrackListener { track ->
            remoteTrack = track
        }

        setContent {
            ReflectTheme {
                val uiState by sessionManager.uiState.collectAsState()
                ReflectRoot(
                    state = uiState,
                    sessionManager = sessionManager,
                    remoteTrack = remoteTrack,
                    eglBase = sessionManager.eglBase
                )
            }
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        val isLandscape = newConfig.orientation == Configuration.ORIENTATION_LANDSCAPE
        sessionManager.onOrientationChanged(isLandscape)
    }

    override fun onDestroy() {
        super.onDestroy()
        sessionManager.destroy()
    }
}
