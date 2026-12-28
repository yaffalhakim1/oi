package dev.oi.android.ui.files

import androidx.compose.ui.geometry.Offset
import org.junit.Assert.assertEquals
import org.junit.Test

class ImageTransformTest {

    @Test
    fun `zoom stays inside the allowed range`() {
        val zoomed = ImageTransform().transformedBy(zoom = 10f, pan = Offset.Zero)
        assertEquals(ImageTransform.MAX_SCALE, zoomed.scale, 0.001f)
        val pinched = zoomed.transformedBy(zoom = 0.1f, pan = Offset.Zero)
        assertEquals(ImageTransform.MIN_SCALE, pinched.scale, 0.001f)
    }

    @Test
    fun `pan moves a zoomed image and resets at the minimum scale`() {
        val moved = ImageTransform(scale = 2f).transformedBy(zoom = 1f, pan = Offset(30f, -10f))
        assertEquals(Offset(30f, -10f), moved.offset)
        val reset = moved.transformedBy(zoom = 0.25f, pan = Offset(5f, 5f))
        assertEquals(ImageTransform(), reset)
    }
}
