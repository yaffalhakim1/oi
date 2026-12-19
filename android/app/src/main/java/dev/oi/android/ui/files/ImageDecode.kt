package dev.oi.android.ui.files

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.io.File

/** Decodes one image file for the viewer, sampled down so a huge photo fits in memory. */
internal object ImageDecode {
    private const val MAX_SIDE = 4096

    fun decode(file: File): Bitmap? = runCatching {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        val width = bounds.outWidth
        val height = bounds.outHeight
        if (width <= 0 || height <= 0) return null
        var sample = 1
        while (width / sample > MAX_SIDE || height / sample > MAX_SIDE) sample *= 2
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        BitmapFactory.decodeFile(file.path, options)
    }.getOrNull()
}
