package com.moli.reader.moli_reader

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.TimeUnit
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString

/**
 * 微软 Edge「大声朗读」免费神经语音（晓晓/云希等）。
 *
 * 协议与开源 edge-tts 相同：公开的 TrustedClientToken + 按时钟
 * 计算的 Sec-MS-GEC v2 令牌（CS64 + 带版权前缀的 SHA-256，
 * 2026-10 起服务端只认 v2，旧 v1 令牌握手直接 403），
 * WebSocket 发 speech.config + SSML，收 audio-24khz-48kbitrate
 * mono mp3 分片。无账号、无密钥；接口非官方，协议常量集中在
 * 本文件，失效时更新这里即可。合成失败由调用方回退系统 TTS。
 */
object EdgeTtsClient {
    private const val TRUSTED_CLIENT_TOKEN = "6A5AA1D4EAFF4E9FB37E23D68491D6F4"
    private const val CHROMIUM_FULL_VERSION = "143.0.3650.75"
    private const val CHROMIUM_MAJOR = "143"
    private const val WSS_URL =
        "wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1"
    private const val WIN_EPOCH_SECS = 11_644_473_600L
    private const val SHA_PREFIX =
        "Copyright (C) Microsoft Corporation. All rights reserved."

    private val http = OkHttpClient.Builder()
        .connectTimeout(10, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .pingInterval(20, TimeUnit.SECONDS)
        .build()

    /** 正在进行的合成；cancel() 后回调不再触发。 */
    class Task internal constructor(private val socket: WebSocket) {
        @Volatile
        var cancelled = false
            private set

        fun cancel() {
            cancelled = true
            try {
                socket.cancel()
            } catch (_: Exception) {
            }
        }
    }

    /**
     * 合成一段文字为 mp3 字节。回调在 OkHttp 线程触发，
     * 调用方自行切主线程。[onError] 收到可直接展示的中文原因。
     */
    fun synthesize(
        text: String,
        voiceShortName: String,
        onSuccess: (ByteArray) -> Unit,
        onError: (String) -> Unit,
    ): Task {
        val url = "$WSS_URL?TrustedClientToken=$TRUSTED_CLIENT_TOKEN" +
            "&Sec-MS-GEC=${secMsGecV2(System.currentTimeMillis() / 1000)}" +
            "&Sec-MS-GEC-Version=2-$CHROMIUM_FULL_VERSION" +
            "&ConnectionId=${UUID.randomUUID().toString().replace("-", "")}"
        val request = Request.Builder()
            .url(url)
            .header(
                "User-Agent",
                "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                    "(KHTML, like Gecko) Chrome/$CHROMIUM_MAJOR.0.0.0 " +
                    "Safari/537.36 Edg/$CHROMIUM_MAJOR.0.0.0",
            )
            .header("Origin", "chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold")
            .header("Pragma", "no-cache")
            .header("Cache-Control", "no-cache")
            .header("Accept-Language", "en-US,en;q=0.9")
            .header(
                "Cookie",
                "muid=${UUID.randomUUID().toString().replace("-", "").uppercase()};",
            )
            .build()

        val audio = ByteArrayOutputStream()
        var finished = false
        var task: Task? = null
        fun fail(reason: String) {
            if (finished || task?.cancelled == true) return
            finished = true
            onError(reason)
        }

        val socket = http.newWebSocket(request, object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                val date = dateString()
                webSocket.send(
                    "X-Timestamp:$date\r\n" +
                        "Content-Type:application/json; charset=utf-8\r\n" +
                        "Path:speech.config\r\n\r\n" +
                        "{\"context\":{\"synthesis\":{\"audio\":{" +
                        "\"metadataoptions\":{\"sentenceBoundaryEnabled\":\"false\"," +
                        "\"wordBoundaryEnabled\":\"false\"}," +
                        "\"outputFormat\":\"audio-24khz-48kbitrate-mono-mp3\"}}}}",
                )
                val ssml = "<speak version='1.0' " +
                    "xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='en-US'>" +
                    "<voice name='$voiceShortName'>" +
                    "<prosody pitch='+0Hz' rate='+0%' volume='+0%'>" +
                    escapeSsml(text) +
                    "</prosody></voice></speak>"
                webSocket.send(
                    "X-RequestId:${UUID.randomUUID().toString().replace("-", "")}\r\n" +
                        "Content-Type:application/ssml+xml\r\n" +
                        // 日期后多一个 Z 是 Edge 本身的写法，不是笔误。
                        "X-Timestamp:${date}Z\r\n" +
                        "Path:ssml\r\n\r\n" + ssml,
                )
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                if (!text.contains("Path:turn.end")) return
                if (finished || task?.cancelled == true) return
                finished = true
                webSocket.close(1000, null)
                val bytes = audio.toByteArray()
                if (bytes.isEmpty()) {
                    onError("微软语音没有返回音频")
                } else {
                    onSuccess(bytes)
                }
            }

            override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                val data = bytes.toByteArray()
                if (data.size < 2) return
                val headerLength =
                    ((data[0].toInt() and 0xFF) shl 8) or (data[1].toInt() and 0xFF)
                if (data.size <= 2 + headerLength) return
                val header = String(data, 2, headerLength, Charsets.UTF_8)
                if (header.contains("Path:audio")) {
                    synchronized(audio) {
                        audio.write(data, 2 + headerLength, data.size - 2 - headerLength)
                    }
                }
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                val code = response?.code
                fail(
                    when {
                        code == 403 -> "微软语音接口拒绝连接（403），协议可能已更新"
                        code != null -> "微软语音连接失败（HTTP $code）"
                        t is java.net.UnknownHostException -> "网络不可用，无法连接微软语音"
                        t is java.net.SocketTimeoutException -> "连接微软语音超时"
                        else -> "微软语音连接失败：${t.message ?: t.javaClass.simpleName}"
                    },
                )
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                fail("微软语音连接已关闭")
            }
        })
        val created = Task(socket)
        task = created
        return created
    }

    private fun dateString(): String {
        val format = SimpleDateFormat("EEE MMM dd yyyy HH:mm:ss", Locale.US)
        format.timeZone = TimeZone.getTimeZone("UTC")
        return format.format(Date()) + " GMT+0000 (Coordinated Universal Time)"
    }

    private fun escapeSsml(text: String): String {
        val out = StringBuilder(text.length)
        for (c in text) {
            when {
                c == '&' -> out.append("&amp;")
                c == '<' -> out.append("&lt;")
                c == '>' -> out.append("&gt;")
                c == '"' -> out.append("&quot;")
                c == '\'' -> out.append("&apos;")
                c < ' ' && c != '\n' && c != '\t' -> out.append(' ')
                else -> out.append(c)
            }
        }
        return out.toString()
    }

    // ---- Sec-MS-GEC v2：<16 hex CS64>-<64 hex SHA-256> ----

    private val CS64_COEFFICIENTS = arrayOf(
        intArrayOf(0xE82E91B1.toInt(), 0xB32700D0.toInt()),
        intArrayOf(0x44DE24C6, 0x88DFF51D.toInt()),
        intArrayOf(0x3BEB65BC, 0x29514038),
        intArrayOf(0xC89C5933.toInt(), 0xB328CBDF.toInt()),
        intArrayOf(0x8D1EC211.toInt(), 0xD405B4D5.toInt()),
        intArrayOf(0x314EF5D5, 0x26E55F3C),
        intArrayOf(0xE92491B1.toInt(), 0x607801C6),
        intArrayOf(0xF0A5B9D5.toInt(), 0x82B2C1FB.toInt()),
        intArrayOf(0x06064CF3, 0xFA51A3DA.toInt()),
        intArrayOf(0xDA79FA60.toInt(), 0x207CC464),
        intArrayOf(0xBED20560.toInt(), 0x3C3C74F3),
        intArrayOf(0x89F9C9F8.toInt(), 0xD2D14B61.toInt()),
        intArrayOf(0x35FA38C6, 0xBB04A2C1.toInt()),
        intArrayOf(0xCB49E3C6.toInt(), 0xC5626167.toInt()),
    )

    internal fun secMsGecV2(unixSeconds: Long): String {
        var ticks = unixSeconds + WIN_EPOCH_SECS
        ticks -= Math.floorMod(ticks, 300L)
        val payload = "${ticks * 10_000_000L}$TRUSTED_CLIENT_TOKEN"
            .toByteArray(Charsets.US_ASCII)
        val sha = MessageDigest.getInstance("SHA-256").apply {
            update(SHA_PREFIX.toByteArray(Charsets.US_ASCII))
            update(payload)
        }.digest()
        val cs64 = cs64Digest(payload, sha)
        return "${cs64.toHex()}-${sha.toHex()}"
    }

    private fun ByteArray.toHex(): String =
        joinToString("") { "%02X".format(it) }

    private fun rol16(x: Int): Int = (x shl 16) or (x ushr 16)

    private fun cs64Digest(data: ByteArray, digest: ByteArray): ByteArray {
        fun le32(bytes: ByteArray, offset: Int): Int =
            ByteBuffer.wrap(bytes, offset, 4).order(ByteOrder.LITTLE_ENDIAN).int

        val keyA = le32(digest, 0) or 1
        val keyB = le32(digest, 4) or 1
        val factors = intArrayOf(keyA * 0x82893933.toInt(), keyB * 0x82893933.toInt())
        val terms = ArrayList<Int>()
        val offsets = ArrayList<Int>()
        CS64_COEFFICIENTS.forEachIndexed { i, (coeff, offset) ->
            terms.add(coeff * factors[i % 2])
            offsets.add(offset)
        }
        // 数据前补一个 0 字节，按小端 4 字节分词，词数为奇数再补 0。
        val prefixed = ByteArray(1 + data.size)
        data.copyInto(prefixed, 1)
        val wordCount = (prefixed.size + 3) / 4
        val words = IntArray(if (wordCount % 2 == 1) wordCount + 1 else wordCount)
        for (i in 0 until wordCount) {
            var word = 0
            for (j in 0..3) {
                val at = i * 4 + j
                if (at < prefixed.size) {
                    word = word or ((prefixed[at].toInt() and 0xFF) shl (j * 8))
                }
            }
            words[i] = word
        }
        words.forEachIndexed { idx, word ->
            var term = word * (if (idx % 2 == 0) keyA else keyB)
            var offset = rol16(word) *
                (if (idx % 2 == 0) 0xEF0569FB.toInt() else 0xC31713DB.toInt())
            if (idx == 0) {
                term += 0xF2F90B1A.toInt() * factors[0]
                offset += 0x0B1A0000
            }
            terms.add(term)
            offsets.add(offset)
        }

        var swapAcc = 0
        var swapLast = 0
        var state = 0
        var acc = 0
        var i = 0
        while (i < terms.size) {
            val x = terms[i]
            val y = terms[i + 1]
            var t = rol16(offsets[i] + x)
            var q = t * 0x76F50F34
            swapAcc += rol16(q) * 0xC3EFEA97.toInt() + q
            t = rol16(offsets[i + 1] + y)
            q = t * 0x1881CE3C
            swapLast = rol16(q) * 0x35BD1EC9 + q
            swapAcc += swapLast

            state = state * keyA + x
            for (k in intArrayOf(
                0xCF98B111.toInt(), 0x87085B9F.toInt(), 0x12CEB96D, 0x257E1D83,
            )) {
                state = rol16(state) * k
            }
            acc += state

            t = state * keyB + y
            t = rol16(t) * 0xA27416F5.toInt()
            t = rol16(t) * 0xD38396FF.toInt()
            state = rol16(rol16(t) * 0x7C932B89) * 0xBFA49F69.toInt()
            acc += state
            i += 2
        }
        return ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN)
            .putInt(swapLast xor state)
            .putInt(swapAcc xor acc)
            .array()
    }
}
