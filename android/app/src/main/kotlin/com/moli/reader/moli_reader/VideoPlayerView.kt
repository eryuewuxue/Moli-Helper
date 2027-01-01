package com.moli.reader.moli_reader

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import android.os.PowerManager
import android.view.Gravity
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/// 原生视频平台视图：自有 MediaPlayer + SurfaceView。
/// 退后台只摘 Surface（setDisplay(null)），同一个播放器继续
/// 播声音；回前台重新挂 Surface 出画面。不暂停、不另起音频
/// 播放器交接、不 seek、不重新 setDataSource——旧 VideoView+
/// 音频服务双播放器交接必然打断、旧位置重播、回来再 seek。
class VideoPlayerViewFactory(
    private val messenger: BinaryMessenger
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        return VideoPlayerView(context, messenger, viewId)
    }
}

class VideoPlayerView(
    private val context: Context,
    messenger: BinaryMessenger,
    private val viewId: Int
) : PlatformView, MethodChannel.MethodCallHandler,
    AudioPlaybackService.Companion.ExternalControl {
    private val surfaceView = SurfaceView(context)
    private val container = FrameLayout(context).apply {
        setBackgroundColor(android.graphics.Color.BLACK)
        addView(
            surfaceView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
                Gravity.CENTER
            )
        )
    }
    private val channel = MethodChannel(messenger, "com.moli.reader/video")
    private var player: MediaPlayer? = null
    private var surfaceHolder: SurfaceHolder? = null
    private var completed = false
    private var prepared = false
    private var pendingPositionMs = 0
    private var autoplay = true
    private var desiredPlaying = false
    private var speed = 1.0f
    private var videoWidth = 0
    private var videoHeight = 0
    private var bufferedPercent = 0
    private var playbackError = false
    private var errorWhat: Int? = null
    private var errorExtra: Int? = null
    private var buffering = false
    private var firstFrame = false
    private var currentUrl = ""
    private var cencProxy: CencDecryptProxy? = null

    companion object {
        // 会话保留播放器（batch143）：退出视频页返回宝藏再
        // 重进同一集，MediaPlayer 暂停保留、Surface 重新挂上
        // 直接续播，不再 setDataSource 重新缓冲。只保留一台，
        // 播别的地址/主动 stop 时释放。
        private var retainedPlayer: MediaPlayer? = null
        private var retainedUrl = ""
        private var retainedPrepared = false
        private var retainedWidth = 0
        private var retainedHeight = 0
        private var retainedBuffered = 0
        private var retainedProxy: CencDecryptProxy? = null

        private fun releaseRetained() {
            try { retainedPlayer?.setDisplay(null) } catch (_: Exception) {}
            try { retainedPlayer?.stop() } catch (_: Exception) {}
            try { retainedPlayer?.release() } catch (_: Exception) {}
            retainedPlayer = null
            retainedUrl = ""
            retainedPrepared = false
            retainedProxy?.stop()
            retainedProxy = null
        }
    }

    /// 岛/通知上用户主动暂停：回前台不得自动恢复播放。
    private var pausedByExternalControl = false

    init {
        channel.setMethodCallHandler(this)
        AudioPlaybackService.externalControl = this
        surfaceView.holder.addCallback(object : SurfaceHolder.Callback {
            override fun surfaceCreated(holder: SurfaceHolder) {
                surfaceHolder = holder
                // 回前台只重新挂画面，播放时钟从未停过。
                try { player?.setDisplay(holder) } catch (_: Exception) {}
            }

            override fun surfaceChanged(
                holder: SurfaceHolder, format: Int, width: Int, height: Int
            ) {
                surfaceHolder = holder
                try { player?.setDisplay(holder) } catch (_: Exception) {}
            }

            override fun surfaceDestroyed(holder: SurfaceHolder) {
                // 退后台/息屏：只摘画面，绝不 pause/release。
                if (surfaceHolder === holder) surfaceHolder = null
                try { player?.setDisplay(null) } catch (_: Exception) {}
            }
        })
        // 领养会话保留的播放器（同集重进零缓冲）。
        if (retainedPlayer != null) {
            player = retainedPlayer
            currentUrl = retainedUrl
            prepared = retainedPrepared
            videoWidth = retainedWidth
            videoHeight = retainedHeight
            bufferedPercent = retainedBuffered
            cencProxy = retainedProxy
            firstFrame = prepared
            buffering = false
            retainedPlayer = null
            retainedUrl = ""
            retainedProxy = null
            surfaceHolder?.let { holder ->
                try { player?.setDisplay(holder) } catch (_: Exception) {}
            }
            applyFixedSurfaceSize(videoWidth, videoHeight)
            player?.let { bindListeners(it) }
        }
    }

    /// Surface 缓冲固定为视频比例（batch122）：默认缓冲
    /// 跟随 View 尺寸，转屏 resize 异步滞后时旧缓冲被
    /// 合成器拉到新 View 尺寸上，画面变形一下。固定
    /// 缓冲比例后合成器只做等比缩放；长边封顶 1920，
    /// 4K 源不分配整幅大缓冲。
    private var fixedSurfaceWidth = 0
    private var fixedSurfaceHeight = 0

    private fun applyFixedSurfaceSize(width: Int, height: Int) {
        if (width <= 0 || height <= 0) return
        val scale = minOf(1.0, 1920.0 / maxOf(width, height))
        val w = (width * scale).toInt().coerceAtLeast(2)
        val h = (height * scale).toInt().coerceAtLeast(2)
        if (w == fixedSurfaceWidth && h == fixedSurfaceHeight) return
        fixedSurfaceWidth = w
        fixedSurfaceHeight = h
        try { surfaceView.holder.setFixedSize(w, h) } catch (_: Exception) {}
    }

    override fun getView(): View = container

    override fun dispose() {
        if (AudioPlaybackService.externalControl === this) {
            AudioPlaybackService.externalControl = null
        }
        // 暂停并保留播放器供同集重进（batch143）；已播完/
        // 出错/未准备好则直接释放，不留僵尸会话。
        val mp = player
        if (mp != null && prepared && !completed && !playbackError &&
            currentUrl.isNotEmpty()
        ) {
            releaseRetained()
            try { mp.pause() } catch (_: Exception) {}
            try { mp.setDisplay(null) } catch (_: Exception) {}
            retainedPlayer = mp
            retainedUrl = currentUrl
            retainedPrepared = prepared
            retainedWidth = videoWidth
            retainedHeight = videoHeight
            retainedBuffered = bufferedPercent
            retainedProxy = cencProxy
            player = null
            cencProxy = null
        } else {
            releasePlayer()
            cencProxy?.stop()
            cencProxy = null
        }
        currentUrl = ""
    }

    private fun releasePlayer() {
        prepared = false
        desiredPlaying = false
        try { player?.setDisplay(null) } catch (_: Exception) {}
        try { player?.stop() } catch (_: Exception) {}
        try { player?.release() } catch (_: Exception) {}
        player = null
    }

    private fun bindListeners(mp: MediaPlayer) {
        mp.setOnInfoListener { _, what, _ ->
            when (what) {
                MediaPlayer.MEDIA_INFO_BUFFERING_START -> buffering = true
                MediaPlayer.MEDIA_INFO_BUFFERING_END -> buffering = false
                MediaPlayer.MEDIA_INFO_VIDEO_RENDERING_START -> {
                    buffering = false
                    firstFrame = true
                }
            }
            false
        }
        mp.setOnBufferingUpdateListener { _, percent -> bufferedPercent = percent }
        mp.setOnVideoSizeChangedListener { _, width, height ->
            if (width > 0) videoWidth = width
            if (height > 0) videoHeight = height
            applyFixedSurfaceSize(videoWidth, videoHeight)
        }
        mp.setOnPreparedListener { preparedPlayer ->
            if (player !== preparedPlayer) return@setOnPreparedListener
            prepared = true
            buffering = false
            videoWidth = preparedPlayer.videoWidth
            videoHeight = preparedPlayer.videoHeight
            applyFixedSurfaceSize(videoWidth, videoHeight)
            try {
                preparedPlayer.setVideoScalingMode(
                    MediaPlayer.VIDEO_SCALING_MODE_SCALE_TO_FIT
                )
            } catch (_: Exception) {}
            try {
                preparedPlayer.playbackParams =
                    preparedPlayer.playbackParams.setSpeed(speed)
            } catch (_: Exception) {}
            if (pendingPositionMs > 0) {
                try { preparedPlayer.seekTo(pendingPositionMs) } catch (_: Exception) {}
            }
            if (desiredPlaying) {
                try { preparedPlayer.start() } catch (_: Exception) {}
            }
            AudioPlaybackService.notifyExternalStateChanged()
        }
        mp.setOnSeekCompleteListener {
            if (prepared) firstFrame = true
        }
        mp.setOnCompletionListener {
            completed = true
            desiredPlaying = false
            AudioPlaybackService.notifyExternalStateChanged()
        }
        mp.setOnErrorListener { _, what, extra ->
            playbackError = true
            errorWhat = what
            errorExtra = extra
            prepared = false
            buffering = false
            desiredPlaying = false
            AudioPlaybackService.notifyExternalStateChanged()
            true
        }
    }

    private fun startPlayer(url: String, headers: Map<String, String>) {
        releasePlayer()
        completed = false
        prepared = false
        bufferedPercent = 0
        playbackError = false
        errorWhat = null
        errorExtra = null
        buffering = true
        firstFrame = false
        videoWidth = 0
        videoHeight = 0
        pausedByExternalControl = false
        desiredPlaying = autoplay
        val mp = MediaPlayer()
        player = mp
        try {
            mp.setWakeMode(context.applicationContext, PowerManager.PARTIAL_WAKE_LOCK)
        } catch (_: Exception) {}
        try { mp.setScreenOnWhilePlaying(true) } catch (_: Exception) {}
        mp.setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                .build()
        )
        surfaceHolder?.let { holder ->
            try { mp.setDisplay(holder) } catch (_: Exception) {}
        }
        bindListeners(mp)
        if (headers.isEmpty()) {
            mp.setDataSource(context, Uri.parse(url))
        } else {
            mp.setDataSource(context, Uri.parse(url), headers)
        }
        mp.prepareAsync()
    }

    // ExternalControl：岛/通知控制同一个视频播放器。
    override fun pause() {
        pausedByExternalControl = true
        desiredPlaying = false
        if (prepared) try { player?.pause() } catch (_: Exception) {}
    }

    override fun resume() {
        pausedByExternalControl = false
        desiredPlaying = true
        if (prepared) try { player?.start() } catch (_: Exception) {}
    }

    override fun seek(positionMs: Int) {
        if (prepared) {
            try { player?.seekTo(positionMs.coerceAtLeast(0)) } catch (_: Exception) {}
        } else {
            pendingPositionMs = positionMs.coerceAtLeast(0)
        }
    }

    override fun snapshot(): Map<String, Any?> = snapshotMap()

    private fun snapshotMap(): Map<String, Any?> {
        val mp = player
        return mapOf(
            "positionMs" to (try { mp?.currentPosition ?: 0 } catch (_: Exception) { 0 }),
            "durationMs" to (try {
                if (prepared) mp?.duration ?: 0 else 0
            } catch (_: Exception) { 0 }),
            "playing" to (try { mp?.isPlaying == true } catch (_: Exception) { false }),
            "completed" to completed,
            "videoWidth" to (try {
                mp?.videoWidth?.takeIf { it > 0 } ?: videoWidth
            } catch (_: Exception) { videoWidth }),
            "videoHeight" to (try {
                mp?.videoHeight?.takeIf { it > 0 } ?: videoHeight
            } catch (_: Exception) { videoHeight }),
            "bufferedPercent" to bufferedPercent,
            "error" to playbackError,
            "errorWhat" to errorWhat,
            "errorExtra" to errorExtra,
            "buffering" to buffering,
            "firstFrame" to firstFrame,
            "prepared" to prepared,
            "currentUrl" to currentUrl,
            "speed" to speed.toDouble(),
            "pausedByExternalControl" to pausedByExternalControl
        )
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
                    // 同地址且播放器已准备好（保留会话重进）：
                    // 不重新 setDataSource/缓冲，位置差大才 seek。
                    if (url.isNotEmpty() && url == currentUrl &&
                        player != null && prepared && !playbackError
                    ) {
                        desiredPlaying = autoplay
                        pausedByExternalControl = false
                        surfaceHolder?.let { holder ->
                            try { player?.setDisplay(holder) } catch (_: Exception) {}
                        }
                        try {
                            val cur = player?.currentPosition ?: 0
                            if (kotlin.math.abs(cur - pendingPositionMs) > 1500) {
                                player?.seekTo(pendingPositionMs)
                            }
                            player?.playbackParams =
                                player!!.playbackParams.setSpeed(speed)
                            if (autoplay) player?.start() else player?.pause()
                        } catch (_: Exception) {}
                        firstFrame = true
                        buffering = false
                        AudioPlaybackService.externalControl = this
                        result.success(null)
                        return
                    }
                    currentUrl = url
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
                    AudioPlaybackService.externalControl = this
                    startPlayer(playUrl, playHeaders)
                    result.success(null)
                }
                "pause" -> {
                    desiredPlaying = false
                    if (prepared) try { player?.pause() } catch (_: Exception) {}
                    result.success(null)
                }
                "resume" -> {
                    pausedByExternalControl = false
                    desiredPlaying = true
                    if (prepared) try { player?.start() } catch (_: Exception) {}
                    result.success(null)
                }
                "seek" -> {
                    seek((call.argument<Number>("positionMs"))?.toInt() ?: 0)
                    result.success(null)
                }
                "setSpeed" -> {
                    speed = (call.argument<Number>("speed"))?.toFloat() ?: 1.0f
                    if (prepared) {
                        try {
                            player?.let {
                                it.playbackParams = it.playbackParams.setSpeed(speed)
                            }
                        } catch (_: Exception) {}
                    }
                    result.success(null)
                }
                "stop" -> {
                    currentUrl = ""
                    releaseRetained()
                    releasePlayer()
                    cencProxy?.stop()
                    cencProxy = null
                    result.success(null)
                }
                "snapshot" -> result.success(snapshotMap())
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("video_error", e.message, null)
        }
    }
}
