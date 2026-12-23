package com.reflect.app.signaling

import android.os.Handler
import android.os.Looper
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject
import java.util.concurrent.TimeUnit

class SignalingClient(
    private val url: String,
    private val onMessage: (type: String, sessionId: String?, payload: JSONObject) -> Unit,
    private val onOpen: () -> Unit,
    private val onClosed: (clean: Boolean) -> Unit
) {
    private val client = OkHttpClient.Builder()
        .readTimeout(0, TimeUnit.MILLISECONDS)
        .pingInterval(15, TimeUnit.SECONDS)
        .build()

    private val mainHandler = Handler(Looper.getMainLooper())
    private var webSocket: WebSocket? = null
    private var closedByUser = false

    fun connect() {
        closedByUser = false
        val request = Request.Builder().url(url).build()
        webSocket = client.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                mainHandler.post { onOpen() }
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                runCatching {
                    val obj = JSONObject(text)
                    val type = obj.optString("type")
                    val sessionId = if (obj.has("sessionId")) obj.optString("sessionId") else null
                    val payload = obj.optJSONObject("payload") ?: JSONObject()
                    mainHandler.post { onMessage(type, sessionId, payload) }
                }
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                mainHandler.post { onClosed(closedByUser) }
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                mainHandler.post { onClosed(closedByUser) }
            }
        })
    }

    fun send(type: String, payload: JSONObject = JSONObject(), sessionId: String? = null) {
        val env = JSONObject().apply {
            put("type", type)
            if (!sessionId.isNullOrEmpty()) put("sessionId", sessionId)
            put("payload", payload)
        }
        webSocket?.send(env.toString())
    }

    fun close() {
        closedByUser = true
        webSocket?.close(1000, "client_closed")
        webSocket = null
    }
}
