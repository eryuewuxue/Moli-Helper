package com.moli.reader.moli_reader

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.media.AudioAttributes
import android.media.MediaMetadata
import android.media.MediaPlayer
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import java.io.File

/**
 * 音频容器后台播放：前台服务 + MediaPlayer + MediaSession。
 * 支持 mp3/m4a/aac/ogg/opus/flac/wav 直链与 HLS(m3u8)，
 * headers（Referer/UA/Cookie）随 setDataSource 带上；
 * 自定义解密字节由 Dart 落临时文件后以 file 路径传入。
 * Dart 侧轮询 snapshot（与 TTS 同口径）。
 */
class AudioPlaybackService : Service() {
    companion object {
        const val ACTION_PLAY = "com.moli.reader.audio.PLAY"
        const val ACTION_PAUSE = "com.moli.reader.audio.PAUSE"
        const val ACTION_RESUME = "com.moli.reader.audio.RESUME"
        const val ACTION_STOP = "com.moli.reader.audio.STOP"
        const val ACTION_SEEK = "com.moli.reader.audio.SEEK"
        const val ACTION_SPEED = "com.moli.reader.audio.SPEED"
        const val ACTION_VOLUME = "com.moli.reader.audio.VOLUME"
        const val ACTION_NEXT = "com.moli.reader.audio.NEXT"
        const val ACTION_PREV = "com.moli.reader.audio.PREV"
        const val ACTION_ATTACH_EXTERNAL = "com.moli.reader.audio.ATTACH_EXTERNAL"
        const val ACTION_DETACH_EXTERNAL = "com.moli.reader.audio.DETACH_EXTERNAL"
        const val ACTION_UPDATE_COVER = "com.moli.reader.audio.UPDATE_COVER"
        const val EXTRA_URL = "url"
        const val EXTRA_FILE = "file"
        const val EXTRA_HEADERS = "headers"
        const val EXTRA_TITLE = "title"
        const val EXTRA_BOOK = "book"
        const val EXTRA_POSITION = "positionMs"
        const val EXTRA_SPEED = "speed"
        const val EXTRA_VOLUME = "volume"
        const val EXTRA_COVER = "coverBytes"
        const val EXTRA_DECRYPT_SCHEME = "decryptScheme"
        const val EXTRA_DECRYPT_KEY = "decryptKey"
        const val EXTRA_DECRYPT_KID = "decryptKid"
        private const val CHANNEL_ID = "moli_audio_playback"
        private const val NOTIFICATION_ID = 41376

        @Volatile private var running = false
        @Volatile private var instance: AudioPlaybackService? = null

        /** play intent 已发出但服务尚未创建/未处理（batch266）：
         * 首次点进 startForegroundService 异步建服务，期间
         * snapshot 回 idle 会让 Dart 误判服务丢失切暂停态；
         * 待处理期间报 preparing，playInternal 处理时清除。 */
        @Volatile private var playPending = false

        /** 视频同播放器后台模式：服务只提供前台通知/MediaSession，
         * 播放仍由视频页同一个 MediaPlayer 连续进行，不另起音频
         * 播放器交接（交接必然暂停、旧位置重播、回前台再 seek）。 */
        interface ExternalControl {
            fun pause()
            fun pauseByFocus()
            fun resume()
            fun seek(positionMs: Int)
            fun snapshot(): Map<String, Any?>
        }
        @Volatile var externalControl: ExternalControl? = null
        fun notifyExternalStateChanged() {
            instance?.let { svc ->
                if (svc.externalMode) {
                    svc.syncExternalState()
                    try { svc.updateSession(); svc.notifyUpdate() } catch (_: Exception) {}
                }
            }
        }

        /** 章节切换回调（通知/耳机上一章下一章）：Dart 轮询 snapshot
         *  的 pendingChapterDelta 消费，服务本身不解析下一章地址。 */
        @Volatile var pendingChapterDelta = 0

        fun send(context: Context, intent: Intent) {
            when (intent.action) {
                ACTION_PLAY -> playPending = true
                ACTION_STOP -> playPending = false
            }
            if (running) context.startService(intent)
            else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                context.startForegroundService(intent)
            else context.startService(intent)
        }

        fun snapshot(): Map<String, Any?> {
            val s = instance ?: return hashMapOf(
                "state" to if (playPending) "preparing" else "idle",
                "positionMs" to 0, "durationMs" to 0,
                "speed" to 1.0, "title" to "", "bookTitle" to "",
                "error" to "", "pendingChapterDelta" to pendingChapterDelta,
                "foregroundFailed" to false, "notificationsEnabled" to true,
            )
            return s.snapshotInternal()
        }

        fun consumeChapterDelta(): Int {
            val d = pendingChapterDelta
            pendingChapterDelta = 0
            return d
        }
    }

    private var player: MediaPlayer? = null
    private var session: MediaSession? = null
    private var state = "idle" // idle|preparing|playing|paused|completed|error
    private var title = ""
    private var bookTitle = ""
    private var speed = 1.0f
    private var volume = 1.0f
    private var error = ""
    private var prepared = false
    // batch214：缓冲中只报 preparing（界面只转圈），真出声
    // 才报 playing。旧实现无缓冲监听，onPrepared seek+start
    // 立刻报 playing，缓冲未到时暂停按钮先闪一下才出声。
    private var buffering = false
    private var wantPlaying = false
    private var bufferedPercent = 0
    private var pendingSeekMs = 0
    private var artwork: Bitmap? = null
    private var cencProxy: CencDecryptProxy? = null
    private var externalMode = false
    /// startForeground 失败（batch317）：snapshot 回报，
    /// Dart 提示用户，不再静默不上岛。
    private var foregroundFailed = false

    override fun onCreate() {
        super.onCreate()
        instance = this
        running = true
        try { createChannel() } catch (_: Exception) {}
        try {
        session = MediaSession(this, "MoliAudio").also { ms ->
            ms.setCallback(object : MediaSession.Callback() {
                override fun onPlay() = resumeInternal()
                override fun onPause() = pauseInternal()
                override fun onStop() = stopInternal()
                override fun onSeekTo(pos: Long) = seekInternal(pos.toInt())
                override fun onSkipToNext() { pendingChapterDelta += 1 }
                override fun onSkipToPrevious() { pendingChapterDelta -= 1 }
                override fun onFastForward() =
                    seekInternal(currentPosition() + 15000)
                override fun onRewind() =
                    seekInternal((currentPosition() - 15000).coerceAtLeast(0))
            })
            ms.isActive = true
        }
        } catch (_: Exception) {
            session = null
        }
        // startForegroundService 后必须尽快前台化；通知构建/类型异常
        // 不能让进程闪退，降级为最小通知再试。
        try {
            val notification = try { buildNotification() } catch (_: Exception) {
                val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                    Notification.Builder(this, CHANNEL_ID)
                else Notification.Builder(this)
                b.setContentTitle("茉莉音频")
                    .setSmallIcon(android.R.drawable.ic_media_play).build()
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID, notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (_: Exception) {
            // 前台化失败时不崩进程；播放仍尝试，状态经
            // snapshot 回报 Dart 提示（batch317），区分
            // 通知权限未授予与系统限制后台启动。
            foregroundFailed = true
            state = "error"
            error = if (!notificationsEnabled())
                "通知权限未授予，后台播放无法显示播放通知"
            else "系统限制后台启动播放服务，退后台可能暂停"
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
        when (intent?.action) {
            ACTION_PLAY -> playInternal(intent)
            ACTION_PAUSE -> pauseInternal()
            ACTION_RESUME -> resumeInternal()
            ACTION_STOP -> stopInternal()
            ACTION_SEEK -> seekInternal(intent.getIntExtra(EXTRA_POSITION, 0))
            ACTION_SPEED -> {
                speed = intent.getDoubleExtra(EXTRA_SPEED, 1.0).toFloat()
                    .coerceIn(0.5f, 3.0f)
                applySpeed()
            }
            ACTION_VOLUME -> {
                volume = intent.getDoubleExtra(EXTRA_VOLUME, 1.0).toFloat()
                    .coerceIn(0f, 1f)
                player?.setVolume(volume, volume)
            }
            ACTION_NEXT -> pendingChapterDelta += 1
            ACTION_PREV -> pendingChapterDelta -= 1
            ACTION_ATTACH_EXTERNAL -> attachExternal(intent)
            ACTION_DETACH_EXTERNAL -> detachExternal()
            ACTION_UPDATE_COVER -> {
                CoverArtwork.decode(intent.getByteArrayExtra(EXTRA_COVER))
                    ?.let { artwork = it }
                try { updateSession(); notifyUpdate() } catch (_: Exception) {}
            }
        }
        } catch (e: Exception) {
            state = "error"
            error = "播放失败：${e.message}"
            try { notifyUpdate() } catch (_: Exception) {}
        }
        return START_STICKY
    }

    /// 共享音频焦点（batch241）：externalMode 是视频后台
    /// 挂岛，owner=video 与视频播放器同一，不误杀自己；
    /// 音频开播 owner=audio，抢焦点时旧视频自动暂停。
    private fun requestFocus(): Boolean {
        return if (externalMode) {
            // 焦点丢失走 pauseByFocus（batch277）：不冒充用户
            // 在岛上暂停，回前台 Dart 可自动恢复播放。
            MediaAudioFocus.request(this, "video") {
                try { externalControl?.pauseByFocus() } catch (_: Exception) {}
                syncExternalState()
                try { updateSession(); notifyUpdate() } catch (_: Exception) {}
            }
        } else {
            MediaAudioFocus.request(this, "audio") { pauseInternal() }
        }
    }

    private fun notificationsEnabled(): Boolean = try {
        getSystemService(NotificationManager::class.java)
            ?.areNotificationsEnabled() ?: true
    } catch (_: Exception) { true }

    private fun attachExternal(intent: Intent) {
        // 同一视频播放器继续播：只挂前台服务/岛，不创建第二个播放器。
        releasePlayer()
        externalMode = true
        title = intent.getStringExtra(EXTRA_TITLE) ?: ""
        bookTitle = intent.getStringExtra(EXTRA_BOOK) ?: ""
        CoverArtwork.decode(intent.getByteArrayExtra(EXTRA_COVER))
            ?.let { artwork = it }
        speed = intent.getDoubleExtra(EXTRA_SPEED, 1.0).toFloat()
            .coerceIn(0.5f, 3.0f)
        if (!foregroundFailed) error = ""
        requestFocus()
        syncExternalState()
        try { updateSession(); notifyUpdate() } catch (_: Exception) {}
    }

    private fun detachExternal() {
        // 回前台只撤通知/岛，视频播放器不暂停、不 seek、不重载。
        externalMode = false
        state = "idle"
        try { updateSession() } catch (_: Exception) {}
        try { stopForeground(STOP_FOREGROUND_REMOVE) } catch (_: Exception) {}
        try { stopSelf() } catch (_: Exception) {}
    }

    private fun syncExternalState() {
        val snap = try { externalControl?.snapshot() } catch (_: Exception) { null }
        if (foregroundFailed) return
        state = when {
            snap == null -> "preparing"
            snap["error"] == true -> "error"
            snap["completed"] == true -> "completed"
            snap["playing"] == true -> "playing"
            snap["prepared"] == true -> "paused"
            else -> "preparing"
        }
        (snap?.get("speed") as? Number)?.let {
            speed = it.toFloat().coerceIn(0.5f, 3.0f)
        }
    }

    private fun playInternal(intent: Intent) {
        playPending = false
        externalMode = false
        title = intent.getStringExtra(EXTRA_TITLE) ?: ""
        bookTitle = intent.getStringExtra(EXTRA_BOOK) ?: ""
        // 岛/通知封面：带字节才更新（切章重发同封面），无字节保留旧图。
        CoverArtwork.decode(intent.getByteArrayExtra(EXTRA_COVER))
            ?.let { artwork = it }
        speed = intent.getDoubleExtra(EXTRA_SPEED, 1.0).toFloat()
            .coerceIn(0.5f, 3.0f)
        pendingSeekMs = intent.getIntExtra(EXTRA_POSITION, 0)
        val url = intent.getStringExtra(EXTRA_URL)
        val file = intent.getStringExtra(EXTRA_FILE)
        @Suppress("UNCHECKED_CAST")
        val headers = intent.getSerializableExtra(EXTRA_HEADERS)
            as? HashMap<String, String> ?: hashMapOf()
        requestFocus()
        releasePlayer()
        state = "preparing"
        error = ""
        prepared = false
        buffering = false
        wantPlaying = true
        bufferedPercent = 0
        val mp = MediaPlayer()
        player = mp
        try { mp.setWakeMode(applicationContext, PowerManager.PARTIAL_WAKE_LOCK) } catch (_: Exception) {}
        mp.setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                .build()
        )
        // 缓冲进度（batch98）：进度条缓存可视化 secondary 段。
        mp.setOnBufferingUpdateListener { _, percent ->
            bufferedPercent = percent
        }
        mp.setOnInfoListener { infoPlayer, what, _ ->
            if (player === infoPlayer) {
                when (what) {
                    MediaPlayer.MEDIA_INFO_BUFFERING_START -> {
                        buffering = true
                        if (wantPlaying && prepared) state = "preparing"
                    }
                    MediaPlayer.MEDIA_INFO_BUFFERING_END -> {
                        buffering = false
                        if (wantPlaying && prepared) {
                            state = "playing"
                        } else if (prepared && state == "preparing") {
                            // 缓冲中已暂停（batch259）：缓冲结束
                            // 不得自行出声而状态仍 paused，图标
                            // 与实际播放不一致，真停播放器。
                            try { infoPlayer.pause() } catch (_: Exception) {}
                            state = "paused"
                        }
                    }
                }
                try { updateSession(); notifyUpdate() } catch (_: Exception) {}
            }
            false
        }
        mp.setOnPreparedListener {
            try {
                prepared = true
                if (pendingSeekMs > 0) it.seekTo(pendingSeekMs)
                applySpeed()
                it.setVolume(volume, volume)
                if (wantPlaying) {
                    it.start()
                    // seek 后还要缓冲时先报 preparing 转圈，
                    // 缓冲结束监听再切 playing。
                    state = if (buffering) "preparing" else "playing"
                } else {
                    state = "paused"
                }
            } catch (e: Exception) {
                state = "error"; error = "播放失败：${e.message}"
            }
            try { updateSession(); notifyUpdate() } catch (_: Exception) {}
        }
        mp.setOnCompletionListener {
            wantPlaying = false
            buffering = false
            state = "completed"
            try { updateSession(); notifyUpdate() } catch (_: Exception) {}
        }
        mp.setOnErrorListener { _, what, extra ->
            wantPlaying = false
            buffering = false
            state = "error"
            error = "播放失败（$what/$extra），地址可能已过期或格式不支持"
            try { updateSession(); notifyUpdate() } catch (_: Exception) {}
            true
        }
        try {
            // CENC 加密流（视频后台交接，红果）：本地解密代理边下
            // 边解，MediaPlayer 只连 127.0.0.1 明文地址，后台不无声。
            cencProxy?.stop(); cencProxy = null
            var playUrl = url
            var playHeaders: Map<String, String> = headers
            val decryptKey = intent.getStringExtra(EXTRA_DECRYPT_KEY) ?: ""
            val decryptScheme =
                (intent.getStringExtra(EXTRA_DECRYPT_SCHEME) ?: "").lowercase()
            if (!url.isNullOrEmpty() && decryptKey.isNotEmpty() &&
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
            when {
                !file.isNullOrEmpty() -> mp.setDataSource(File(file).absolutePath)
                !playUrl.isNullOrEmpty() ->
                    mp.setDataSource(applicationContext, Uri.parse(playUrl), playHeaders)
                else -> throw IllegalArgumentException("无播放地址")
            }
            mp.prepareAsync()
        } catch (e: Exception) {
            state = "error"
            error = "播放失败：${e.message}"
        }
        try { updateSession(); notifyUpdate() } catch (_: Exception) {}
    }

    private fun applySpeed() {
        val mp = player ?: return
        if (!prepared) return
        try {
            mp.playbackParams = mp.playbackParams.setSpeed(speed)
        } catch (_: Exception) {
        }
    }

    private fun currentPosition(): Int =
        if (externalMode) {
            try {
                (externalControl?.snapshot()?.get("positionMs") as? Number)
                    ?.toInt() ?: 0
            } catch (_: Exception) { 0 }
        } else {
            try { player?.currentPosition ?: 0 } catch (_: Exception) { 0 }
        }

    private fun pauseInternal() {
        if (externalMode) {
            try { externalControl?.pause() } catch (_: Exception) {}
            syncExternalState()
            try { updateSession(); notifyUpdate() } catch (_: Exception) {}
            return
        }
        wantPlaying = false
        try {
            // 缓冲中 isPlaying 可能为 false（batch259）：已
            // prepared 就真停，否则缓冲结束自行出声而状态
            // 已落 paused，图标显示暂停态却在播放。
            if (prepared) player?.pause()
        } catch (_: Exception) {
        }
        // 缓冲中暂停也落 paused，缓冲结束监听凭 wantPlaying
        // 不再把状态冲回 playing。
        if (prepared && (state == "playing" || state == "preparing")) {
            state = "paused"
        }
        try { updateSession(); notifyUpdate() } catch (_: Exception) {}
    }

    private fun resumeInternal() {
        requestFocus()
        if (externalMode) {
            try { externalControl?.resume() } catch (_: Exception) {}
            syncExternalState()
            try { updateSession(); notifyUpdate() } catch (_: Exception) {}
            return
        }
        wantPlaying = true
        try {
            player?.start()
            if (prepared) state = if (buffering) "preparing" else "playing"
        } catch (_: Exception) {
        }
        try { updateSession(); notifyUpdate() } catch (_: Exception) {}
    }

    private fun seekInternal(positionMs: Int) {
        val target = positionMs.coerceAtLeast(0)
        if (externalMode) {
            try { externalControl?.seek(target) } catch (_: Exception) {}
            updateSession()
            return
        }
        if (!prepared) {
            pendingSeekMs = target
            return
        }
        try { player?.seekTo(target) } catch (_: Exception) {}
        updateSession()
    }

    private fun stopInternal() {
        if (externalMode) {
            // 通知停止只暂停同一视频播放器并撤岛，不销毁视频页播放器。
            try { externalControl?.pause() } catch (_: Exception) {}
            detachExternal()
            return
        }
        releasePlayer()
        state = "idle"
        try { updateSession() } catch (_: Exception) {}
        try { stopForeground(STOP_FOREGROUND_REMOVE) } catch (_: Exception) {}
        try { stopSelf() } catch (_: Exception) {}
    }

    private fun releasePlayer() {
        try { player?.stop() } catch (_: Exception) {}
        try { player?.release() } catch (_: Exception) {}
        player = null
        prepared = false
        buffering = false
        wantPlaying = false
        // 注意：playInternal 先 releasePlayer 再起新代理，顺序安全；
        // stop/onDestroy 经此停代理不泄漏本地端口。
        try { cencProxy?.stop() } catch (_: Exception) {}
        cencProxy = null
    }

    override fun onDestroy() {
        releasePlayer()
        session?.release()
        if (instance === this) instance = null
        running = false
        super.onDestroy()
    }

    private fun snapshotInternal(): Map<String, Any?> {
        if (externalMode) syncExternalState()
        val externalSnap = if (externalMode) {
            try { externalControl?.snapshot() } catch (_: Exception) { null }
        } else null
        // 状态以播放器真值为准（batch278）：缓冲事件丢失时
        // state 变量会停在 preparing/paused 而实际已出声，
        // 图标停在播放三角。isPlaying 为真一律报 playing。
        val nativePlaying = if (externalMode) {
            externalSnap?.get("playing") == true
        } else {
            try { prepared && player?.isPlaying == true }
            catch (_: Exception) { false }
        }
        if (nativePlaying && state != "playing" && !externalMode) {
            state = "playing"
            buffering = false
        }
        return hashMapOf(
        // 服务已建但 play intent 还在队列：报 preparing
        // 不报 idle（batch266，同 companion snapshot）。
        "state" to if (playPending && state == "idle") "preparing" else state,
        "playing" to nativePlaying,
        "positionMs" to currentPosition(),
        "durationMs" to ((externalSnap?.get("durationMs") as? Number)?.toInt()
            ?: (try {
                if (prepared) player?.duration ?: 0 else 0
            } catch (_: Exception) { 0 })),
        "speed" to speed.toDouble(),
        "title" to title,
        "bookTitle" to bookTitle,
        "error" to error,
        "pendingChapterDelta" to pendingChapterDelta,
        "bufferedPercent" to ((externalSnap?.get("bufferedPercent") as? Number)
            ?.toInt() ?: bufferedPercent),
        "external" to externalMode,
        "foregroundFailed" to foregroundFailed,
        "notificationsEnabled" to notificationsEnabled(),
        )
    }

    private fun updateSession() {
        val ms = session ?: return
        try { updateSessionInternal(ms) } catch (_: Exception) {}
    }

    private fun updateSessionInternal(ms: MediaSession) {
        ms.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, title)
                .putString(MediaMetadata.METADATA_KEY_ALBUM, bookTitle)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, bookTitle)
                .apply {
                    artwork?.let {
                        putBitmap(MediaMetadata.METADATA_KEY_ART, it)
                        putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, it)
                        putBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON, it)
                    }
                }
                .putLong(
                    MediaMetadata.METADATA_KEY_DURATION,
                    (snapshotInternal()["durationMs"] as Int).toLong()
                )
                .build()
        )
        val pbState = when (state) {
            "playing" -> PlaybackState.STATE_PLAYING
            "paused" -> PlaybackState.STATE_PAUSED
            "preparing" -> PlaybackState.STATE_BUFFERING
            else -> PlaybackState.STATE_STOPPED
        }
        ms.setPlaybackState(
            PlaybackState.Builder()
                .setState(pbState, currentPosition().toLong(), speed)
                .setActions(
                    PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
                        PlaybackState.ACTION_STOP or PlaybackState.ACTION_SEEK_TO or
                        PlaybackState.ACTION_SKIP_TO_NEXT or
                        PlaybackState.ACTION_SKIP_TO_PREVIOUS or
                        PlaybackState.ACTION_FAST_FORWARD or
                        PlaybackState.ACTION_REWIND
                )
                .build()
        )
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID, "音频播放", NotificationManager.IMPORTANCE_LOW
            )
        )
    }

    private fun servicePending(action: String, code: Int): PendingIntent =
        PendingIntent.getService(
            this, code,
            Intent(this, AudioPlaybackService::class.java).setAction(action),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

    private fun buildNotification(): Notification {
        val openIntent = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            Notification.Builder(this, CHANNEL_ID)
        else Notification.Builder(this)
        return builder
            .setContentTitle(title.ifEmpty { bookTitle.ifEmpty { "茉莉音频" } })
            .setContentText(bookTitle)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .apply { artwork?.let { setLargeIcon(it) } }
            .setContentIntent(openIntent)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .setOngoing(state == "playing" || state == "preparing")
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_previous, "上一章",
                    servicePending(ACTION_PREV, 1)
                ).build()
            )
            .addAction(
                if (state == "playing")
                    Notification.Action.Builder(
                        android.R.drawable.ic_media_pause, "暂停",
                        servicePending(ACTION_PAUSE, 2)
                    ).build()
                else
                    Notification.Action.Builder(
                        android.R.drawable.ic_media_play, "播放",
                        servicePending(ACTION_RESUME, 3)
                    ).build()
            )
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_next, "下一章",
                    servicePending(ACTION_NEXT, 4)
                ).build()
            )
            .setStyle(
                Notification.MediaStyle()
                    .setMediaSession(session?.sessionToken)
                    .setShowActionsInCompactView(0, 1, 2)
            )
            .build()
    }

    private fun notifyUpdate() {
        try {
            val manager = getSystemService(NotificationManager::class.java)
            manager?.notify(NOTIFICATION_ID, buildNotification())
        } catch (_: Exception) {}
    }
}
