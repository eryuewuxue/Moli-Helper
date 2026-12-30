package com.moli.reader.moli_reader

import android.content.Context
import android.net.Uri
import android.view.Gravity
import android.view.View
import android.widget.FrameLayout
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

/// contain 最大化不裁切：Dart 已按视频比例算好最大尺寸盒子，
/// 原生视图必须占满盒子。VideoView 默认 onMeasure 在
/// WRAP_CONTENT 下按视频像素尺寸量自身（真机小画面居中、
/// 四周大黑边），故强制取满父给的 spec 尺寸，画面比例由
/// MediaPlayer SCALE_TO_FIT 在盒内保持（盒比例=视频比例，
/// 正好铺满不裁切）。
private class ContainVideoView(context: Context) : VideoView(context) {
    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val wMode = MeasureSpec.getMode(widthMeasureSpec)
        val hMode = MeasureSpec.getMode(heightMeasureSpec)
        if (wMode == MeasureSpec.UNSPECIFIED ||
            hMode == MeasureSpec.UNSPECIFIED
        ) {
            super.onMeasure(widthMeasureSpec, heightMeasureSpec)
            return
        }
        setMeasuredDimension(
            MeasureSpec.getSize(widthMeasureSpec),
            MeasureSpec.getSize(heightMeasureSpec)
        )
    }
}

class VideoPlayerView(
    context: Context,
    messenger: BinaryMessenger,
    private val viewId: Int
) : PlatformView, MethodChannel.MethodCallHandler {
    private val videoView = ContainVideoView(context)
    private val container = FrameLayout(context).apply {
        setBackgroundColor(android.graphics.Color.BLACK)
        addView(
            videoView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
                Gravity.CENTER
            )
        )
    }
    private val channel = MethodChannel(messenger, "com.moli.reader/video")
    private var completed = false
    private var prepared = false
    private var pendingPositionMs = 0
    private var autoplay = true
    private var speed = 1.0f
    private var videoWidth = 0
    private var videoHeight = 0
    private var bufferedPercent = 0
    private var playbackError = false
    private var buffering = false
    // 首帧真渲染信号（batch98）：Dart 据此撤海报，避免首帧
    // 未出露出黑屏/解码噪点闪画面。
    private var firstFrame = false
    private var player: android.media.MediaPlayer? = null
    // 当前实际播放的原始地址（CENC 代理前的地址）：Dart 回
    // 前台靠它+prepared 判断能否 seek 续播免全量重载。
    private var currentUrl = ""
    private var cencProxy: CencDecryptProxy? = null

    init {
        channel.setMethodCallHandler(this)
        // 缓冲起止经 VideoView 转发（不直接覆盖 mp 监听，
        // 内部监听还要处理渲染开始等事件）。
        videoView.setOnInfoListener { _, what, _ ->
            when (what) {
                android.media.MediaPlayer.MEDIA_INFO_BUFFERING_START ->
                    buffering = true
                android.media.MediaPlayer.MEDIA_INFO_BUFFERING_END ->
                    buffering = false
                android.media.MediaPlayer.MEDIA_INFO_VIDEO_RENDERING_START -> {
                    buffering = false
                    firstFrame = true
                }
            }
            false
        }
        videoView.setOnPreparedListener { mp ->
            player = mp
            prepared = true
            mp.setOnBufferingUpdateListener { _, percent ->
                bufferedPercent = percent
            }
            try { mp.setScreenOnWhilePlaying(true) } catch (_: Exception) {}
            // contain 不裁切（主流播放器默认），明确指定防厂商默认差异。
            try {
                mp.setVideoScalingMode(
                    android.media.MediaPlayer.VIDEO_SCALING_MODE_SCALE_TO_FIT
                )
            } catch (_: Exception) {}
            videoWidth = mp.videoWidth
            videoHeight = mp.videoHeight
            // 不覆盖 mp.setOnVideoSizeChangedListener：那是 VideoView
            // 内部监听（更新自身 mVideoWidth/holder 固定尺寸），
            // 覆盖会让内部尺寸恒为 0。尺寸改由 snapshot 读 mp。
            buffering = false
            try { mp.playbackParams = mp.playbackParams.setSpeed(speed) } catch (_: Exception) {}
            if (pendingPositionMs > 0) videoView.seekTo(pendingPositionMs)
            // 切屏回来暂停态重定位：只定位出帧不播放。
            if (autoplay) {
                videoView.start()
            } else {
                videoView.start()
                videoView.pause()
            }
        }
        videoView.setOnCompletionListener { completed = true }
        videoView.setOnErrorListener { _, _, _ ->
            playbackError = true
            prepared = false
            true
        }
    }

    override fun getView(): View = container

    override fun dispose() {
        prepared = false
        currentUrl = ""
        try { videoView.stopPlayback() } catch (_: Exception) {}
        cencProxy?.stop()
        cencProxy = null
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
                    autoplay = call.argument<Boolean>("autoplay") ?: true
                    speed = (call.argument<Number>("speed"))?.toFloat() ?: 1.0f
                    completed = false
                    prepared = false
                    currentUrl = url
                    bufferedPercent = 0
                    playbackError = false
                    buffering = true
                    firstFrame = false
                    videoWidth = 0
                    videoHeight = 0
                    // CENC 加密流：本地解密代理边下边解，
                    // 播放器只连 127.0.0.1 明文地址。
                    cencProxy?.stop()
                    cencProxy = null
                    val decryptKey = call.argument<String>("decryptKey") ?: ""
                    val decryptScheme =
                        (call.argument<String>("decryptScheme") ?: "").lowercase()
                    var playUrl = url
                    var playHeaders = headers
                    if (decryptKey.isNotEmpty() &&
                        (decryptScheme.isEmpty() || decryptScheme == "cenc" ||
                            decryptScheme == "cens")
                    ) {
                        val keyBytes = CencDecryptProxy.keyBytesOf(decryptKey)
                            ?: throw IllegalArgumentException(
                                "decrypt key 须为 32 位 hex 或 16 字节 base64"
                            )
                        val proxy = CencDecryptProxy(url, headers, keyBytes)
                        playUrl = proxy.start()
                        cencProxy = proxy
                        playHeaders = emptyMap()
                    }
                    if (playHeaders.isEmpty()) {
                        videoView.setVideoURI(Uri.parse(playUrl))
                    } else {
                        videoView.setVideoURI(Uri.parse(playUrl), playHeaders)
                    }
                    videoView.requestFocus()
                    result.success(null)
                }
                // prepared 时 pause 即使已暂停也执行：回前台
                // 暂停态靠 seek+pause 重绘当前帧不留黑屏。
                "pause" -> { if (prepared) videoView.pause(); result.success(null) }
                "resume" -> { if (prepared) videoView.start(); result.success(null) }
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
                "stop" -> {
                    prepared = false
                    currentUrl = ""
                    videoView.stopPlayback()
                    cencProxy?.stop()
                    cencProxy = null
                    result.success(null)
                }
                "snapshot" -> result.success(
                    mapOf(
                        "positionMs" to videoView.currentPosition,
                        "durationMs" to videoView.duration,
                        "playing" to videoView.isPlaying,
                        "completed" to completed,
                        // 尺寸实时读 mp（内部监听已更新），
                        // prepared 时缓存值作兜底。
                        "videoWidth" to (player?.videoWidth?.takeIf { it > 0 }
                            ?: videoWidth),
                        "videoHeight" to (player?.videoHeight?.takeIf { it > 0 }
                            ?: videoHeight),
                        "bufferedPercent" to bufferedPercent,
                        "error" to playbackError,
                        "buffering" to buffering,
                        "firstFrame" to firstFrame,
                        // 回前台续播判定：还 prepared 且地址没变
                        // 就 seek+resume，不重新 setVideoURI。
                        "prepared" to prepared,
                        "currentUrl" to currentUrl
                    )
                )
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("video_error", e.message, null)
        }
    }
}
