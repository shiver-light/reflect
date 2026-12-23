package com.reflect.app.ui

import android.view.ViewGroup
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import com.reflect.app.session.AppScreen
import com.reflect.app.session.ReflectUiState
import com.reflect.app.session.SessionManager
import org.webrtc.EglBase
import org.webrtc.RendererCommon
import org.webrtc.SurfaceViewRenderer
import org.webrtc.VideoTrack

@Composable
fun ReflectRoot(
    state: ReflectUiState,
    sessionManager: SessionManager,
    remoteTrack: VideoTrack?,
    eglBase: EglBase
) {
    Surface(
        modifier = Modifier.fillMaxSize(),
        color = MaterialTheme.colorScheme.background
    ) {
        when (state.screen) {
            AppScreen.HOME -> HomeScreen(
                onShare = { sessionManager.startHostSession() },
                onWatch = { sessionManager.navigate(AppScreen.JOIN_CODE) },
                onSettings = { sessionManager.navigate(AppScreen.SETTINGS) }
            )
            AppScreen.SHARE_WAITING -> ShareWaitingScreen(
                state = state,
                onCancel = { sessionManager.endSession("user_cancelled") },
                onConfirmViewer = { accepted -> sessionManager.respondToJoinRequest(accepted) }
            )
            AppScreen.JOIN_CODE -> JoinCodeScreen(
                errorText = state.errorText,
                onBack = { sessionManager.navigate(AppScreen.HOME) },
                onConnect = { code -> sessionManager.startViewerSession(code, isToken = false) }
            )
            AppScreen.CONNECTING -> ConnectingScreen(
                statusText = state.statusText,
                errorText = state.errorText,
                onCancel = { sessionManager.endSession("user_cancelled") }
            )
            AppScreen.SHARING -> SharingScreen(
                state = state,
                onStop = { sessionManager.endSession("user_ended") }
            )
            AppScreen.VIEWER -> ViewerScreen(
                state = state,
                remoteTrack = remoteTrack,
                eglBase = eglBase,
                onToggleStats = { sessionManager.toggleStats() },
                onDisconnect = { sessionManager.endSession("user_ended") }
            )
            AppScreen.SETTINGS -> SettingsScreen(
                wsUrl = state.wsUrl,
                stunUrl = state.stunUrl,
                errorText = state.errorText,
                onBack = { sessionManager.navigate(AppScreen.HOME) },
                onSave = { ws, stun -> sessionManager.updateSettings(ws, stun) }
            )
        }
    }
}

@Composable
private fun HomeScreen(onShare: () -> Unit, onWatch: () -> Unit, onSettings: () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(24.dp),
        verticalArrangement = Arrangement.SpaceBetween
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text("Reflect · 映", fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
            TextButton(onClick = onSettings) { Text("Settings") }
        }

        Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Button(
                onClick = onShare,
                modifier = Modifier.fillMaxWidth().height(54.dp),
                shape = RoundedCornerShape(10.dp)
            ) {
                Text("Share Screen", fontSize = 16.sp, fontWeight = FontWeight.Medium)
            }
            OutlinedButton(
                onClick = onWatch,
                modifier = Modifier.fillMaxWidth().height(54.dp),
                shape = RoundedCornerShape(10.dp),
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
            ) {
                Text("Watch Screen", fontSize = 16.sp, fontWeight = FontWeight.Medium)
            }
        }

        Text(
            "1-to-1 P2P via WebRTC · STUN-only · No Relay",
            fontSize = 12.sp,
            color = Color(0xFF737373)
        )
    }
}

@Composable
private fun ShareWaitingScreen(
    state: ReflectUiState,
    onCancel: () -> Unit,
    onConfirmViewer: (Boolean) -> Unit
) {
    val clipboard = LocalClipboardManager.current
    val qrBitmap = remember(state.shareLink) { QrHelper.generate(state.shareLink) }

    Column(
        modifier = Modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.SpaceBetween,
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Text("Share Screen", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)

        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Text(
                text = if (state.code.isEmpty()) "------" else state.code,
                fontFamily = FontFamily.Monospace,
                fontSize = 36.sp,
                letterSpacing = 6.sp,
                fontWeight = FontWeight.Bold
            )
            if (qrBitmap != null) {
                Image(
                    bitmap = qrBitmap.asImageBitmap(),
                    contentDescription = "Session QR",
                    modifier = Modifier.size(180.dp).background(Color.White).padding(8.dp)
                )
            }
            Text(state.statusText, color = Color(0xFF8A8A8A), fontSize = 14.sp)
            if (state.errorText.isNotEmpty()) {
                Text(state.errorText, color = MaterialTheme.colorScheme.error, fontSize = 13.sp)
            }
            if (state.shareLink.isNotEmpty()) {
                OutlinedButton(onClick = { clipboard.setText(AnnotatedString(state.shareLink)) }) {
                    Text("Copy Share Link")
                }
            }
        }

        OutlinedButton(onClick = onCancel, modifier = Modifier.fillMaxWidth()) {
            Text("Cancel")
        }
    }

    if (state.pendingJoin != null) {
        AlertDialog(
            onDismissRequest = { onConfirmViewer(false) },
            title = { Text("Viewer Request") },
            text = {
                Text("${state.pendingJoin.viewerLabel} wants to view your screen directly over P2P.")
            },
            confirmButton = {
                Button(onClick = { onConfirmViewer(true) }) { Text("Accept & Share") }
            },
            dismissButton = {
                TextButton(onClick = { onConfirmViewer(false) }) { Text("Decline") }
            }
        )
    }
}

@Composable
private fun JoinCodeScreen(errorText: String, onBack: () -> Unit, onConnect: (String) -> Unit) {
    var code by remember { mutableStateOf("") }
    Column(
        modifier = Modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Text("Enter 6-Digit Code", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
        Spacer(Modifier.height(16.dp))
        OutlinedTextField(
            value = code,
            onValueChange = { if (it.length <= 6) code = it.filter(Char::isDigit) },
            singleLine = true,
            placeholder = { Text("000000") },
            modifier = Modifier.fillMaxWidth()
        )
        if (errorText.isNotEmpty()) {
            Spacer(Modifier.height(8.dp))
            Text(errorText, color = MaterialTheme.colorScheme.error, fontSize = 13.sp)
        }
        Spacer(Modifier.height(16.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.fillMaxWidth()) {
            OutlinedButton(onClick = onBack, modifier = Modifier.weight(1f)) { Text("Back") }
            Button(
                onClick = { onConnect(code) },
                enabled = code.length == 6,
                modifier = Modifier.weight(1f)
            ) { Text("Connect") }
        }
    }
}

@Composable
private fun ConnectingScreen(statusText: String, errorText: String, onCancel: () -> Unit) {
    Column(
        modifier = Modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        if (errorText.isEmpty()) {
            CircularProgressIndicator(color = Color.White, strokeWidth = 2.dp)
            Spacer(Modifier.height(16.dp))
            Text(statusText, fontSize = 15.sp)
        } else {
            Text("Connection Failed", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(8.dp))
            Text(errorText, color = MaterialTheme.colorScheme.error, fontSize = 14.sp)
        }
        Spacer(Modifier.height(24.dp))
        OutlinedButton(onClick = onCancel) { Text(if (errorText.isEmpty()) "Cancel" else "Back") }
    }
}

@Composable
private fun SharingScreen(state: ReflectUiState, onStop: () -> Unit) {
    Column(
        modifier = Modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.SpaceBetween,
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Text("Sharing Screen (P2P)", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)

        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(state.statusText, color = Color(0xFF22C55E), fontFamily = FontFamily.Monospace)
            Text(
                "${state.stats.width}x${state.stats.height} · ${state.stats.fps}fps · ${state.stats.bitrateKbps}kbps · ${state.stats.rttMs}ms",
                fontFamily = FontFamily.Monospace,
                fontSize = 13.sp,
                color = Color(0xFF8A8A8A)
            )
            Text("ICE: ${state.stats.candidateType}", fontFamily = FontFamily.Monospace, fontSize = 12.sp, color = Color(0xFF737373))
        }

        Button(
            onClick = onStop,
            colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error),
            modifier = Modifier.fillMaxWidth().height(50.dp)
        ) {
            Text("Stop Sharing", color = Color.White)
        }
    }
}

@Composable
private fun ViewerScreen(
    state: ReflectUiState,
    remoteTrack: VideoTrack?,
    eglBase: EglBase,
    onToggleStats: () -> Unit,
    onDisconnect: () -> Unit
) {
    Box(
        modifier = Modifier.fillMaxSize().background(Color.Black),
        contentAlignment = Alignment.Center
    ) {
        AndroidView(
            modifier = Modifier.wrapContentSize(),
            factory = { ctx ->
                SurfaceViewRenderer(ctx).apply {
                    layoutParams = ViewGroup.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT,
                        ViewGroup.LayoutParams.WRAP_CONTENT
                    )
                    init(eglBase.eglBaseContext, null)
                    setScalingType(RendererCommon.ScalingType.SCALE_ASPECT_FIT)
                    setEnableHardwareScaler(true)
                }
            },
            update = { renderer ->
                val attached = renderer.tag as? VideoTrack
                if (attached !== remoteTrack) {
                    attached?.removeSink(renderer)
                    remoteTrack?.addSink(renderer)
                    renderer.tag = remoteTrack
                }
            }
        )

        Row(
            modifier = Modifier.fillMaxWidth().padding(14.dp).align(Alignment.TopCenter),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically
        ) {
            Surface(color = Color(0xCC0A0A0A), shape = RoundedCornerShape(8.dp)) {
                Text(
                    text = if (state.showStats) {
                        "${state.stats.width}x${state.stats.height} · ${state.stats.fps}fps · ${state.stats.bitrateKbps}kbps · ${state.stats.rttMs}ms"
                    } else {
                        "P2P Live"
                    },
                    modifier = Modifier.padding(horizontal = 10.dp, vertical = 6.dp),
                    fontFamily = FontFamily.Monospace,
                    fontSize = 12.sp
                )
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                OutlinedButton(onClick = onToggleStats) { Text("Stats") }
                OutlinedButton(onClick = onDisconnect) { Text("Disconnect") }
            }
        }
    }
}

@Composable
private fun SettingsScreen(
    wsUrl: String,
    stunUrl: String,
    errorText: String,
    onBack: () -> Unit,
    onSave: (String, String) -> Unit
) {
    var ws by remember { mutableStateOf(wsUrl) }
    var stun by remember { mutableStateOf(stunUrl) }

    Column(
        modifier = Modifier.fillMaxSize().padding(24.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text("Settings", fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
        OutlinedTextField(value = ws, onValueChange = { ws = it }, label = { Text("Signaling WebSocket URL") }, modifier = Modifier.fillMaxWidth())
        OutlinedTextField(value = stun, onValueChange = { stun = it }, label = { Text("STUN URL (STUN-only)") }, modifier = Modifier.fillMaxWidth())
        if (errorText.isNotEmpty()) {
            Text(errorText, color = MaterialTheme.colorScheme.error, fontSize = 13.sp)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.fillMaxWidth()) {
            OutlinedButton(onClick = onBack, modifier = Modifier.weight(1f)) { Text("Back") }
            Button(onClick = { onSave(ws, stun) }, modifier = Modifier.weight(1f)) { Text("Save") }
        }
    }
}
