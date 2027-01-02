package com.moli.reader.moli_reader

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.MediaPlayer
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import java.io.File
import java.util.Locale

/**
 * Reads a prepared chapter with the Android system TTS engine.
 * Playback lives in a foreground service so it continues with the screen off.
 */
class TtsPlaybackService : Service(), TextToSpeech.OnInitListener {
    companion object {
        const val ACTION_PREPARE = "com.moli.reader.tts.PREPARE"
        const val ACTION_PLAY = "com.moli.reader.tts.PLAY"
        const val ACTION_PAUSE = "com.moli.reader.tts.PAUSE"
        const val ACTION_RESUME = "com.moli.reader.tts.RESUME"
        const val ACTION_STOP = "com.moli.reader.tts.STOP"
        const val ACTION_SPEED = "com.moli.reader.tts.SPEED"
        const val ACTION_VOICE = "com.moli.reader.tts.VOICE"
        const val ACTION_JUMP = "com.moli.reader.tts.JUMP"
        const val ACTION_PLAY_FILE = "com.moli.reader.tts.PLAY_FILE"
        const val EXTRA_TITLE = "title"
        const val EXTRA_BOOK = "book"
        const val EXTRA_CHUNKS = "chunks"
        const val EXTRA_SPEED = "speed"
        const val EXTRA_VOICE = "voice"
        const val EXTRA_INDEX = "index"
        const val EXTRA_COVER = "coverBytes"
        const val EXTRA_VOICES = "voices"
        const val EXTRA_FILE = "filePath"
        private const val CHANNEL_ID = "moli_tts_playback"
        private const val NOTIFICATION_ID = 41375
        private const val UTTERANCE = "moli-tts-"

        @Volatile
        private var running = false

        @Volatile
        private var instance: TtsPlaybackService? = null

        fun send(context: Context, intent: Intent) {
            if (running) {
                context.startService(intent)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun snapshot(): Map<String, Any?> {
            val service = instance ?: return hashMapOf(
                "state" to "idle",
                "chunkIndex" to 0,
                "chunkCount" to 0,
                "speed" to 1.0,
                "title" to "",
                "bookTitle" to "",
                "voiceName" to "",
                "voice" to "",
                "error" to "",
                "notice" to "",
                "voices" to emptyList<Map<String, Any?>>(),
            )
            return service.snapshotInternal()
        }
    }

    private var tts: TextToSpeech? = null
    private var ready = false
    private var state = "idle"
    private var chapters: List<String> = emptyList()
    private var index = 0
    private var title = ""
    private var bookTitle = ""
    private var speed = 1.0f
    private var voice = ""
    private var chunkVoices: List<String> = emptyList()
    private var fileMode = false
    private var error = ""
    private var session: MediaSession? = null
    private var artwork: Bitmap? = null

    // 微软 Edge 神经语音（voice 以 "edge:" 开头）：合成 mp3 后用
    // MediaPlayer 播放；失败置 edgeFailed 并回退系统 TTS，notice
    // 把原因带回 Dart 明确提示，不静默切换。
    private var notice = ""
    private var engineFailed = false
    private var edgeFailed = false
    private var player: MediaPlayer? = null
    private var playerChunkIndex = -1
    private var edgeTask: EdgeTtsClient.Task? = null
    private var prefetchTask: EdgeTtsClient.Task? = null
    private var edgeGen = 0
    private val audioCache = HashMap<Int, ByteArray>()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var focusRequest: AudioFocusRequest? = null

    private val currentVoice: String get() = chunkVoices.getOrNull(index) ?: voice
    private val isEdgeVoice: Boolean get() = currentVoice.startsWith("edge:")
    private val edgeActive: Boolean get() = isEdgeVoice && !edgeFailed

    override fun onCreate() {
        super.onCreate()
        instance = this
        running = true
        createNotificationChannel()
        session = MediaSession(this, "MoliTts").also { mediaSession ->
            mediaSession.setCallback(object : MediaSession.Callback() {
                override fun onPlay() { resumeInternal() }
                override fun onPause() { pauseInternal() }
                override fun onStop() { stopInternal() }
                override fun onSkipToNext() { jumpTo(index + 1) }
                override fun onSkipToPrevious() { jumpTo(index - 1) }
            })
            mediaSession.isActive = true
        }
        tts = TextToSpeech(applicationContext, this)
        startForeground(NOTIFICATION_ID, buildNotification())
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onInit(status: Int) {
        if (status != TextToSpeech.SUCCESS) {
            engineFailed = true
            // 微软语音不依赖系统引擎；只有回退时才需要它。
            if (!edgeActive) {
                state = "error"
                error = "系统语音引擎不可用"
            }
            updateSession()
            notifyUpdate()
            return
        }
        ready = true
        tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) {}

            override fun onRangeStart(
                utteranceId: String?,
                start: Int,
                end: Int,
                frame: Int
            ) {
                if (utteranceId != activeUtterance || state != "speaking") return
                val length = chapters.getOrNull(index)?.length ?: return
                lastSpokenStart = (spokenBaseOffset + start).coerceIn(0, length)
            }

            override fun onDone(utteranceId: String?) {
                if (edgeActive) return
                if (state != "speaking") return
                if (utteranceId != activeUtterance) return
                if (index + 1 < chapters.size) {
                    index += 1
                    speakCurrent(0)
                } else {
                    state = "completed"
                    updateSession()
                    notifyUpdate()
                }
            }

            @Deprecated("Deprecated in Java")
            override fun onError(utteranceId: String?) {
                onError(utteranceId, -3)
            }

            override fun onError(utteranceId: String?, errorCode: Int) {
                if (edgeActive) return
                state = "error"
                error = when (errorCode) {
                    -6, -7 -> "在线音色需要网络连接"
                    -3 -> "这段内容暂时无法合成语音"
                    -4, -9 -> "系统语音引擎不可用"
                    else -> "朗读暂时不可用"
                }
                updateSession()
                notifyUpdate()
            }

            override fun onStop(utteranceId: String?, interrupted: Boolean) {
                // Pause/stop/jump already own the state transition.
            }
        })
        applyEngineOptions()
        // 只有等系统引擎的 preparing 状态才在这里开读；微软语音
        // 可能已经在播，不能被迟到的 onInit 重启。
        if (state == "preparing" && chapters.isNotEmpty()) speakCurrent()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_PREPARE -> ensureForeground()
            ACTION_PLAY -> {
                ensureForeground()
                chapters = intent.getStringArrayListExtra(EXTRA_CHUNKS)?.filter { it.isNotBlank() } ?: emptyList()
                index = intent.getIntExtra(EXTRA_INDEX, 0).coerceIn(0, maxOf(0, chapters.size - 1))
                title = intent.getStringExtra(EXTRA_TITLE).orEmpty()
                bookTitle = intent.getStringExtra(EXTRA_BOOK).orEmpty()
                // 岛/通知封面：带字节才更新，无字节保留旧图。
                CoverArtwork.decode(intent.getByteArrayExtra(EXTRA_COVER))
                    ?.let { artwork = it }
                speed = (intent.getDoubleExtra(EXTRA_SPEED, speed.toDouble()).toFloat()).coerceIn(0.5f, 2.5f)
                val incomingVoice = intent.getStringExtra(EXTRA_VOICE)
                if (incomingVoice != null) voice = incomingVoice
                chunkVoices = intent.getStringArrayListExtra(EXTRA_VOICES) ?: emptyList()
                fileMode = false
                error = ""
                notice = ""
                edgeFailed = false
                lastSpokenStart = 0
                cancelEdgeWork(releasePlayer = true)
                audioCache.clear()
                if (chapters.isEmpty()) {
                    state = "error"
                    error = "当前章节没有可朗读的文字"
                    updateSession()
                    notifyUpdate()
                } else {
                    if (ready) applyEngineOptions()
                    // 微软语音不等系统引擎初始化；系统语音未就绪时
                    // speakCurrent 自行置 preparing 等 onInit。
                    speakCurrent(0)
                }
            }
            ACTION_PLAY_FILE -> {
                ensureForeground()
                chapters = listOf(intent.getStringExtra(EXTRA_CHUNKS) ?: "")
                chunkVoices = emptyList()
                fileMode = true
                index = 0
                title = intent.getStringExtra(EXTRA_TITLE).orEmpty()
                bookTitle = intent.getStringExtra(EXTRA_BOOK).orEmpty()
                CoverArtwork.decode(intent.getByteArrayExtra(EXTRA_COVER))?.let { artwork = it }
                speed = (intent.getDoubleExtra(EXTRA_SPEED, speed.toDouble()).toFloat()).coerceIn(0.5f, 2.5f)
                error = ""; notice = ""; edgeFailed = false; lastSpokenStart = 0
                cancelEdgeWork(releasePlayer = true)
                val path = intent.getStringExtra(EXTRA_FILE).orEmpty()
                if (path.isEmpty()) {
                    state = "error"; error = "合成音频文件为空"; updateSession(); notifyUpdate()
                } else {
                    state = "speaking"; requestFocus(); updateSession(); notifyUpdate()
                    playAudioFile(path)
                }
            }
            ACTION_PAUSE -> pauseInternal()
            ACTION_RESUME -> resumeInternal()
            ACTION_STOP -> stopInternal()
            ACTION_SPEED -> {
                speed = intent.getDoubleExtra(EXTRA_SPEED, speed.toDouble()).toFloat().coerceIn(0.5f, 2.5f)
                if (edgeActive || fileMode) {
                    // 合成恒为原速，倍速走 MediaPlayer 变速不变调，
                    // 缓存音频与预取都不受倍速影响。
                    applyPlayerSpeed()
                    notifyUpdate()
                } else {
                    tts?.setSpeechRate(speed)
                    notifyUpdate()
                    if (state == "speaking") speakCurrent(lastSpokenStart)
                }
            }
            ACTION_VOICE -> {
                voice = intent.getStringExtra(EXTRA_VOICE).orEmpty()
                chunkVoices = emptyList()
                fileMode = false
                edgeFailed = false
                notice = ""
                cancelEdgeWork(releasePlayer = true)
                audioCache.clear()
                if (ready) applyEngineOptions()
                notifyUpdate()
                // 换声音从本段开头重读；暂停中则等恢复时按新声音读。
                if (state == "speaking") speakCurrent(0)
            }
            ACTION_JUMP -> {
                jumpTo(intent.getIntExtra(EXTRA_INDEX, index))
            }
        }
        return START_NOT_STICKY
    }

    private fun ensureForeground() {
        notifyUpdate()
    }

    private fun applyEngineOptions() {
        val engine = tts ?: return
        if (currentVoice.isEmpty() || isEdgeVoice) {
            if (engine.setLanguage(Locale.SIMPLIFIED_CHINESE) < TextToSpeech.LANG_AVAILABLE) {
                engine.setLanguage(Locale.getDefault())
            }
        } else {
            val selected = engine.voices?.firstOrNull { it.name == currentVoice }
            if (selected != null) {
                engine.voice = selected
                engine.setLanguage(selected.locale)
            } else if (engine.setLanguage(Locale.SIMPLIFIED_CHINESE) < TextToSpeech.LANG_AVAILABLE) {
                engine.setLanguage(Locale.getDefault())
            }
        }
        engine.setSpeechRate(speed)
        engine.setPitch(1.0f)
    }

    @Volatile
    private var activeUtterance: String? = null
    @Volatile
    private var spokenBaseOffset: Int = 0
    @Volatile
    private var lastSpokenStart: Int = 0
    private var utteranceSerial: Long = 0

    private fun speakCurrent(offset: Int = 0) {
        if (chapters.isEmpty()) return
        if (index !in chapters.indices) {
            state = "completed"
            updateSession()
            notifyUpdate()
            return
        }
        if (edgeActive) {
            edgeSpeakCurrent()
            return
        }
        val engine = tts
        if (engine == null || !ready) {
            if (engineFailed) {
                state = "error"
                error = "系统语音引擎不可用"
            } else {
                state = "preparing"
            }
            updateSession()
            notifyUpdate()
            return
        }
        releasePlayer()
        applyEngineOptions()
        engine.setSpeechRate(speed)
        val chunk = chapters[index]
        val startAt = offset.coerceIn(0, chunk.length - 1)
        val spokenText = chunk.substring(startAt)
        spokenBaseOffset = startAt
        // The first range callback may arrive only after a short delay;
        // until then this offset means "resume at the start of this pass".
        lastSpokenStart = startAt
        state = "speaking"
        error = ""
        updateSession()
        val id = "$UTTERANCE${index}_${++utteranceSerial}"
        activeUtterance = id
        val params = Bundle().apply {
            putString(TextToSpeech.Engine.KEY_PARAM_UTTERANCE_ID, id)
        }
        val result = engine.speak(spokenText, TextToSpeech.QUEUE_FLUSH, params, id)
        if (result != TextToSpeech.SUCCESS) {
            state = "error"
            error = "系统语音暂时无法播放"
        }
        notifyUpdate()
    }

    private fun pauseInternal() {
        if (state != "speaking") return
        // 合成中的段落直接取消，恢复时重新合成；已出声的
        // MediaPlayer 真暂停，恢复从原位置继续。
        edgeGen++
        edgeTask?.cancel()
        edgeTask = null
        prefetchTask?.cancel()
        prefetchTask = null
        try {
            if (player?.isPlaying == true) player?.pause()
        } catch (_: Exception) {
        }
        tts?.stop()
        state = "paused"
        updateSession()
        notifyUpdate()
    }

    private fun resumeInternal() {
        if (state == "paused") {
            val mp = player
            if ((edgeActive || fileMode) && mp != null && playerChunkIndex == index) {
                state = "speaking"
                error = ""
                requestFocus()
                try {
                    mp.start()
                } catch (_: Exception) {
                    speakCurrent(0)
                    return
                }
                updateSession()
                notifyUpdate()
                prefetchNext()
            } else {
                speakCurrent(lastSpokenStart)
            }
        } else if (state == "completed" && chapters.isNotEmpty()) {
            index = maxOf(0, chapters.size - 1)
            speakCurrent(0)
        } else if (state == "idle" && chapters.isNotEmpty()) {
            speakCurrent(0)
        }
    }

    private fun jumpTo(target: Int) {
        if (chapters.isEmpty()) return
        index = target.coerceIn(0, chapters.size - 1)
        lastSpokenStart = 0
        cancelEdgeWork(releasePlayer = true)
        if (state == "speaking") {
            tts?.stop()
            state = "speaking"
            speakCurrent(0)
        } else {
            updateSession()
            notifyUpdate()
        }
    }

    private fun stopInternal() {
        tts?.stop()
        cancelEdgeWork(releasePlayer = true)
        audioCache.clear()
        edgeFailed = false
        notice = ""
        state = "idle"
        error = ""
        chapters = emptyList()
        index = 0
        updateSession()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        instance = null
        running = false
        cancelEdgeWork(releasePlayer = true)
        tts?.stop()
        tts?.shutdown()
        tts = null
        ready = false
        session?.isActive = false
        session?.release()
        session = null
        super.onDestroy()
    }


    // ---- 微软 Edge 神经语音播放 ----

    private fun cancelEdgeWork(releasePlayer: Boolean) {
        edgeGen++
        edgeTask?.cancel()
        edgeTask = null
        prefetchTask?.cancel()
        prefetchTask = null
        if (releasePlayer) releasePlayer()
    }

    private fun releasePlayer() {
        try {
            player?.release()
        } catch (_: Exception) {
        }
        player = null
        playerChunkIndex = -1
    }

    private fun applyPlayerSpeed() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        val mp = player ?: return
        try {
            mp.playbackParams = mp.playbackParams.setSpeed(speed)
        } catch (_: Exception) {
        }
    }

    private fun requestFocus() {
        try {
            val am = getSystemService(AUDIO_SERVICE) as? AudioManager ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build()
                    )
                    .setOnAudioFocusChangeListener { change ->
                        if (change == AudioManager.AUDIOFOCUS_LOSS ||
                            change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT
                        ) {
                            mainHandler.post { pauseInternal() }
                        }
                    }
                    .build()
                // 复用同一 request，避免旧监听收到 LOSS 误暂停。
                val reuse = focusRequest ?: req.also { focusRequest = it }
                am.requestAudioFocus(reuse)
            }
        } catch (_: Exception) {
        }
    }

    private fun edgeSpeakCurrent() {
        val gen = ++edgeGen
        activeUtterance = null
        state = "speaking"
        error = ""
        requestFocus()
        updateSession()
        notifyUpdate()
        val cached = audioCache[index]
        if (cached != null) {
            playEdgeBytes(cached, gen)
            return
        }
        val chunkIndex = index
        val voiceName = currentVoice.removePrefix("edge:")
        var settled = false
        edgeTask = EdgeTtsClient.synthesize(
            chapters[index],
            voiceName,
            onSuccess = { bytes ->
                mainHandler.post {
                    if (settled) return@post
                    settled = true
                    if (gen != edgeGen || state != "speaking") return@post
                    audioCache[chunkIndex] = bytes
                    trimAudioCache()
                    playEdgeBytes(bytes, gen)
                }
            },
            onError = { reason ->
                mainHandler.post {
                    if (settled) return@post
                    settled = true
                    if (gen != edgeGen || state != "speaking") return@post
                    edgeFallback(reason)
                }
            },
        )
        // 合成迟迟不回（弱网挂死）也回退，不让朗读无声卡住。
        mainHandler.postDelayed({
            if (!settled && gen == edgeGen && state == "speaking") {
                settled = true
                edgeTask?.cancel()
                edgeTask = null
                edgeFallback("合成超时")
            }
        }, 25_000)
    }

    private fun playEdgeBytes(bytes: ByteArray, gen: Int) {
        releasePlayer()
        val file = File(cacheDir, "edge_tts_current.mp3")
        try {
            file.writeBytes(bytes)
        } catch (e: Exception) {
            edgeFallback("音频缓存写入失败")
            return
        }
        val mp = MediaPlayer()
        player = mp
        playerChunkIndex = index
        try {
            mp.setWakeMode(applicationContext, PowerManager.PARTIAL_WAKE_LOCK)
        } catch (_: Exception) {
        }
        mp.setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
        )
        mp.setOnPreparedListener {
            if (gen != edgeGen || state != "speaking") return@setOnPreparedListener
            applyPlayerSpeed()
            try {
                it.start()
            } catch (_: Exception) {
                edgeFallback("微软语音音频播放失败")
                return@setOnPreparedListener
            }
            prefetchNext()
        }
        mp.setOnCompletionListener {
            if (gen != edgeGen || state != "speaking") return@setOnCompletionListener
            if (index + 1 < chapters.size) {
                index += 1
                lastSpokenStart = 0
                speakCurrent(0)
            } else {
                state = "completed"
                updateSession()
                notifyUpdate()
            }
        }
        mp.setOnErrorListener { _, _, _ ->
            if (gen == edgeGen && state == "speaking") {
                edgeFallback("微软语音音频播放失败")
            }
            true
        }
        try {
            mp.setDataSource(file.absolutePath)
            mp.prepareAsync()
        } catch (_: Exception) {
            edgeFallback("微软语音音频播放失败")
        }
    }

    /** 在线 TTS 规则合成文件播放（batch293）：播完置 completed，
     * Dart 控制器推进下一句并预取。 */
    private fun playAudioFile(path: String) {
        val gen = ++edgeGen
        releasePlayer()
        val mp = MediaPlayer()
        player = mp
        playerChunkIndex = index
        try { mp.setWakeMode(applicationContext, PowerManager.PARTIAL_WAKE_LOCK) } catch (_: Exception) {}
        mp.setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
        )
        mp.setOnPreparedListener {
            if (gen != edgeGen || state != "speaking") return@setOnPreparedListener
            applyPlayerSpeed()
            try { it.start() } catch (_: Exception) {
                state = "error"; error = "合成音频播放失败"; updateSession(); notifyUpdate()
            }
        }
        mp.setOnCompletionListener {
            if (gen != edgeGen || state != "speaking") return@setOnCompletionListener
            state = "completed"; updateSession(); notifyUpdate()
        }
        mp.setOnErrorListener { _, _, _ ->
            if (gen == edgeGen && state == "speaking") {
                state = "error"; error = "合成音频播放失败"; updateSession(); notifyUpdate()
            }
            true
        }
        try {
            mp.setDataSource(path)
            mp.prepareAsync()
        } catch (_: Exception) {
            state = "error"; error = "合成音频播放失败"; updateSession(); notifyUpdate()
        }
    }

    /** 当前段出声后预取下一段，段间不等待合成。 */
    private fun prefetchNext() {
        if (!edgeActive || prefetchTask != null) return
        val next = index + 1
        if (next !in chapters.indices || audioCache.containsKey(next)) return
        val nextVoice = chunkVoices.getOrNull(next) ?: voice
        if (!nextVoice.startsWith("edge:")) return
        val voiceName = nextVoice.removePrefix("edge:")
        prefetchTask = EdgeTtsClient.synthesize(
            chapters[next],
            voiceName,
            onSuccess = { bytes ->
                mainHandler.post {
                    prefetchTask = null
                    if (edgeActive && (chunkVoices.getOrNull(next) ?: voice).removePrefix("edge:") == voiceName) {
                        audioCache[next] = bytes
                        trimAudioCache()
                    }
                }
            },
            onError = {
                // 预取失败不打扰当前播放；读到该段时再合成并回退。
                mainHandler.post { prefetchTask = null }
            },
        )
    }

    private fun trimAudioCache() {
        val keep = setOf(index - 1, index, index + 1)
        audioCache.keys.retainAll(keep)
    }

    /** 微软语音失败：明确提示并回退系统默认声音继续朗读。 */
    private fun edgeFallback(reason: String) {
        edgeFailed = true
        notice = "微软语音不可用，已切换系统默认声音（$reason）"
        cancelEdgeWork(releasePlayer = true)
        if (ready) applyEngineOptions()
        speakCurrent(0)
        notifyUpdate()
    }

    private fun snapshotInternal(): Map<String, Any?> {
        val engineVoices = if (ready) {
            tts?.voices.orEmpty()
                .sortedWith(compareBy<android.speech.tts.Voice> { it.locale.language != "zh" }
                    .thenBy { it.locale.toLanguageTag() }
                    .thenBy { it.name })
                .map {
                    hashMapOf<String, Any?>(
                        "name" to it.name,
                        "locale" to it.locale.toLanguageTag(),
                        "online" to it.isNetworkConnectionRequired,
                        "installed" to !it.features.contains("notInstalled"),
                        "local" to it.locale.toLanguageTag(),
                    )
                }
        } else {
            emptyList()
        }
        return hashMapOf(
            "state" to state,
            "chunkIndex" to index,
            "chunkCount" to chapters.size,
            "speed" to speed.toDouble(),
            "title" to title,
            "bookTitle" to bookTitle,
            "voiceName" to voice,
            "voice" to voice,
            "error" to error,
            "notice" to notice,
            "voices" to engineVoices,
        )
    }

    private fun updateSession() {
        val mediaSession = session ?: return
        val playbackState = when (state) {
            "speaking" -> PlaybackState.STATE_PLAYING
            "paused" -> PlaybackState.STATE_PAUSED
            "preparing", "loading" -> PlaybackState.STATE_BUFFERING
            "error" -> PlaybackState.STATE_ERROR
            "completed" -> PlaybackState.STATE_STOPPED
            else -> PlaybackState.STATE_NONE
        }
        val actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_STOP or
            PlaybackState.ACTION_SKIP_TO_NEXT or PlaybackState.ACTION_SKIP_TO_PREVIOUS
        mediaSession.setPlaybackState(
            PlaybackState.Builder()
                .setActions(actions)
                .setState(playbackState, index.toLong(), if (state == "speaking") 1.0f else 0.0f)
                .build()
        )
        mediaSession.setMetadata(
            MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, title.ifBlank { bookTitle.ifBlank { "朗读" } })
                .putString(MediaMetadata.METADATA_KEY_ARTIST, bookTitle.ifBlank { "茉莉" })
                .putLong(MediaMetadata.METADATA_KEY_TRACK_NUMBER, (index + 1).toLong())
                .apply {
                    artwork?.let {
                        putBitmap(MediaMetadata.METADATA_KEY_ART, it)
                        putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, it)
                        putBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON, it)
                    }
                }
                .build()
        )
    }

    private fun notifyUpdate() {
        updateSession()
        val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(NOTIFICATION_ID, buildNotification())
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "朗读播放",
            NotificationManager.IMPORTANCE_LOW,
        )
        channel.description = "后台朗读播放控制"
        (getSystemService(NOTIFICATION_SERVICE) as NotificationManager).createNotificationChannel(channel)
    }

    private fun servicePending(action: String, requestCode: Int): PendingIntent {
        val intent = Intent(this, TtsPlaybackService::class.java).setAction(action)
        return PendingIntent.getService(
            this,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun buildNotification(): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentIntent = PendingIntent.getActivity(
            this,
            0,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        artwork?.let { builder.setLargeIcon(it) }
        builder
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle("茉莉 · 朗读")
            .setContentText(
                when (state) {
                    "paused" -> "已暂停 · ${title.ifBlank { bookTitle }}"
                    "preparing" -> "正在准备朗读"
                    "completed" -> "本章读完 · ${title}"
                    "error" -> error.ifBlank { "朗读暂时不可用" }
                    else -> title.ifBlank { bookTitle }.ifBlank { "朗读" }
                }
            )
            .setContentIntent(contentIntent)
            .setOnlyAlertOnce(true)
            .setOngoing(state == "speaking" || state == "preparing")
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setCategory(Notification.CATEGORY_TRANSPORT)
        val playAction = if (state == "speaking" || state == "preparing") {
            Notification.Action.Builder(android.R.drawable.ic_media_pause, "暂停", servicePending(ACTION_PAUSE, 1)).build()
        } else {
            Notification.Action.Builder(android.R.drawable.ic_media_play, "继续", servicePending(ACTION_RESUME, 2)).build()
        }
        val previousAction = Notification.Action.Builder(
            android.R.drawable.ic_media_previous,
            "上一段",
            PendingIntent.getService(
                this,
                3,
                Intent(this, TtsPlaybackService::class.java).setAction(ACTION_JUMP).putExtra(EXTRA_INDEX, (index - 1).coerceAtLeast(0)),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        ).build()
        val nextAction = Notification.Action.Builder(
            android.R.drawable.ic_media_next,
            "下一段",
            PendingIntent.getService(
                this,
                4,
                Intent(this, TtsPlaybackService::class.java).setAction(ACTION_JUMP).putExtra(EXTRA_INDEX, (index + 1).coerceAtMost(maxOf(0, chapters.size - 1))),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        ).build()
        builder.addAction(previousAction).addAction(playAction).addAction(nextAction)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP && session != null) {
            builder.setStyle(
                Notification.MediaStyle()
                    .setMediaSession(session?.sessionToken)
                    .setShowActionsInCompactView(0, 1, 2)
            )
        }
        return builder.build()
    }
}
