package com.moli.reader.moli_reader

import android.content.Context
import android.net.Uri
import android.view.View
import android.widget.VideoView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.plugin.common.StandardMessageCodec

/// 原生 VideoView 平台视图：mp4/webm/m3u8 等系统解码，
/// setVideoURI 带 headers（Referer/UA 防盗链）。
class VideoPlayerViewFactory(
    private val messenger: BinaryMessenger
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        return VideoPlayerView(context, messenger, viewId)
    }
}

class VideoPlayerView(
    context: Context,
    messenger: BinaryMessenger,
    private val viewId: Int
) : PlatformView, MethodChannel.MethodCallHandler {
    private val videoView = VideoView(context)
    private val channel = MethodChannel(messenger, "com.moli.reader/video")
    private var completed = false
    private var prepared = false
    private var pendingPositionMs = 0
    private var speed = 1.0f
    private var videoWidth = 0
    private var videoHeight = 0
    private var bufferedPercent = 0
    private var playbackError = false
    private var buffering = false
    private var player: android.media.MediaPlayer? = null

    init {
        channel.setMethodCallHandler(this)
        videoView.setOnPreparedListener { mp ->
            player = mp
            prepared = true
            mp.setOnBufferingUpdateListener { _, percent ->
                bufferedPercent = percent
            }
            // 缓冲起止上报：Dart 只在状态变化时刷新光圈，
            // 不靠轮询猜缓冲，避免加载期反复重绘。
            mp.setOnInfoListener { _, what, _ ->
                when (what) {
                    android.media.MediaPlayer.MEDIA_INFO_BUFFERING_START ->
                        buffering = true
                    android.media.MediaPlayer.MEDIA_INFO_BUFFERING_END ->
                        buffering = false
                }
                false
            }
            try { mp.setScreenOnWhilePlaying(true) } catch (_: Exception) {}
            videoWidth = mp.videoWidth
            videoHeight = mp.videoHeight
            mp.setOnVideoSizeChangedListener { _, w, h ->
                videoWidth = w
                videoHeight = h
            }
            try { mp.playbackParams = mp.playbackParams.setSpeed(speed) } catch (_: Exception) {}
            if (pendingPositionMs > 0) videoView.seekTo(pendingPositionMs)
            videoView.start()
        }
        videoView.setOnCompletionListener { completed = true }
        videoView.setOnErrorListener { _, _, _ ->
            playbackError = true
            true
        }
    }

    override fun getView(): View = videoView

    override fun dispose() {
        try { videoView.stopPlayback() } catch (_: Exception) {}
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val id = (call.argument<Number>("viewId"))?.toInt() ?: -1
        if (id != viewId && id != -1) {
            result.success(null)
            return
        }
        try {
            when (call.method) {
                "play" -> {
                    val url = call.argument<String>("url") ?: ""
                    @Suppress("UNCHECKED_CAST")
                    val headers = (call.argument<Map<String, Any?>>("headers") ?: emptyMap())
                        .mapValues { it.value?.toString() ?: "" }
                    pendingPositionMs =
                        (call.argument<Number>("positionMs"))?.toInt() ?: 0
                    speed = (call.argument<Number>("speed"))?.toFloat() ?: 1.0f
                    completed = false
                    prepared = false
                    bufferedPercent = 0
                    playbackError = false
                    buffering = true
                    videoWidth = 0
                    videoHeight = 0
                    if (headers.isEmpty()) {
                        videoView.setVideoURI(Uri.parse(url))
                    } else {
                        videoView.setVideoURI(Uri.parse(url), headers)
                    }
                    videoView.requestFocus()
                    result.success(null)
                }
                "pause" -> { if (videoView.isPlaying) videoView.pause(); result.success(null) }
                "resume" -> { videoView.start(); result.success(null) }
                "seek" -> {
                    val pos = (call.argument<Number>("positionMs"))?.toInt() ?: 0
                    if (prepared) videoView.seekTo(pos) else pendingPositionMs = pos
                    result.success(null)
                }
                "setSpeed" -> {
                    speed = (call.argument<Number>("speed"))?.toFloat() ?: 1.0f
                    try {
                        player?.let { it.playbackParams = it.playbackParams.setSpeed(speed) }
                    } catch (_: Exception) {}
                    result.success(null)
                }
                "stop" -> { videoView.stopPlayback(); result.success(null) }
                "snapshot" -> result.success(
                    mapOf(
                        "positionMs" to videoView.currentPosition,
                        "durationMs" to videoView.duration,
                        "playing" to videoView.isPlaying,
                        "completed" to completed,
                        "videoWidth" to videoWidth,
                        "videoHeight" to videoHeight,
                        "bufferedPercent" to bufferedPercent,
                        "error" to playbackError,
                        "buffering" to buffering
                    )
                )
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("video_error", e.message, null)
        }
    }
}
