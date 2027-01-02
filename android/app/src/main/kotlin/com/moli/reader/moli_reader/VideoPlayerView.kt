package com.moli.reader.moli_reader

import android.content.Context
import android.graphics.SurfaceTexture
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.view.Gravity
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/// 原生视频平台视图：自有 MediaPlayer + TextureView
/// （batch235，原 SurfaceView）。
///
/// 后台返回有声音黑屏根因：SurfaceView 有独立窗口图层，
/// 退后台窗口隐藏时 Surface 被销毁（surfaceDestroyed），
/// 旧实现 setDisplay(null) 摘画面、回前台 surfaceCreated
/// 再 setDisplay(holder) 重挂；Flutter 平台视图的
/// SurfaceView 图层重挂后合成器未必恢复出图，解码器却
/// 一直在播，于是有声音黑屏。TextureView 走普通 View
/// 合成、没有独立图层；再把 SurfaceTexture 保留下来
/// （销毁回调返回 false 不释放、回前台把同一纹理装回），
/// 同一 MediaPlayer 绑的还是同一 Surface：不暂停、
/// 不 seek、不重载、不重挂，画面与声音同一时钟连续。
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
    private val textureView = TextureView(context)
    private val container = FrameLayout(context).apply {
        setBackgroundColor(android.graphics.Color.BLACK)
        addView(
            textureView,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
                Gravity.CENTER
            )
        )
    }
    private val channel = MethodChannel(messenger, "com.moli.reader/video")
    private val handler = Handler(Looper.getMainLooper())
    private var player: MediaPlayer? = null

    /// 保留的纹理与由它建的 Surface：退后台/视图销毁都
    /// 不释放（销毁回调返回 false），回前台/重进装回同一
    /// 纹理，播放器绑的 Surface 从未变过。
    private var surfaceTexture: SurfaceTexture? = null
    private var surface: Surface? = null

    /// 当前播放器已绑的 Surface，相同就不重复 setSurface
    /// （重复重挂正是黑屏/闪帧来源之一）。
    private var playerSurface: Surface? = null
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
    private var currentDecryptKey = ""
    private var cencProxy: CencDecryptProxy? = null

    /// 画质无缝切换（batch235）：新档在 standby 播放器里
    /// 后台 prepare/seek，旧播放器照常播画面声音；全部
    /// 就绪才在同一位置换上，失败/超时/取消只释放
    /// standby，旧画质原样保留（旧实现整章重取+先暂停
    /// 旧画面干等，高画质准备慢就一直转圈）。
    private var standbyPlayer: MediaPlayer? = null
    private var standbyProxy: CencDecryptProxy? = null
    private var standbyUrl = ""
    private var standbyDecryptKey = ""
    private var standbyResult: MethodChannel.Result? = null
    private var standbySeekStage = 0
    private var standbyTimeout: Runnable? = null
    private var standbySeekFallback: Runnable? = null

    companion object {
        // 会话保留播放器（batch143）：退出视频页返回宝藏再
        // 重进同一集，MediaPlayer 暂停保留、同一纹理装回
        // 直接续播，不再 setDataSource 重新缓冲。只保留
        // 一台，播别的地址/主动 stop 时释放。
        private var retainedPlayer: MediaPlayer? = null
        private var retainedUrl = ""
        private var retainedDecryptKey = ""
        private var retainedPrepared = false
        private var retainedWidth = 0
        private var retainedHeight = 0
        private var retainedBuffered = 0
        private var retainedProxy: CencDecryptProxy? = null
        private var retainedTexture: SurfaceTexture? = null
        private var retainedSurface: Surface? = null

        /// 备用播放器（batch258）：详情页预创建，首次进
        /// 播放页 createPlayer 直接领养，不在首帧窗口付
        /// MediaPlayer 构造/原生库加载。只备一台，未用
        /// 不占解码器（未 setDataSource）。
        private var sparePlayer: MediaPlayer? = null

        fun prewarm(context: Context) {
            // 加载 TextureView 类（不挂载、不建纹理）。
            try { TextureView(context) } catch (_: Exception) {}
            if (sparePlayer != null || retainedPlayer != null) return
            try {
                sparePlayer = MediaPlayer()
            } catch (_: Exception) {
                sparePlayer = null
            }
        }

        /// clearCache 失效保留会话（batch283）：旧地址
        /// 播放器释放，再进按新地址完整加载。
        fun releaseRetainedSession() = releaseRetained()

        private fun releaseRetained() {
            try { retainedPlayer?.setSurface(null) } catch (_: Exception) {}
            try { retainedPlayer?.stop() } catch (_: Exception) {}
            try { retainedPlayer?.release() } catch (_: Exception) {}
            retainedPlayer = null
            retainedUrl = ""
            retainedDecryptKey = ""
            retainedPrepared = false
            retainedProxy?.stop()
            retainedProxy = null
            // 被新视图领养的纹理不在这里（领养时已清），
            // 这里释放的是没人再用的保留纹理。
            try { retainedSurface?.release() } catch (_: Exception) {}
            try { retainedTexture?.release() } catch (_: Exception) {}
            retainedSurface = null
            retainedTexture = null
        }
    }

    /// 岛/通知上用户主动暂停：回前台不得自动恢复播放。
    private var pausedByExternalControl = false
    /// 系统焦点丢失暂停（batch317）：与岛上用户暂停区分，
    /// 回前台自动续播；snapshot 回传 Dart 判定。
    private var pausedBySystem = false
    /// resume 未 prepared 时重载用的实际播放地址/头
    /// （CENC 代理地址/防盗链头，batch317）。
    private var reloadUrl = ""
    private var reloadHeaders: Map<String, String> = emptyMap()
    private var standbyPlayUrl = ""
    private var standbyHeaders: Map<String, String> = emptyMap()

    init {
        channel.setMethodCallHandler(this)
        AudioPlaybackService.externalControl = this
        // 先领养保留纹理再装监听：新 TextureView 直接用
        // 同一纹理，播放器绑的 Surface 不变。
        if (retainedTexture != null) {
            surfaceTexture = retainedTexture
            surface = retainedSurface ?: Surface(retainedTexture)
            retainedTexture = null
            retainedSurface = null
            surfaceTexture?.let {
                try { textureView.setSurfaceTexture(it) } catch (_: Exception) {}
            }
        }
        textureView.surfaceTextureListener =
            object : TextureView.SurfaceTextureListener {
                override fun onSurfaceTextureAvailable(
                    st: SurfaceTexture, width: Int, height: Int
                ) {
                    val keep = surfaceTexture
                    if (keep != null && keep !== st) {
                        // 回前台框架给了新纹理：装回保留的
                        // 同一纹理，播放器 Surface 不动。装回
                        // 失败必须改用新纹理（batch277）：旧实现
                        // 吞掉失败，播放器还绑旧纹理、视图显示
                        // 新纹理，有声无画且 bindSurface 因
                        // Surface 相同不再重挂。
                        try {
                            textureView.setSurfaceTexture(keep)
                        } catch (_: Exception) {
                            surfaceTexture = st
                            surface = Surface(st)
                            playerSurface = null
                        }
                    } else if (keep == null) {
                        surfaceTexture = st
                        surface = Surface(st)
                    }
                    applyFixedSurfaceSize(videoWidth, videoHeight)
                    player?.let { bindSurface(it) }
                }

                override fun onSurfaceTextureSizeChanged(
                    st: SurfaceTexture, width: Int, height: Int
                ) {
                    // 缓冲固定为视频比例（见下），View 尺寸
                    // 变化只做等比缩放，不改缓冲不拉伸。
                }

                override fun onSurfaceTextureDestroyed(
                    st: SurfaceTexture
                ): Boolean {
                    // 退后台/息屏/视图销毁：保留纹理不释放
                    // （返回 false），同一播放器继续往同一
                    // Surface 解码，声音画面时钟都不停。
                    return st !== surfaceTexture
                }

                override fun onSurfaceTextureUpdated(st: SurfaceTexture) {
                    // 纹理真收到一帧才是首帧真相（batch277）：
                    // rendering start 信号偶发丢失时靠它兜底，
                    // Dart 不再拿位置推进冒充首帧。
                    if (st === surfaceTexture) firstFrame = true
                }
            }
        // 领养会话保留的播放器（同集重进零缓冲）。
        if (retainedPlayer != null) {
            player = retainedPlayer
            currentUrl = retainedUrl
            currentDecryptKey = retainedDecryptKey
            prepared = retainedPrepared
            videoWidth = retainedWidth
            videoHeight = retainedHeight
            bufferedPercent = retainedBuffered
            cencProxy = retainedProxy
            firstFrame = prepared
            buffering = false
            retainedPlayer = null
            retainedUrl = ""
            retainedDecryptKey = ""
            retainedProxy = null
            // 保留播放器绑的还是保留 Surface，不重挂。
            playerSurface = surface
            applyFixedSurfaceSize(videoWidth, videoHeight)
            player?.let { bindListeners(it) }
        }
    }

    /// 只在 Surface 真变了才 setSurface：同一纹理回前台
    /// 不重挂，解码输出不中断。
    private fun bindSurface(mp: MediaPlayer, force: Boolean = false) {
        val target = surface ?: return
        if (!force && playerSurface === target && player === mp) return
        try {
            if (force) {
                try { mp.setSurface(null) } catch (_: Exception) {}
            }
            mp.setSurface(target)
            if (player === mp) playerSurface = target
        } catch (_: Exception) {
            if (player === mp) playerSurface = null
        }
    }

    /// 有声无画自愈（batch277）：强制摘挂 Surface 逼解码器
    /// 往当前纹理出帧；暂停态 seek 当前位置逼出一帧。
    private fun rebindSurface() {
        val mp = player ?: return
        firstFrame = false
        bindSurface(mp, force = true)
        if (prepared) {
            try {
                if (desiredPlaying) mp.start()
                else mp.seekTo(mp.currentPosition)
            } catch (_: Exception) {}
        }
    }

    /// 纹理缓冲固定为视频比例（batch122/batch235）：
    /// 默认缓冲跟随 View 尺寸，转屏 resize 异步滞后时
    /// 旧缓冲被拉到新 View 尺寸上画面变形一下。固定
    /// 缓冲比例后只做等比缩放；长边封顶 1920，4K 源
    /// 不分配整幅大缓冲。Dart 侧画面盒本身即 contain
    /// 视频比例，纹理填满盒子不变形。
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
        try { surfaceTexture?.setDefaultBufferSize(w, h) }
        catch (_: Exception) {}
    }

    override fun getView(): View = container

    override fun dispose() {
        if (AudioPlaybackService.externalControl === this) {
            AudioPlaybackService.externalControl = null
        }
        cancelStandby()
        // 暂停并保留播放器+纹理供同集重进（batch143）；
        // 已播完/出错/未准备好则直接释放，不留僵尸会话。
        val mp = player
        if (mp != null && prepared && !completed && !playbackError &&
            currentUrl.isNotEmpty()
        ) {
            releaseRetained()
            try { mp.pause() } catch (_: Exception) {}
            // 不摘 Surface：纹理随播放器一起保留，重进装回
            // 同一纹理直接出画面。
            retainedPlayer = mp
            retainedUrl = currentUrl
            retainedDecryptKey = currentDecryptKey
            retainedPrepared = prepared
            retainedWidth = videoWidth
            retainedHeight = videoHeight
            retainedBuffered = bufferedPercent
            retainedProxy = cencProxy
            retainedTexture = surfaceTexture
            retainedSurface = surface
            player = null
            cencProxy = null
        } else {
            releasePlayer()
            cencProxy?.stop()
            cencProxy = null
            try { surface?.release() } catch (_: Exception) {}
            try { surfaceTexture?.release() } catch (_: Exception) {}
            surface = null
            surfaceTexture = null
        }
        currentUrl = ""
    }

    private fun releasePlayer() {
        prepared = false
        desiredPlaying = false
        playerSurface = null
        try { player?.setSurface(null) } catch (_: Exception) {}
        try { player?.stop() } catch (_: Exception) {}
        try { player?.release() } catch (_: Exception) {}
        player = null
    }

    private fun bindListeners(mp: MediaPlayer) {
        mp.setOnInfoListener { infoPlayer, what, _ ->
            if (player !== infoPlayer) return@setOnInfoListener false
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
        mp.setOnBufferingUpdateListener { bufferingPlayer, percent ->
            if (player === bufferingPlayer) bufferedPercent = percent
        }
        mp.setOnVideoSizeChangedListener { sizePlayer, width, height ->
            if (player !== sizePlayer) return@setOnVideoSizeChangedListener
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
                try { preparedPlayer.seekTo(pendingPositionMs) }
                catch (_: Exception) {}
            }
            if (desiredPlaying) {
                try { preparedPlayer.start() } catch (_: Exception) {}
            }
            AudioPlaybackService.notifyExternalStateChanged()
        }
        mp.setOnSeekCompleteListener { seekPlayer ->
            if (player === seekPlayer && prepared) firstFrame = true
        }
        mp.setOnCompletionListener { completedPlayer ->
            if (player !== completedPlayer) return@setOnCompletionListener
            completed = true
            desiredPlaying = false
            AudioPlaybackService.notifyExternalStateChanged()
        }
        mp.setOnErrorListener { errorPlayer, what, extra ->
            if (player !== errorPlayer) return@setOnErrorListener true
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

    private fun createPlayer(): MediaPlayer {
        // 领养详情页预创建的备用播放器（batch258）。
        val mp = sparePlayer?.also { sparePlayer = null } ?: MediaPlayer()
        try {
            mp.setWakeMode(
                context.applicationContext, PowerManager.PARTIAL_WAKE_LOCK
            )
        } catch (_: Exception) {}
        try { mp.setScreenOnWhilePlaying(true) } catch (_: Exception) {}
        mp.setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                .build()
        )
        return mp
    }

    /// CENC 加密流走本地解密代理：返回实际播放地址/头/
    /// 代理（无解密时原样）。主播放与画质 standby 共用，
    /// 切换失败只停 standby 的代理、不动旧的。
    private fun prepareSource(
        url: String,
        headers: Map<String, String>,
        decryptKey: String,
        decryptScheme: String
    ): Triple<String, Map<String, String>, CencDecryptProxy?> {
        if (decryptKey.isNotEmpty() &&
            (decryptScheme.isEmpty() || decryptScheme == "cenc" ||
                decryptScheme == "cens")
        ) {
            val keyBytes = CencDecryptProxy.keyBytesOf(decryptKey)
                ?: throw IllegalArgumentException(
                    "decrypt key 须为 32 位 hex 或 16 字节 base64"
                )
            val proxy = CencDecryptProxy(url, headers, keyBytes)
            return Triple(proxy.start(), emptyMap(), proxy)
        }
        return Triple(url, headers, null)
    }

    private fun startPlayer(url: String, headers: Map<String, String>) {
        if (autoplay) requestFocus()
        cancelStandby()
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
        fixedSurfaceWidth = 0
        fixedSurfaceHeight = 0
        pausedByExternalControl = false
        pausedBySystem = false
        reloadUrl = url
        reloadHeaders = headers
        desiredPlaying = autoplay
        val mp = createPlayer()
        player = mp
        bindSurface(mp)
        bindListeners(mp)
        if (headers.isEmpty()) {
            mp.setDataSource(context, Uri.parse(url))
        } else {
            mp.setDataSource(context, Uri.parse(url), headers)
        }
        mp.prepareAsync()
    }

    // ---- 画质无缝切换（batch235） ----

    private fun clearStandbyTimers() {
        standbyTimeout?.let { handler.removeCallbacks(it) }
        standbySeekFallback?.let { handler.removeCallbacks(it) }
        standbyTimeout = null
        standbySeekFallback = null
    }

    /// 释放 standby 并以错误完成其结果：旧播放器从未被
    /// 暂停/摘画面，失败即原样继续播旧画质。
    private fun failStandby(message: String) {
        val mp = standbyPlayer ?: return
        clearStandbyTimers()
        standbyPlayer = null
        standbyUrl = ""
        standbyDecryptKey = ""
        try { mp.setSurface(null) } catch (_: Exception) {}
        try { mp.stop() } catch (_: Exception) {}
        try { mp.release() } catch (_: Exception) {}
        standbyProxy?.stop()
        standbyProxy = null
        val result = standbyResult
        standbyResult = null
        result?.error("quality_switch_failed", message, null)
    }

    private fun cancelStandby() {
        if (standbyPlayer != null) failStandby("画质切换已取消")
    }

    /// standby 已 prepare 并 seek 到旧播放位置：同一纹理
    /// 上换播放器，旧的随即释放。位置/播放态/倍速/岛
    /// 控制全部延续，不重取整章、不干等转圈。
    private fun finishStandbySwap(mp: MediaPlayer) {
        if (standbyPlayer !== mp) return
        clearStandbyTimers()
        val old = player
        val oldProxy = cencProxy
        val wasDesiredPlaying = desiredPlaying
        standbyPlayer = null
        player = mp
        currentUrl = standbyUrl
        currentDecryptKey = standbyDecryptKey
        standbyUrl = ""
        standbyDecryptKey = ""
        cencProxy = standbyProxy
        standbyProxy = null
        reloadUrl = standbyPlayUrl
        reloadHeaders = standbyHeaders
        prepared = true
        completed = false
        playbackError = false
        errorWhat = null
        errorExtra = null
        buffering = false
        firstFrame = false
        bufferedPercent = 0
        videoWidth = mp.videoWidth
        videoHeight = mp.videoHeight
        fixedSurfaceWidth = 0
        fixedSurfaceHeight = 0
        applyFixedSurfaceSize(videoWidth, videoHeight)
        bindListeners(mp)
        playerSurface = null
        bindSurface(mp)
        try {
            mp.playbackParams = mp.playbackParams.setSpeed(speed)
        } catch (_: Exception) {}
        if (wasDesiredPlaying) {
            try { mp.start() } catch (_: Exception) {}
        }
        // 新档已上屏才释放旧档与旧解密代理。
        if (old != null && old !== mp) {
            try { old.setSurface(null) } catch (_: Exception) {}
            try { old.stop() } catch (_: Exception) {}
            try { old.release() } catch (_: Exception) {}
            oldProxy?.stop()
        }
        val result = standbyResult
        standbyResult = null
        AudioPlaybackService.notifyExternalStateChanged()
        result?.success(null)
    }

    private fun switchQuality(call: MethodCall, result: MethodChannel.Result) {
        val url = call.argument<String>("url") ?: ""
        if (url.isEmpty()) {
            result.error("quality_switch_failed", "画质地址为空", null)
            return
        }
        val requestedDecryptKey = call.argument<String>("decryptKey") ?: ""
        if (url == currentUrl && requestedDecryptKey == currentDecryptKey &&
            player != null && prepared && !playbackError
        ) {
            result.success(null)
            return
        }
        cancelStandby()
        @Suppress("UNCHECKED_CAST")
        val headers = (call.argument<Map<String, Any?>>("headers") ?: emptyMap())
            .mapValues { it.value?.toString() ?: "" }
        speed = (call.argument<Number>("speed"))?.toFloat() ?: speed
        val decryptKey = call.argument<String>("decryptKey") ?: ""
        val decryptScheme =
            (call.argument<String>("decryptScheme") ?: "").lowercase()
        val (playUrl, playHeaders, proxy) = try {
            prepareSource(url, headers, decryptKey, decryptScheme)
        } catch (e: Exception) {
            result.error("quality_switch_failed", e.message, null)
            return
        }
        val mp = createPlayer()
        standbyPlayer = mp
        standbyProxy = proxy
        standbyUrl = url
        standbyDecryptKey = decryptKey
        standbyPlayUrl = playUrl
        standbyHeaders = playHeaders
        standbyResult = result
        standbySeekStage = 0
        // 20 秒准备超时自动取消，旧画质继续播不无限等。
        val timeout = Runnable { failStandby("画质切换超时，已保留当前画质") }
        standbyTimeout = timeout
        handler.postDelayed(timeout, 20_000)
        mp.setOnErrorListener { _, what, extra ->
            failStandby("新画质播放失败（what=$what extra=$extra）")
            true
        }
        mp.setOnPreparedListener { preparedPlayer ->
            if (standbyPlayer !== preparedPlayer) return@setOnPreparedListener
            try {
                preparedPlayer.setVideoScalingMode(
                    MediaPlayer.VIDEO_SCALING_MODE_SCALE_TO_FIT
                )
            } catch (_: Exception) {}
            try {
                preparedPlayer.playbackParams =
                    preparedPlayer.playbackParams.setSpeed(speed)
            } catch (_: Exception) {}
            val oldPosition = try { player?.currentPosition ?: 0 }
            catch (_: Exception) { 0 }
            if (oldPosition <= 500) {
                finishStandbySwap(preparedPlayer)
            } else {
                // 先 seek 到旧位置暖解码，再 seek 到届时旧
                // 位置对齐（第二次在已缓存附近很快），两步
                // 完成才换，位置不回跳。seek 回调丢失有
                // 兜底计时直接换，不挂死。
                val fallback = Runnable { finishStandbySwap(preparedPlayer) }
                standbySeekFallback = fallback
                handler.postDelayed(fallback, 4_000)
                try { preparedPlayer.seekTo(oldPosition) }
                catch (_: Exception) { finishStandbySwap(preparedPlayer) }
            }
        }
        mp.setOnSeekCompleteListener { seekPlayer ->
            if (standbyPlayer !== seekPlayer) return@setOnSeekCompleteListener
            if (standbySeekStage == 0 && desiredPlaying) {
                standbySeekStage = 1
                val oldPosition = try { player?.currentPosition ?: 0 }
                catch (_: Exception) { 0 }
                val drift = try {
                    kotlin.math.abs(seekPlayer.currentPosition - oldPosition)
                } catch (_: Exception) { 0 }
                if (drift > 600) {
                    try { seekPlayer.seekTo(oldPosition) }
                    catch (_: Exception) { finishStandbySwap(seekPlayer) }
                    return@setOnSeekCompleteListener
                }
            }
            finishStandbySwap(seekPlayer)
        }
        try {
            if (playHeaders.isEmpty()) {
                mp.setDataSource(context, Uri.parse(playUrl))
            } else {
                mp.setDataSource(context, Uri.parse(playUrl), playHeaders)
            }
            // 不绑 Surface 后台 prepare：旧画面声音照常。
            mp.prepareAsync()
        } catch (e: Exception) {
            failStandby(e.message ?: "新画质准备失败")
        }
    }

    /// 共享音频焦点（batch241）：视频开播抢焦点，正在播
    /// 的音频自动暂停、视频出声；音频开播抢回去时本视频
    /// 暂停。后台挂岛 owner 同为 video，不误杀。
    private fun requestFocus() {
        MediaAudioFocus.request(context, "video") {
            desiredPlaying = false
            // 焦点丢失不是用户在岛上暂停（batch277）：不标
            // pausedByExternalControl，回前台可自动恢复。
            pausedByExternalControl = false
            pausedBySystem = true
            if (prepared) try { player?.pause() } catch (_: Exception) {}
            AudioPlaybackService.notifyExternalStateChanged()
        }
    }

    // ExternalControl：岛/通知控制同一个视频播放器。
    override fun pause() {
        pausedByExternalControl = true
        pausedBySystem = false
        desiredPlaying = false
        if (prepared) try { player?.pause() } catch (_: Exception) {}
    }

    override fun pauseByFocus() {
        // 系统焦点丢失暂停：与岛上用户暂停区分，回前台自动续。
        desiredPlaying = false
        pausedByExternalControl = false
        pausedBySystem = true
        if (prepared) try { player?.pause() } catch (_: Exception) {}
    }

    override fun resume() {
        requestFocus()
        pausedByExternalControl = false
        pausedBySystem = false
        desiredPlaying = true
        if (prepared) {
            try { player?.start() } catch (_: Exception) {}
        } else if (reloadUrl.isNotEmpty()) {
            // 未 prepared（播放器已死/从未准备，batch317）：
            // 从已记位置按实际地址/头重载并自动播，第一次
            // 点按即播，不再只改意图等第二次。
            pendingPositionMs = pendingPositionMs.coerceAtLeast(
                try { player?.currentPosition ?: 0 } catch (_: Exception) { 0 }
            )
            autoplay = true
            try { startPlayer(reloadUrl, reloadHeaders) } catch (_: Exception) {}
        }
    }

    override fun seek(positionMs: Int) {
        if (prepared) {
            try { player?.seekTo(positionMs.coerceAtLeast(0)) }
            catch (_: Exception) {}
        } else {
            pendingPositionMs = positionMs.coerceAtLeast(0)
        }
    }

    override fun snapshot(): Map<String, Any?> = snapshotMap()

    private fun snapshotMap(): Map<String, Any?> {
        val mp = player
        return mapOf(
            "positionMs" to (try { mp?.currentPosition ?: 0 }
            catch (_: Exception) { 0 }),
            "durationMs" to (try {
                if (prepared) mp?.duration ?: 0 else 0
            } catch (_: Exception) { 0 }),
            "playing" to (try { mp?.isPlaying == true }
            catch (_: Exception) { false }),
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
            "pausedByExternalControl" to pausedByExternalControl,
            "desiredPlaying" to desiredPlaying,
            "pausedBySystem" to pausedBySystem,
            "switchingQuality" to (standbyPlayer != null),
            "surfaceKind" to "texture"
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
                    val headers =
                        (call.argument<Map<String, Any?>>("headers") ?: emptyMap())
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
                        cancelStandby()
                        desiredPlaying = autoplay
                        pausedByExternalControl = false
                        // 同地址重播也强制重挂（batch277）：有声
                        // 无画时 Surface 相同旧逻辑不重挂，黑屏
                        // 原样保留；首帧等纹理更新信号再置真。
                        firstFrame = false
                        player?.let { bindSurface(it, force = true) }
                        try {
                            val cur = player?.currentPosition ?: 0
                            if (kotlin.math.abs(cur - pendingPositionMs) > 1500) {
                                player?.seekTo(pendingPositionMs)
                            }
                            player?.playbackParams =
                                player!!.playbackParams.setSpeed(speed)
                            if (autoplay) {
                                requestFocus()
                                player?.start()
                            } else player?.pause()
                        } catch (_: Exception) {}
                        buffering = false
                        AudioPlaybackService.externalControl = this
                        result.success(null)
                        return
                    }
                    currentUrl = url
                    currentDecryptKey =
                        call.argument<String>("decryptKey") ?: ""
                    cencProxy?.stop()
                    cencProxy = null
                    val decryptKey = call.argument<String>("decryptKey") ?: ""
                    val decryptScheme =
                        (call.argument<String>("decryptScheme") ?: "").lowercase()
                    val (playUrl, playHeaders, proxy) =
                        prepareSource(url, headers, decryptKey, decryptScheme)
                    cencProxy = proxy
                    AudioPlaybackService.externalControl = this
                    startPlayer(playUrl, playHeaders)
                    result.success(null)
                }
                "switchQuality" -> switchQuality(call, result)
                "cancelQualitySwitch" -> {
                    cancelStandby()
                    result.success(null)
                }
                "pause" -> {
                    desiredPlaying = false
                    pausedBySystem = false
                    if (prepared) try { player?.pause() } catch (_: Exception) {}
                    result.success(null)
                }
                "resume" -> {
                    resume()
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
                                it.playbackParams =
                                    it.playbackParams.setSpeed(speed)
                            }
                        } catch (_: Exception) {}
                    }
                    result.success(null)
                }
                "stop" -> {
                    currentUrl = ""
                    currentDecryptKey = ""
                    reloadUrl = ""
                    reloadHeaders = emptyMap()
                    pausedBySystem = false
                    cancelStandby()
                    releaseRetained()
                    releasePlayer()
                    cencProxy?.stop()
                    cencProxy = null
                    result.success(null)
                }
                "rebindSurface" -> {
                    rebindSurface()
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
