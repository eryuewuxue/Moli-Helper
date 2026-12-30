package com.moli.reader.moli_reader

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.InputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import okhttp3.OkHttpClient
import okhttp3.Request

/**
 * CENC（AES-CTR）加密 MP4 本地解密代理。
 *
 * 扩展只给 {url, decrypt:{scheme:'cenc', key, kid}}；软件在
 * 127.0.0.1 起一个带随机 token 的 HTTP 代理，原生 VideoView
 * 向代理发 Range 请求，代理向上游取对应字节段、边下边解密
 * 后回给播放器：拖进度、缓冲、倍速、弹幕都走茉莉原生体系，
 * 不用整集下载，也不用可见 WebView 自定义播放器。
 *
 * 变换（长度不变，Range 语义保持）：
 * - moov 内 encv/enca 样本入口类型改回 frma 原始格式
 *   （hvc1/avc1/mp4a 等），sinf/senc/pssh 盒类型改 free；
 * - mdat 中每个样本按 senc 的 IV 做 AES-CTR 解密
 *   （IV 8 或 16 字节、tenc 常量 IV、子样本加密段均支持）。
 *
 * 只支持 cenc/cens（AES-CTR）；cbcs/cbca（AES-CBC 图案）
 * 明确报错，由上层回退扩展自定义播放器页。
 */
class CencDecryptProxy(
    private val upstreamUrl: String,
    private val headers: Map<String, String>,
    private val key: ByteArray
) {
    private val token: String = run {
        val b = ByteArray(16)
        SecureRandom().nextBytes(b)
        b.joinToString("") { "%02x".format(it) }
    }
    private var server: ServerSocket? = null
    @Volatile private var stopped = false

    @Volatile private var prepared = false
    @Volatile private var prepareError: String? = null
    private var totalLength = -1L
    private var samples: List<Sample> = emptyList()
    private var patches: List<Patch> = emptyList()

    private data class SubRange(val clear: Int, val encrypted: Int)
    private data class Sample(
        val start: Long,
        val size: Int,
        val iv: ByteArray, // 16 字节计数器初值
        val subs: List<SubRange> // 空 = 整样本加密
    ) {
        val end: Long get() = start + size
    }
    private data class Patch(val offset: Long, val bytes: ByteArray)

    fun start(): String {
        val s = ServerSocket(0, 16, InetAddress.getByName("127.0.0.1"))
        server = s
        Thread {
            while (!stopped) {
                val client = try { s.accept() } catch (_: Exception) { break }
                Thread { handle(client) }.apply { isDaemon = true }.start()
            }
        }.apply { isDaemon = true }.start()
        return "http://127.0.0.1:${s.localPort}/$token/cenc.mp4"
    }

    fun stop() {
        stopped = true
        try { server?.close() } catch (_: Exception) {}
        server = null
    }

    // ---- 上游取数 ----

    private fun upstreamRequest(range: String?): Request {
        val b = Request.Builder().url(upstreamUrl)
        for ((k, v) in headers) {
            if (k.equals("Range", true) || k.equals("Host", true)) continue
            try { b.header(k, v) } catch (_: Exception) {}
        }
        if (range != null) b.header("Range", range)
        return b.build()
    }

    /** 取 [start, start+len) 字节；返回实际字节与总长（未知 -1）。 */
    private fun fetchRange(start: Long, len: Long): Pair<ByteArray, Long> {
        val req = upstreamRequest("bytes=$start-${start + len - 1}")
        client.newCall(req).execute().use { resp ->
            val body = resp.body ?: throw IllegalStateException("上游无响应体")
            var total = -1L
            resp.header("Content-Range")?.let { cr ->
                val t = cr.substringAfter('/', "").trim()
                total = t.toLongOrNull() ?: -1L
            }
            if (total < 0 && resp.code == 200) total = body.contentLength()
            val input = body.byteStream()
            if (resp.code == 200 && start > 0) skipFully(input, start)
            val out = java.io.ByteArrayOutputStream()
            val buf = ByteArray(64 * 1024)
            var remain = len
            while (remain > 0) {
                val n = input.read(buf, 0, minOf(buf.size.toLong(), remain).toInt())
                if (n < 0) break
                out.write(buf, 0, n)
                remain -= n
            }
            return out.toByteArray() to total
        }
    }

    private fun skipFully(input: InputStream, count: Long) {
        var remain = count
        val buf = ByteArray(64 * 1024)
        while (remain > 0) {
            val n = input.read(buf, 0, minOf(buf.size.toLong(), remain).toInt())
            if (n < 0) break
            remain -= n
        }
    }

    // ---- moov 解析 ----

    @Synchronized
    private fun prepare() {
        if (prepared) return
        prepareError?.let { throw IllegalStateException(it) }
        try {
            // 先取头部 1MB：多数 MP4 moov 在头；不在则按盒头逐个跳。
            val (head, total) = fetchRange(0, HEAD_BYTES)
            totalLength = total
            var moovAt = -1L
            var moovSize = 0L
            var pos = 0L
            var guard = 0
            while (guard++ < 64) {
                val hdr = if (pos + 16 <= head.size) {
                    head.copyOfRange(pos.toInt(), pos.toInt() + 16)
                } else {
                    fetchRange(pos, 16).first
                }
                if (hdr.size < 8) break
                var size = u32(hdr, 0)
                val type = typeAt(hdr, 4)
                var headerLen = 8L
                if (size == 1L) {
                    if (hdr.size < 16) break
                    size = u64(hdr, 8)
                    headerLen = 16
                } else if (size == 0L) {
                    size = if (totalLength > 0) totalLength - pos else Long.MAX_VALUE
                }
                if (type == "moov") {
                    moovAt = pos
                    moovSize = size
                    break
                }
                if (size < headerLen) break
                pos += size
                if (totalLength > 0 && pos >= totalLength) break
            }
            if (moovAt < 0) throw IllegalStateException("加密流无 moov，无法解密")
            if (moovSize > MAX_MOOV_BYTES) {
                throw IllegalStateException("moov 过大（$moovSize），无法解密")
            }
            val moov = if (moovAt + moovSize <= head.size) {
                head.copyOfRange(moovAt.toInt(), (moovAt + moovSize).toInt())
            } else {
                fetchRange(moovAt, moovSize).first
            }
            if (moov.size.toLong() < moovSize) {
                throw IllegalStateException("moov 读取不完整")
            }
            parseMoov(moov, moovAt)
            if (samples.isEmpty()) {
                throw IllegalStateException("未找到加密样本表（senc），无法解密")
            }
            prepared = true
        } catch (e: Exception) {
            prepareError = e.message ?: "CENC 解密准备失败"
            throw e
        }
    }

    private fun parseMoov(moov: ByteArray, moovAt: Long) {
        val sampleList = ArrayList<Sample>()
        val patchList = ArrayList<Patch>()
        walkBoxes(moov, 8, moov.size) { type, at, size ->
            when (type) {
                "trak" -> parseTrak(moov, at, size, moovAt, sampleList, patchList)
                "pssh" -> patchList.add(Patch(moovAt + at + 4, "free".toByteArray()))
            }
        }
        sampleList.sortBy { it.start }
        samples = sampleList
        patches = patchList
    }

    private fun parseTrak(
        moov: ByteArray, trakAt: Int, trakSize: Int, moovAt: Long,
        sampleList: MutableList<Sample>, patchList: MutableList<Patch>
    ) {
        var stblAt = -1
        var stblSize = 0
        walkBoxes(moov, trakAt + 8, trakAt + trakSize) { type, at, size ->
            if (type == "mdia") {
                walkBoxes(moov, at + 8, at + size) { t2, a2, s2 ->
                    if (t2 == "minf") {
                        walkBoxes(moov, a2 + 8, a2 + s2) { t3, a3, s3 ->
                            if (t3 == "stbl") { stblAt = a3; stblSize = s3 }
                        }
                    }
                }
            }
        }
        if (stblAt < 0) return
        val boxes = HashMap<String, Pair<Int, Int>>()
        walkBoxes(moov, stblAt + 8, stblAt + stblSize) { type, at, size ->
            boxes[type] = at to size
        }
        val stsd = boxes["stsd"] ?: return
        val senc = boxes["senc"] ?: return // 未加密轨不处理
        val stsz = boxes["stsz"] ?: return
        val stsc = boxes["stsc"] ?: return
        val coBox = boxes["co64"] ?: boxes["stco"] ?: return
        val is64 = boxes.containsKey("co64")

        // 样本入口：encv/enca 改回 frma，sinf 改 free，senc 改 free。
        val entryAt = stsd.first + 16
        if (entryAt + 8 > moov.size) return
        val entrySize = u32(moov, entryAt).toInt()
        val entryType = typeAt(moov, entryAt + 4)
        var ivSize = 8
        var constantIv: ByteArray? = null
        var scheme = "cenc"
        // 样本入口有固定字段头（视频 78 字节/音频 28 字节），
        // 子盒不能按盒链走，逐字节扫描 sinf（同红果原播放页）。
        scanBox(moov, entryAt + 8, entryAt + entrySize, "sinf")?.let { (sinfAt, sinfSize) ->
            patchList.add(Patch(moovAt + sinfAt + 4, "free".toByteArray()))
            findBox(moov, sinfAt + 8, sinfAt + sinfSize, "frma")?.let { (frmaAt, _) ->
                val orig = moov.copyOfRange(frmaAt + 8, frmaAt + 12)
                patchList.add(Patch(moovAt + entryAt + 4, orig))
            }
            findBox(moov, sinfAt + 8, sinfAt + sinfSize, "schm")?.let { (schmAt, _) ->
                scheme = typeAt(moov, schmAt + 12)
            }
            findBox(moov, sinfAt + 8, sinfAt + sinfSize, "schi")?.let { (schiAt, schiSize) ->
                findBox(moov, schiAt + 8, schiAt + schiSize, "tenc")?.let { (tencAt, _) ->
                    // tenc: vf(4) reserved(1) crypt/skip(1) isProtected(1) ivSize(1) kid(16)
                    ivSize = moov[tencAt + 8 + 7].toInt() and 0xff
                    if (ivSize == 0) {
                        val civSize = moov[tencAt + 8 + 24].toInt() and 0xff
                        constantIv = moov.copyOfRange(
                            tencAt + 8 + 25, tencAt + 8 + 25 + civSize
                        )
                    }
                }
            }
        }
        if (entryType != "encv" && entryType != "enca" &&
            patchList.none { it.offset == moovAt + entryAt + 4 }
        ) {
            // 入口本身已是明文类型但带 senc：只去掉加密盒即可。
        }
        if (scheme == "cbcs" || scheme == "cbca") {
            throw IllegalStateException("不支持 $scheme（AES-CBC 图案）加密流")
        }
        patchList.add(Patch(moovAt + senc.first + 4, "free".toByteArray()))

        // 样本大小
        val oneSize = u32(moov, stsz.first + 12).toInt()
        val count = u32(moov, stsz.first + 16).toInt()
        if (count <= 0 || count > MAX_SAMPLES) return
        val sizes = IntArray(count) { i ->
            if (oneSize != 0) oneSize else u32(moov, stsz.first + 20 + i * 4).toInt()
        }
        // chunk 偏移与每 chunk 样本数
        val chunkCount = u32(moov, coBox.first + 12).toInt()
        val chunkOffsets = LongArray(chunkCount) { i ->
            if (is64) u64(moov, coBox.first + 16 + i * 8)
            else u32(moov, coBox.first + 16 + i * 4)
        }
        val stscCount = u32(moov, stsc.first + 12).toInt()
        val stscEntries = ArrayList<Pair<Int, Int>>()
        for (i in 0 until stscCount) {
            val at = stsc.first + 16 + i * 12
            stscEntries.add(u32(moov, at).toInt() to u32(moov, at + 4).toInt())
        }
        // senc IV（兼容 count 在 +12 或 +16 两种写法，同红果原播放页）
        val sencFlags = u32(moov, senc.first + 8).toInt() and 0xffffff
        val hasSubs = (sencFlags and 0x2) != 0
        val c1 = u32(moov, senc.first + 12).toInt()
        val c2 = if (senc.first + 20 <= moov.size) u32(moov, senc.first + 16).toInt() else -1
        var ivAt = senc.first + 16
        if (c1 != count && c2 == count) ivAt = senc.first + 20
        val ivs = ArrayList<ByteArray>(count)
        val subsList = ArrayList<List<SubRange>>(count)
        var p = ivAt
        for (i in 0 until count) {
            val iv = ByteArray(16)
            if (constantIv != null) {
                System.arraycopy(constantIv, 0, iv, 0, minOf(constantIv.size, 16))
            } else {
                if (p + ivSize > moov.size) return
                System.arraycopy(moov, p, iv, 0, minOf(ivSize, 16))
                p += ivSize
            }
            ivs.add(iv)
            if (hasSubs) {
                if (p + 2 > moov.size) return
                val subCount = u16(moov, p); p += 2
                val subs = ArrayList<SubRange>(subCount)
                for (j in 0 until subCount) {
                    if (p + 6 > moov.size) return
                    subs.add(SubRange(u16(moov, p), u32(moov, p + 2).toInt()))
                    p += 6
                }
                subsList.add(subs)
            } else {
                subsList.add(emptyList())
            }
        }
        // 按 chunk 顺序落样本偏移
        var sampleIndex = 0
        var perChunk = 1
        var stscIdx = 0
        for (chunk in 0 until chunkCount) {
            while (stscIdx < stscEntries.size && stscEntries[stscIdx].first <= chunk + 1) {
                perChunk = stscEntries[stscIdx].second
                stscIdx++
            }
            var offset = chunkOffsets[chunk]
            for (j in 0 until perChunk) {
                if (sampleIndex >= count) break
                val size = sizes[sampleIndex]
                sampleList.add(
                    Sample(offset, size, ivs[sampleIndex], subsList[sampleIndex])
                )
                offset += size
                sampleIndex++
            }
            if (sampleIndex >= count) break
        }
    }

    private fun walkBoxes(
        data: ByteArray, from: Int, to: Int,
        visit: (type: String, at: Int, size: Int) -> Unit
    ) {
        var pos = from
        while (pos + 8 <= to && pos + 8 <= data.size) {
            var size = u32(data, pos)
            val type = typeAt(data, pos + 4)
            var headerLen = 8
            if (size == 1L) {
                if (pos + 16 > data.size) break
                size = u64(data, pos + 8)
                headerLen = 16
            } else if (size == 0L) {
                size = (to - pos).toLong()
            }
            if (size < headerLen || pos + size > to + 8) break
            visit(type, pos, size.toInt())
            pos += size.toInt()
        }
    }

    /** 逐字节扫描盒头（样本入口固定字段区内找子盒用）。 */
    private fun scanBox(
        data: ByteArray, from: Int, to: Int, want: String
    ): Pair<Int, Int>? {
        var q = from
        while (q + 8 <= to && q + 8 <= data.size) {
            if (typeAt(data, q + 4) == want) {
                val size = u32(data, q)
                if (size >= 8 && q + size <= to) return q to size.toInt()
            }
            q++
        }
        return null
    }

    private fun findBox(
        data: ByteArray, from: Int, to: Int, want: String
    ): Pair<Int, Int>? {
        var found: Pair<Int, Int>? = null
        walkBoxes(data, from, to) { type, at, size ->
            if (type == want && found == null) found = at to size
        }
        return found
    }

    // ---- 字节变换 ----

    /** 对绝对偏移 [start] 起的 [buf] 原地做 patch + 解密。 */
    fun transform(start: Long, buf: ByteArray, len: Int) {
        val end = start + len
        for (patch in patches) {
            val pEnd = patch.offset + patch.bytes.size
            if (pEnd <= start || patch.offset >= end) continue
            for (i in patch.bytes.indices) {
                val at = patch.offset + i
                if (at in start until end) buf[(at - start).toInt()] = patch.bytes[i]
            }
        }
        // 二分找第一个可能重叠的样本
        var lo = 0
        var hi = samples.size - 1
        var first = samples.size
        while (lo <= hi) {
            val mid = (lo + hi) / 2
            if (samples[mid].end > start) {
                first = mid
                hi = mid - 1
            } else lo = mid + 1
        }
        var i = first
        while (i < samples.size && samples[i].start < end) {
            decryptOverlap(samples[i], start, buf, len)
            i++
        }
    }

    private fun decryptOverlap(sample: Sample, bufStart: Long, buf: ByteArray, len: Int) {
        // 加密段清单：(样本内偏移, 长度, 加密流内偏移)
        val segments = ArrayList<Triple<Int, Int, Long>>()
        if (sample.subs.isEmpty()) {
            segments.add(Triple(0, sample.size, 0L))
        } else {
            var at = 0
            var encAt = 0L
            for (sub in sample.subs) {
                at += sub.clear
                if (sub.encrypted > 0) {
                    segments.add(Triple(at, sub.encrypted, encAt))
                    encAt += sub.encrypted
                }
                at += sub.encrypted
            }
        }
        val bufEnd = bufStart + len
        for ((segAt, segLen, encAt) in segments) {
            val segStart = sample.start + segAt
            val segEnd = segStart + segLen
            val from = maxOf(segStart, bufStart)
            val to = minOf(segEnd, bufEnd)
            if (from >= to) continue
            val encOffset = encAt + (from - segStart)
            val blockIndex = encOffset / 16
            val inBlock = (encOffset % 16).toInt()
            val counter = addToCounter(sample.iv, blockIndex)
            val cipher = Cipher.getInstance("AES/CTR/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE,
                SecretKeySpec(key, "AES"),
                IvParameterSpec(counter)
            )
            val segLenBytes = (to - from).toInt()
            val padded = ByteArray(inBlock + segLenBytes)
            System.arraycopy(buf, (from - bufStart).toInt(), padded, inBlock, segLenBytes)
            val plain = cipher.doFinal(padded)
            System.arraycopy(plain, inBlock, buf, (from - bufStart).toInt(), segLenBytes)
        }
    }

    private fun addToCounter(iv: ByteArray, blocks: Long): ByteArray {
        val out = iv.copyOf()
        var carry = blocks
        var i = 15
        while (carry > 0 && i >= 0) {
            val sum = (out[i].toInt() and 0xff) + (carry and 0xff).toInt()
            out[i] = (sum and 0xff).toByte()
            carry = (carry ushr 8) + (sum ushr 8)
            i--
        }
        return out
    }

    // ---- HTTP 服务 ----

    private fun handle(client: Socket) {
        try {
            client.soTimeout = 30_000
            val input = BufferedInputStream(client.getInputStream())
            val output = BufferedOutputStream(client.getOutputStream())
            val requestLine = readLine(input) ?: return
            val parts = requestLine.split(' ')
            if (parts.size < 2) return
            val method = parts[0]
            val path = parts[1]
            var rangeHeader: String? = null
            while (true) {
                val line = readLine(input) ?: break
                if (line.isEmpty()) break
                val colon = line.indexOf(':')
                if (colon > 0 && line.substring(0, colon).trim()
                        .equals("Range", true)
                ) {
                    rangeHeader = line.substring(colon + 1).trim()
                }
            }
            if (!path.startsWith("/$token/")) {
                respondText(output, 404, "not found")
                return
            }
            try {
                prepare()
            } catch (e: Exception) {
                respondText(output, 502, e.message ?: "decrypt prepare failed")
                return
            }
            var start = 0L
            var end = if (totalLength > 0) totalLength - 1 else Long.MAX_VALUE
            var partial = false
            if (rangeHeader != null && rangeHeader.startsWith("bytes=")) {
                val spec = rangeHeader.substring(6).substringBefore(',').trim()
                val dash = spec.indexOf('-')
                if (dash >= 0) {
                    val a = spec.substring(0, dash).trim()
                    val b = spec.substring(dash + 1).trim()
                    partial = true
                    if (a.isEmpty()) {
                        val suffix = b.toLongOrNull() ?: 0
                        if (totalLength > 0) start = maxOf(0, totalLength - suffix)
                    } else {
                        start = a.toLongOrNull() ?: 0
                        if (b.isNotEmpty()) end = b.toLongOrNull() ?: end
                    }
                }
            }
            if (totalLength > 0) end = minOf(end, totalLength - 1)
            if (start > end) {
                respondText(output, 416, "range not satisfiable")
                return
            }
            val length = if (end == Long.MAX_VALUE) -1 else end - start + 1
            val head = StringBuilder()
            head.append(if (partial) "HTTP/1.1 206 Partial Content\r\n" else "HTTP/1.1 200 OK\r\n")
            head.append("Content-Type: video/mp4\r\n")
            head.append("Accept-Ranges: bytes\r\n")
            if (partial && totalLength > 0) {
                head.append("Content-Range: bytes $start-$end/$totalLength\r\n")
            }
            if (length >= 0) head.append("Content-Length: $length\r\n")
            head.append("Connection: close\r\n\r\n")
            output.write(head.toString().toByteArray(Charsets.US_ASCII))
            if (method.equals("HEAD", true)) {
                output.flush()
                return
            }
            // 上游取同一字节段，边下边变换边回。
            val range = if (end == Long.MAX_VALUE) "bytes=$start-" else "bytes=$start-$end"
            client2Call(range, start, length, output)
            output.flush()
        } catch (_: Exception) {
            // 播放器断开/切集属正常，静默结束本连接。
        } finally {
            try { client.close() } catch (_: Exception) {}
        }
    }

    private fun client2Call(
        range: String, start: Long, length: Long, output: BufferedOutputStream
    ) {
        val req = upstreamRequest(range)
        client.newCall(req).execute().use { resp ->
            val body = resp.body ?: return
            val input = body.byteStream()
            if (resp.code == 200 && start > 0) skipFully(input, start)
            val buf = ByteArray(64 * 1024)
            var pos = start
            var remain = if (length < 0) Long.MAX_VALUE else length
            while (remain > 0 && !stopped) {
                val want = minOf(buf.size.toLong(), remain).toInt()
                val n = input.read(buf, 0, want)
                if (n < 0) break
                transform(pos, buf, n)
                output.write(buf, 0, n)
                pos += n
                remain -= n
            }
        }
    }

    private fun respondText(output: BufferedOutputStream, code: Int, text: String) {
        val body = text.toByteArray(Charsets.UTF_8)
        val head = "HTTP/1.1 $code Error\r\nContent-Type: text/plain\r\n" +
            "Content-Length: ${body.size}\r\nConnection: close\r\n\r\n"
        output.write(head.toByteArray(Charsets.US_ASCII))
        output.write(body)
        output.flush()
    }

    private fun readLine(input: InputStream): String? {
        val sb = StringBuilder()
        var prev = -1
        while (true) {
            val c = input.read()
            if (c < 0) return if (sb.isEmpty()) null else sb.toString()
            if (c == '\n'.code) {
                if (prev == '\r'.code && sb.isNotEmpty()) sb.setLength(sb.length - 1)
                return sb.toString()
            }
            sb.append(c.toChar())
            prev = c
            if (sb.length > 8192) return sb.toString()
        }
    }

    companion object {
        private const val HEAD_BYTES = 1024L * 1024
        private const val MAX_MOOV_BYTES = 64L * 1024 * 1024
        private const val MAX_SAMPLES = 2_000_000
        // 默认 ProxySelector 走系统代理（Clash），同扩展 HTTP 通道。
        private val client = OkHttpClient.Builder()
            .connectTimeout(15, java.util.concurrent.TimeUnit.SECONDS)
            .readTimeout(30, java.util.concurrent.TimeUnit.SECONDS)
            .build()

        fun keyBytesOf(raw: String): ByteArray? {
            val t = raw.trim()
            if (t.matches(Regex("^[0-9a-fA-F]{32}$"))) {
                return ByteArray(16) { i ->
                    t.substring(i * 2, i * 2 + 2).toInt(16).toByte()
                }
            }
            return try {
                val decoded = android.util.Base64.decode(t, android.util.Base64.DEFAULT)
                if (decoded.size == 16) decoded else null
            } catch (_: Exception) {
                null
            }
        }

        private fun u16(d: ByteArray, at: Int): Int =
            ((d[at].toInt() and 0xff) shl 8) or (d[at + 1].toInt() and 0xff)

        private fun u32(d: ByteArray, at: Int): Long =
            ((d[at].toLong() and 0xff) shl 24) or
                ((d[at + 1].toLong() and 0xff) shl 16) or
                ((d[at + 2].toLong() and 0xff) shl 8) or
                (d[at + 3].toLong() and 0xff)

        private fun u64(d: ByteArray, at: Int): Long =
            (u32(d, at) shl 32) or u32(d, at + 4)

        private fun typeAt(d: ByteArray, at: Int): String =
            String(d, at, 4, Charsets.US_ASCII)
    }
}
