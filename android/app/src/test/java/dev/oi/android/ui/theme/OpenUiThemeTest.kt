package dev.oi.android.ui.theme

import androidx.compose.ui.graphics.Color
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Ties the OpenUI palette to the tokens of the web client.
 *
 * The full contrast and role checks for every palette live in
 * [ThemeFamilyTest]. This test pins the anchor values that make the palette
 * the OpenUI one, and that new installs default to it.
 */
class OpenUiThemeTest {

    private val light = ThemeFamily.OpenUI.scheme(dark = false)
    private val dark = ThemeFamily.OpenUI.scheme(dark = true)

    @Test
    fun `openui is the default palette`() {
        assertEquals(ThemeFamily.OpenUI, ThemeFamily.Default)
        assertEquals(ThemeFamily.OpenUI, ThemeFamily.fromStored(null))
        assertEquals(ThemeFamily.OpenUI, ThemeFamily.fromStored("NoSuchTheme"))
    }

    @Test
    fun `a saved OpenCode choice keeps its own palette`() {
        assertEquals(ThemeFamily.OpenCode, ThemeFamily.fromStored("OpenCode"))
    }

    @Test
    fun `the light scheme uses the openui surfaces and accent`() {
        assertEquals(Color(0xFFF5F5F5), light.background)
        assertEquals(Color(0xFFFDFDFD), light.surface)
        assertEquals(Color(0xFF0A0A0A), light.onSurface)
        assertEquals(Color(0xFF2563EB), light.primary)
        assertEquals(Color(0xFF525252), light.onSurfaceVariant)
    }

    @Test
    fun `the dark scheme uses the openui surfaces and accent`() {
        assertEquals(Color(0xFF0A0A0A), dark.background)
        assertEquals(Color(0xFF171717), dark.surface)
        assertEquals(Color(0xFFFAFAFA), dark.onSurface)
        assertEquals(Color(0xFF60A5FA), dark.primary)
        assertEquals(Color(0xFFA3A3A3), dark.onSurfaceVariant)
    }

    @Test
    fun `the brand and success colours are the openui ones`() {
        assertEquals(Color(0xFF2563EB), ThemeFamily.OpenUI.brand(dark = false))
        assertEquals(Color(0xFF60A5FA), ThemeFamily.OpenUI.brand(dark = true))
        assertEquals(Color(0xFF15803D), ThemeFamily.OpenUI.success(dark = false))
        assertEquals(Color(0xFF4ADE80), ThemeFamily.OpenUI.success(dark = true))
    }

    @Test
    fun `openui sits before opencode in the picker`() {
        val names = ThemeFamily.entries.map { it.name }
        assertTrue(names.indexOf("OpenUI") < names.indexOf("OpenCode"))
        assertEquals(8, ThemeFamily.entries.size)
    }
}
