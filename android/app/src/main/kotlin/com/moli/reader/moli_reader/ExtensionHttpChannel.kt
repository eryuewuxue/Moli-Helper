package com.moli.reader.moli_reader

import android.os.Handler
import android.os.Looper
import android.util.Base64
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.IOException
import java.util.zip.GZIPInputStream
import java.util.zip.Inflater
import java.util.zip.InflaterInputStream
import java.net.InetSocketAddress
import java.net.Proxy
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import okhttp3.MediaType.Companion.toMediaTypeOrNull
import okhttp3.ConnectionPool
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString

/**
 * 扩展 HTTP 原生通道（OkHttp）。
 *
 * 为什么不用 Dart HttpClient：爱下 ixdzs.tw 真机实测经系统代理、
 * UA 为 okhttp/4.12.0 仍 403，云端 Node 同 UA 301/200，旧 Legado
 * 用 OkHttp 能通——差异是 Dart HttpClient 的 TLS 指纹与请求头
 * 形态被站点 WAF 拦。OkHttp 指纹与 Legado 一致。
 *
 * 协议（Dart 侧 extension_http.dart）：
 * 入参 method/url/headers/bodyBase64?/timeoutMs/followRedirects/
 * proxyHost?/proxyPort?/proxyType?(http|socks，手动或系统代理
 * 解析结果；缺省直连，TUN 型 VPN 仍在 IP 层接管)。
 * 返回 status/statusText/headers(name→全部取值)/bodyBytes（字节数组）/
 * url(重定向后)/redirected/engine。
 * Cookie 由 Dart jar 管理（请求头透传、set-cookie 原样返回），
 * 原生侧不做 cookie 存储。重定向含 https→http 跨协议
 * （followSslRedirects），明文由 Manifest usesCleartextTraffic 放行。
 */
object ExtensionHttpChannel {
    const val CHANNEL_NAME = "com.moli.reader/extension_http"

    private const val MAX_BODY_BYTES = 64L * 1024 * 1024
    private val io = Executors.newCachedThreadPool()
    private val mainHandler = Handler(Looper.getMainLooper())

    // 按代理配置缓存 client：连接池/TLS 会话复用，切换代理不串。
    private val clients = ConcurrentHashMap<String, OkHttpClient>()

    // 全局共享连接池（batch98）：不同代理/超时配置的 client
    // 共用同一池，扩展取流与视频首片预热复用已建连接，
    // 不再每配置一份池重复 TLS 握手。
    private val sharedPool = ConnectionPool(8, 5, TimeUnit.MINUTES)

    fun register(messenger: io.flutter.plugin.common.BinaryMessenger) {
        MethodChannel(messenger, CHANNEL_NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "warmup" -> io.execute {
                    // 视频首片预热：Range 拉首 256KB 暖连接与
                    // CDN 边缘，读完即弃；失败静默不回报错误。
                    try {
                        warmup(call)
                    } catch (_: Throwable) {
                    }
                    mainHandler.post { result.success(null) }
                }
                "request" -> io.execute {
                    try {
                        val response = execute(call)
                        mainHandler.post { result.success(response) }
                    } catch (error: ExtensionHttpError) {
                        mainHandler.post {
                            result.error(error.code, error.message, null)
                        }
                    } catch (error: Throwable) {
                        mainHandler.post {
                            result.error(
                                "http_error",
                                error.message ?: error.javaClass.simpleName,
                                null
                            )
                        }
                    }
                }
                // 一次性 WebSocket（batch301，moli.wsRequest）：
                // 连接后依次发 messages 文本帧，收集回帧直到
                // 文本帧含 stopIncludes、服务端关闭、失败或超时，
                // 整包返回。Edge TTS 等 WSS 接口用。
                "wsRequest" -> wsRequest(call, result)
                else -> result.notImplemented()
            }
        }
    }

    private class ExtensionHttpError(val code: String, message: String) :
        Exception(message)

    private fun clientFor(
        proxyHost: String?,
        proxyPort: Int,
        proxyType: String?,
        timeoutMs: Long,
        followRedirects: Boolean
    ): OkHttpClient {
        val key = "${proxyType ?: "direct"}://${proxyHost ?: ""}:$proxyPort" +
            "|t=$timeoutMs|r=$followRedirects"
        return clients.getOrPut(key) {
            val builder = OkHttpClient.Builder()
                .connectionPool(sharedPool)
                .connectTimeout(timeoutMs, TimeUnit.MILLISECONDS)
                .readTimeout(timeoutMs, TimeUnit.MILLISECONDS)
                .writeTimeout(timeoutMs, TimeUnit.MILLISECONDS)
                .callTimeout(timeoutMs, TimeUnit.MILLISECONDS)
                .followRedirects(followRedirects)
                .followSslRedirects(followRedirects)
                .retryOnConnectionFailure(true)
            if (!proxyHost.isNullOrBlank() && proxyPort in 1..65535) {
                val type = if (proxyType.equals("socks", ignoreCase = true)) {
                    Proxy.Type.SOCKS
                } else {
                    Proxy.Type.HTTP
                }
                builder.proxy(
                    Proxy(type, InetSocketAddress(proxyHost, proxyPort))
                )
            } else {
                // Dart 已解析路由并决定直连：显式 NO_PROXY，避免
                // OkHttp 默认 ProxySelector 读到另一份系统代理，
                // 与 Dart 日志的路由说明不一致。
                builder.proxy(Proxy.NO_PROXY)
            }
            builder.build()
        }
    }

    private fun warmup(call: MethodCall) {
        val url = call.argument<String>("url")?.takeIf { it.isNotBlank() }
            ?: return
        val proxyHost = call.argument<String>("proxyHost")
        val proxyPort = call.argument<Number>("proxyPort")?.toInt() ?: 0
        val client = clientFor(proxyHost, proxyPort, null, 15_000L, true)
        val builder = Request.Builder().url(url)
            .header("Range", "bytes=0-262143")
        val headers = call.argument<Map<*, *>>("headers") ?: emptyMap<Any, Any>()
        for ((rawName, rawValue) in headers) {
            val name = rawName?.toString()?.trim().orEmpty()
            val value = rawValue?.toString() ?: continue
            if (name.isEmpty() || name.equals("range", true) ||
                name.equals("host", true)
            ) continue
            builder.header(name, value)
        }
        client.newCall(builder.build()).execute().use { response ->
            val body = response.body ?: return
            val input = body.byteStream()
            val buf = ByteArray(32 * 1024)
            var total = 0
            while (total < 256 * 1024) {
                val n = input.read(buf)
                if (n < 0) break
                total += n
            }
        }
    }

    private fun execute(call: MethodCall): Map<String, Any?> {
        val method = (call.argument<String>("method") ?: "GET").uppercase()
        val url = call.argument<String>("url")?.takeIf { it.isNotBlank() }
            ?: throw ExtensionHttpError("bad_args", "原生 HTTP 请求缺少 url")
        val timeoutMs = (call.argument<Number>("timeoutMs")?.toLong()
            ?: 300_000L).coerceIn(1_000L, 900_000L)
        val followRedirects = call.argument<Boolean>("followRedirects") ?: true
        val proxyHost = call.argument<String>("proxyHost")
        val proxyPort = call.argument<Number>("proxyPort")?.toInt() ?: 0
        val proxyType = call.argument<String>("proxyType")

        val builder = Request.Builder().url(url)
        var contentType: String? = null
        val headers = call.argument<Map<*, *>>("headers") ?: emptyMap<Any, Any>()
        for ((rawName, rawValue) in headers) {
            val name = rawName?.toString()?.trim().orEmpty()
            val value = rawValue?.toString() ?: continue
            if (name.isEmpty()) continue
            // Host/Content-Length 由 OkHttp 按 URL 与请求体生成，
            // 透传会重复或与实际不一致。
            if (name.equals("host", true) ||
                name.equals("content-length", true)
            ) {
                continue
            }
            if (name.equals("content-type", true)) contentType = value
            try {
                builder.header(name, value)
            } catch (error: IllegalArgumentException) {
                throw ExtensionHttpError(
                    "bad_header",
                    "请求头不合法 $name：${error.message}"
                )
            }
        }

        val bodyBase64 = call.argument<String>("bodyBase64")
        val bodyBytes = if (bodyBase64.isNullOrEmpty()) {
            null
        } else {
            try {
                Base64.decode(bodyBase64, Base64.DEFAULT)
            } catch (error: IllegalArgumentException) {
                throw ExtensionHttpError("bad_args", "请求体 base64 解码失败")
            }
        }
        val needsBody = method == "POST" || method == "PUT" ||
            method == "PATCH" || method == "PROPFIND" || method == "REPORT"
        when {
            bodyBytes != null -> builder.method(
                method,
                bodyBytes.toRequestBody(contentType?.toMediaTypeOrNull())
            )
            needsBody -> builder.method(
                method,
                ByteArray(0).toRequestBody(contentType?.toMediaTypeOrNull())
            )
            else -> builder.method(method, null)
        }

        val client = clientFor(
            proxyHost, proxyPort, proxyType, timeoutMs, followRedirects
        )
        try {
            client.newCall(builder.build()).execute().use { response ->
                val body = response.body
                val bytes = if (body == null) {
                    ByteArray(0)
                } else {
                    val declared = body.contentLength()
                    if (declared > MAX_BODY_BYTES) {
                        throw ExtensionHttpError(
                            "too_large",
                            "响应体过大（$declared 字节，上限 $MAX_BODY_BYTES）"
                        )
                    }
                    // 哔哩弹幕 XML 恒定 deflate 编码，OkHttp 只自动
                    // 解 gzip；不解压扩展拿到乱码、弹幕 0 条。
                    val read = decodeContentEncoding(
                        body.bytes(), response.header("Content-Encoding")
                    )
                    if (read.size > MAX_BODY_BYTES) {
                        throw ExtensionHttpError(
                            "too_large",
                            "响应体过大（${read.size} 字节，上限 $MAX_BODY_BYTES）"
                        )
                    }
                    read
                }
                val responseHeaders = LinkedHashMap<String, List<String>>()
                for (name in response.headers.names()) {
                    responseHeaders[name.lowercase()] = response.headers(name)
                }
                // 已解压时去掉编码头，防 Dart 侧二次解压。
                val enc = response.header("Content-Encoding")?.lowercase() ?: ""
                if (enc.contains("deflate") || enc.contains("gzip")) {
                    responseHeaders.remove("content-encoding")
                    responseHeaders.remove("content-length")
                }
                val finalUrl = response.request.url.toString()
                return mapOf(
                    "status" to response.code,
                    "statusText" to response.message,
                    "headers" to responseHeaders,
                    // 直传字节数组（StandardMessageCodec → Dart
                    // Uint8List）：旧 bodyBase64 每图数 MB 字符串
                    // 编码+主线程解码，是漫画出图卡顿大头。
                    "bodyBytes" to bytes,
                    "url" to finalUrl,
                    "redirected" to (finalUrl != url),
                    "engine" to "okhttp"
                )
            }
        } catch (error: ExtensionHttpError) {
            throw error
        } catch (error: IOException) {
            // 超时/连接失败等：错误原文透传 Dart 诊断日志，不静默。
            throw ExtensionHttpError(
                "network",
                "${error.javaClass.simpleName}：${error.message ?: "网络失败"}"
            )
        }
    }
    /**
     * 一次性 WebSocket 请求：入参 url/headers/messages(文本帧列表)/
     * stopIncludes?(文本帧含此串即收尾)/timeoutMs/proxy*。
     * 返回 {frames:[{type:"text",data}|{type:"binary",dataBase64}],
     * engine:"okhttp"}；失败 result.error 原文透传。
     */
    private fun wsRequest(call: MethodCall, result: MethodChannel.Result) {
        val url = call.argument<String>("url")?.takeIf { it.isNotBlank() }
        if (url == null) {
            result.error("bad_args", "WebSocket 请求缺少 url", null)
            return
        }
        val timeoutMs = (call.argument<Number>("timeoutMs")?.toLong()
            ?: 60_000L).coerceIn(1_000L, 300_000L)
        val messages = (call.argument<List<*>>("messages") ?: emptyList<Any>())
            .map { it?.toString() ?: "" }
        val stopIncludes = call.argument<String>("stopIncludes")
            ?.takeIf { it.isNotEmpty() }
        val proxyHost = call.argument<String>("proxyHost")
        val proxyPort = call.argument<Number>("proxyPort")?.toInt() ?: 0
        val proxyType = call.argument<String>("proxyType")

        val builder = Request.Builder().url(url)
        val headers = call.argument<Map<*, *>>("headers") ?: emptyMap<Any, Any>()
        for ((rawName, rawValue) in headers) {
            val name = rawName?.toString()?.trim().orEmpty()
            val value = rawValue?.toString() ?: continue
            if (name.isEmpty() || name.equals("host", true)) continue
            try {
                builder.header(name, value)
            } catch (error: IllegalArgumentException) {
                result.error(
                    "bad_header",
                    "请求头不合法 $name：${error.message}",
                    null
                )
                return
            }
        }

        val client = clientFor(proxyHost, proxyPort, proxyType, timeoutMs, true)
            .newBuilder()
            .pingInterval(20, TimeUnit.SECONDS)
            .build()
        val frames = ArrayList<Map<String, Any?>>()
        var totalBytes = 0L
        val maxBytes = 32L * 1024 * 1024
        val done = java.util.concurrent.atomic.AtomicBoolean(false)
        fun finishOk(socket: WebSocket?) {
            if (!done.compareAndSet(false, true)) return
            try {
                socket?.close(1000, null)
            } catch (_: Throwable) {
            }
            val snapshot = synchronized(frames) { ArrayList(frames) }
            mainHandler.post {
                result.success(
                    mapOf("frames" to snapshot, "engine" to "okhttp")
                )
            }
        }
        fun finishError(socket: WebSocket?, code: String, message: String) {
            if (!done.compareAndSet(false, true)) return
            try {
                socket?.cancel()
            } catch (_: Throwable) {
            }
            mainHandler.post { result.error(code, message, null) }
        }
        lateinit var socket: WebSocket
        socket = client.newWebSocket(builder.build(), object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                for (message in messages) webSocket.send(message)
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                synchronized(frames) {
                    frames.add(mapOf("type" to "text", "data" to text))
                }
                if (stopIncludes != null && text.contains(stopIncludes)) {
                    finishOk(webSocket)
                }
            }

            override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                totalBytes += bytes.size
                if (totalBytes > maxBytes) {
                    finishError(webSocket, "too_large", "WebSocket 回帧过大（上限 $maxBytes 字节）")
                    return
                }
                synchronized(frames) {
                    frames.add(
                        mapOf(
                            "type" to "binary",
                            "dataBase64" to Base64.encodeToString(
                                bytes.toByteArray(), Base64.NO_WRAP
                            )
                        )
                    )
                }
            }

            override fun onFailure(
                webSocket: WebSocket,
                t: Throwable,
                response: Response?
            ) {
                val code = response?.code
                finishError(
                    webSocket,
                    "network",
                    if (code != null) {
                        "WebSocket 连接失败（HTTP $code）"
                    } else {
                        "WebSocket 连接失败：${t.message ?: t.javaClass.simpleName}"
                    }
                )
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                finishOk(webSocket)
            }
        })
        // 总超时兜底：stopIncludes 不来、服务端不关时不永久挂。
        io.execute {
            try {
                Thread.sleep(timeoutMs)
            } catch (_: InterruptedException) {
            }
            finishError(socket, "timeout", "WebSocket 请求超时（${timeoutMs}ms）")
        }
    }

    /** deflate（zlib 包装/裸流）与 gzip 解压，解不开原样返回。 */
    private fun decodeContentEncoding(bytes: ByteArray, encoding: String?): ByteArray {
        if (bytes.isEmpty() || encoding.isNullOrEmpty()) return bytes
        val enc = encoding.lowercase()
        return try {
            when {
                enc.contains("deflate") -> try {
                    InflaterInputStream(ByteArrayInputStream(bytes)).readBytes()
                } catch (_: Exception) {
                    InflaterInputStream(
                        ByteArrayInputStream(bytes), Inflater(true)
                    ).readBytes()
                }
                enc.contains("gzip") && bytes.size > 2 &&
                    bytes[0] == 0x1f.toByte() && bytes[1] == 0x8b.toByte() ->
                    GZIPInputStream(ByteArrayInputStream(bytes)).readBytes()
                else -> bytes
            }
        } catch (_: Exception) {
            bytes
        }
    }
}
