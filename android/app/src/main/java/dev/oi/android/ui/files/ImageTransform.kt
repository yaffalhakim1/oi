package dev.oi.android.ui.files

import androidx.compose.ui.geometry.Offset

/**
 * Zoom and pan state for the image preview.
 *
 * Kept apart from the composable so the limits can be tested without a device.
 */
data class ImageTransform(
    val scale: Float = 1f,
    val offset: Offset = Offset.Zero,
) {
    /** Applies one pinch or drag step, clamped to the zoom range. */
    fun transformedBy(zoom: Float, pan: Offset): ImageTransform {
        val next = (scale * zoom).coerceIn(MIN_SCALE, MAX_SCALE)
        if (next <= MIN_SCALE) return ImageTransform()
        return ImageTransform(next, offset + pan)
    }

    companion object {
        const val MIN_SCALE = 1f
        const val MAX_SCALE = 6f
    }
}
