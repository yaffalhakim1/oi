package dev.oi.android.ui.files

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.Closeable
import java.io.File

/**
 * One PDF file's native renderer.
 *
 * `PdfRenderer` allows one open page at a time, so renders are serialized with
 * a mutex. Pages are rendered on demand: a long PDF does not hold every page
 * bitmap in memory at once.
 */
class PdfPages private constructor(
    private val descriptor: ParcelFileDescriptor,
    private val renderer: PdfRenderer,
) : Closeable {

    private val mutex = Mutex()

    val pageCount: Int get() = renderer.pageCount

    suspend fun render(index: Int, widthPx: Int): Bitmap? = mutex.withLock {
        withContext(Dispatchers.IO) {
            runCatching {
                renderer.openPage(index).use { page ->
                    val width = widthPx.coerceIn(1, MAX_PAGE_WIDTH_PX)
                    val scale = width.toFloat() / page.width.coerceAtLeast(1)
                    val height = (page.height * scale).toInt().coerceIn(1, MAX_PAGE_HEIGHT_PX)
                    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                    bitmap.eraseColor(Color.WHITE)
                    page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    bitmap
                }
            }.getOrNull()
        }
    }

    override fun close() {
        runCatching { renderer.close() }
        runCatching { descriptor.close() }
    }

    companion object {
        private const val MAX_PAGE_WIDTH_PX = 2048
        private const val MAX_PAGE_HEIGHT_PX = 4096

        fun open(file: File): PdfPages? {
            val descriptor = runCatching {
                ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
            }.getOrNull() ?: return null
            val renderer = runCatching { PdfRenderer(descriptor) }.getOrNull()
            if (renderer == null) {
                runCatching { descriptor.close() }
                return null
            }
            return PdfPages(descriptor, renderer)
        }
    }
}
