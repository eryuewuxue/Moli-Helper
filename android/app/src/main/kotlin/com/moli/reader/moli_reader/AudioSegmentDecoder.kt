package com.moli.reader.moli_reader

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.nio.ByteOrder
import kotlin.math.min

/// 离线字幕识别用：把音频某一段解码成 16kHz 单声道 Float PCM。
/// 支持 MediaExtractor 能解析的格式（mp3/m4a/aac/ogg/flac/wav 等）；
/// HLS 分片流通常解析失败，调用方降级为无字幕。
object AudioSegmentDecoder {
    fun decode(
        url: String?,
        file: String?,
        headers: Map<String, String>,
        startMs: Long,
        durationMs: Long,
    ): FloatArray {
        val extractor = MediaExtractor()
        try {
            when {
                !file.isNullOrEmpty() -> extractor.setDataSource(file)
                !url.isNullOrEmpty() -> extractor.setDataSource(url, headers)
                else -> throw IllegalArgumentException("无音频地址")
            }
            var track = -1
            var format: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    track = i
                    format = f
                    break
                }
            }
            if (track < 0 || format == null) throw IllegalStateException("无音频轨")
            extractor.selectTrack(track)
            val sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            val channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            val mime = format.getString(MediaFormat.KEY_MIME)!!
            if (startMs > 0) {
                extractor.seekTo(startMs * 1000, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
            }
            val codec = MediaCodec.createDecoderByType(mime)
            try {
                codec.configure(format, null, null, 0)
                codec.start()
                val pcm = ArrayList<Float>(16000 * 32)
                val endUs = (startMs + durationMs) * 1000
                val info = MediaCodec.BufferInfo()
                var inputDone = false
                var outputDone = false
                var guard = 0
                while (!outputDone && guard++ < 20000) {
                    if (!inputDone) {
                        val inIdx = codec.dequeueInputBuffer(10000)
                        if (inIdx >= 0) {
                            val buf = codec.getInputBuffer(inIdx)!!
                            val size = extractor.readSampleData(buf, 0)
                            val pts = extractor.sampleTime
                            if (size < 0 || pts > endUs) {
                                codec.queueInputBuffer(
                                    inIdx, 0, 0, 0,
                                    MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                                )
                                inputDone = true
                            } else {
                                codec.queueInputBuffer(inIdx, 0, size, pts, 0)
                                extractor.advance()
                            }
                        }
                    }
                    val outIdx = codec.dequeueOutputBuffer(info, 10000)
                    if (outIdx >= 0) {
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            outputDone = true
                        }
                        val buf = codec.getOutputBuffer(outIdx)
                        if (buf != null && info.size > 0 && info.presentationTimeUs >= startMs * 1000 - 200000) {
                            buf.position(info.offset)
                            buf.limit(info.offset + info.size)
                            val shorts = buf.order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                            val frames = shorts.remaining() / channels
                            for (frame in 0 until frames) {
                                var sum = 0f
                                for (ch in 0 until channels) {
                                    sum += shorts.get(frame * channels + ch) / 32768f
                                }
                                pcm.add(sum / channels)
                            }
                        }
                        codec.releaseOutputBuffer(outIdx, false)
                    }
                }
                if (pcm.isEmpty()) throw IllegalStateException("解码无数据")
                return resample(pcm, sampleRate, 16000)
            } finally {
                try { codec.stop() } catch (_: Exception) {}
                codec.release()
            }
        } finally {
            extractor.release()
        }
    }

    private fun resample(input: List<Float>, fromRate: Int, toRate: Int): FloatArray {
        if (fromRate == toRate) return FloatArray(input.size) { input[it] }
        val outSize = (input.size.toLong() * toRate / fromRate).toInt()
        val out = FloatArray(outSize)
        for (i in 0 until outSize) {
            val pos = i.toDouble() * fromRate / toRate
            val idx = pos.toInt()
            val frac = (pos - idx).toFloat()
            val a = input[min(idx, input.size - 1)]
            val b = input[min(idx + 1, input.size - 1)]
            out[i] = a + (b - a) * frac
        }
        return out
    }
}
