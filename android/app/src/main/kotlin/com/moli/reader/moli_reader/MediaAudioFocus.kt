package com.moli.reader.moli_reader

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build

/// 共享音频焦点（batch241 音视频互斥）：音频服务与视频
/// 播放器共用同一个 AudioFocusRequest 与单一 owner。
/// 新 owner 开播先回调旧 owner 暂停，再向系统请求焦点；
/// 视频后台挂岛 owner 仍是 video，不会把自己误杀。
/// 系统焦点丢失（来电/其它 App）回调当前 owner 暂停。
object MediaAudioFocus {
    private var request: AudioFocusRequest? = null
    private var owner: String? = null
    private var onLoss: (() -> Unit)? = null

    @Synchronized
    fun request(context: Context, newOwner: String, loss: () -> Unit): Boolean {
        val previousOwner = owner
        val previousLoss = onLoss
        owner = newOwner
        onLoss = loss
        if (previousOwner != null && previousOwner != newOwner) {
            try { previousLoss?.invoke() } catch (_: Exception) {}
        }
        return try {
            val am = context.getSystemService(Context.AUDIO_SERVICE)
                as? AudioManager ?: return false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val req = request ?: AudioFocusRequest.Builder(
                    AudioManager.AUDIOFOCUS_GAIN
                )
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                            .build()
                    )
                    .setOnAudioFocusChangeListener { change ->
                        if (change == AudioManager.AUDIOFOCUS_LOSS ||
                            change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT
                        ) {
                            val cb = synchronized(this) { onLoss }
                            try { cb?.invoke() } catch (_: Exception) {}
                        }
                    }
                    .build()
                    .also { request = it }
                am.requestAudioFocus(req) ==
                    AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            } else {
                @Suppress("DEPRECATION")
                am.requestAudioFocus(
                    null, AudioManager.STREAM_MUSIC,
                    AudioManager.AUDIOFOCUS_GAIN
                ) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            }
        } catch (_: Exception) {
            false
        }
    }
}
