package com.moli.reader.moli_reader

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import kotlin.math.min

/**
 * 岛/锁屏/通知封面：Dart 传书籍封面字节，解码后居中裁方、
 * 缩到 512，供 MediaSession metadata artwork 与通知大图共用。
 * 解码失败返回 null（系统默认图），不阻断播放。
 */
object CoverArtwork {
    fun decode(bytes: ByteArray?): Bitmap? {
        if (bytes == null || bytes.isEmpty()) return null
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            var sample = 1
            while (min(bounds.outWidth, bounds.outHeight) / (sample * 2) >= 512) {
                sample *= 2
            }
            val options = BitmapFactory.Options().apply { inSampleSize = sample }
            val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
                ?: return null
            val side = min(decoded.width, decoded.height)
            val cropped = Bitmap.createBitmap(
                decoded,
                (decoded.width - side) / 2,
                (decoded.height - side) / 2,
                side,
                side,
            )
            if (cropped !== decoded) decoded.recycle()
            if (side > 512) {
                val scaled = Bitmap.createScaledBitmap(cropped, 512, 512, true)
                if (scaled !== cropped) cropped.recycle()
                scaled
            } else {
                cropped
            }
        } catch (_: Exception) {
            null
        }
    }
}
