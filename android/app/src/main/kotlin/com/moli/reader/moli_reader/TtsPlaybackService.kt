package com.moli.reader.moli_reader

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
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
        const val EXTRA_TITLE = "title"
        const val EXTRA_BOOK = "book"
        const val EXTRA_CHUNKS = "chunks"
        const val EXTRA_SPEED = "speed"
        const val EXTRA_VOICE = "voice"
        const val EXTRA_INDEX = "index"
        const val EXTRA_COVER = "coverBytes"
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
    private var error = ""
    private var session: MediaSession? = null
    private var artwork: Bitmap? = null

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
            state = "error"
            error = "系统语音引擎不可用"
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
        if (chapters.isNotEmpty()) speakCurrent()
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
                error = ""
                if (chapters.isEmpty()) {
                    state = "error"
                    error = "当前章节没有可朗读的文字"
                    updateSession()
                    notifyUpdate()
                } else if (ready) {
                    applyEngineOptions()
                    speakCurrent(0)
                } else {
                    state = "preparing"
                    updateSession()
                    notifyUpdate()
                }
            }
            ACTION_PAUSE -> pauseInternal()
            ACTION_RESUME -> resumeInternal()
            ACTION_STOP -> stopInternal()
            ACTION_SPEED -> {
                speed = intent.getDoubleExtra(EXTRA_SPEED, speed.toDouble()).toFloat().coerceIn(0.5f, 2.5f)
                tts?.setSpeechRate(speed)
                notifyUpdate()
                if (state == "speaking") speakCurrent(lastSpokenStart)
            }
            ACTION_VOICE -> {
                voice = intent.getStringExtra(EXTRA_VOICE).orEmpty()
                applyEngineOptions()
                notifyUpdate()
                if (state == "speaking" || state == "paused") {
                    if (state == "speaking") speakCurrent(lastSpokenStart)
                }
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
        if (voice.isEmpty()) {
            if (engine.setLanguage(Locale.SIMPLIFIED_CHINESE) < TextToSpeech.LANG_AVAILABLE) {
                engine.setLanguage(Locale.getDefault())
            }
        } else {
            val selected = engine.voices?.firstOrNull { it.name == voice }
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
        val engine = tts ?: return
        if (!ready || chapters.isEmpty()) return
        if (index !in chapters.indices) {
            state = "completed"
            updateSession()
            notifyUpdate()
            return
        }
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
        tts?.stop()
        state = "paused"
        updateSession()
        notifyUpdate()
    }

    private fun resumeInternal() {
        if (state == "paused") {
            speakCurrent(lastSpokenStart)
        } else if (state == "completed" && chapters.isNotEmpty()) {
            index = maxOf(0, chapters.size - 1)
            speakCurrent(0)
        } else if (state == "idle" && chapters.isNotEmpty() && ready) {
            speakCurrent(0)
        }
    }

    private fun jumpTo(target: Int) {
        if (chapters.isEmpty()) return
        index = target.coerceIn(0, chapters.size - 1)
        lastSpokenStart = 0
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
        tts?.stop()
        tts?.shutdown()
        tts = null
        ready = false
        session?.isActive = false
        session?.release()
        session = null
        super.onDestroy()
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
