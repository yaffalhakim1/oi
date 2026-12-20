package dev.oi.android.ui.files

import dev.oi.android.data.files.FileKind
import org.junit.Assert.assertEquals
import org.junit.Test

/** Which preview a downloaded file earns. */
class FilePreviewRulesTest {

    @Test
    fun `a small markdown file gets the markdown preview`() {
        assertEquals(
            FilePreviewMode.Markdown,
            FilePreviewRules.previewFor(FileKind.Text, 1024, "text/markdown"),
        )
    }

    @Test
    fun `a large markdown file falls back to plain text`() {
        assertEquals(
            FilePreviewMode.Text,
            FilePreviewRules.previewFor(FileKind.Text, FilePreviewRules.MARKDOWN_LIMIT + 1, "text/markdown"),
        )
    }

    @Test
    fun `a huge text file opens as a summary only`() {
        assertEquals(
            FilePreviewMode.SummaryOnly,
            FilePreviewRules.previewFor(FileKind.Text, FilePreviewRules.TEXT_LIMIT + 1, "text/plain"),
        )
    }

    @Test
    fun `an image and a pdf get their own previews`() {
        assertEquals(FilePreviewMode.Image, FilePreviewRules.previewFor(FileKind.Image, 5000, "image/png"))
        assertEquals(FilePreviewMode.Pdf, FilePreviewRules.previewFor(FileKind.Pdf, 5000, "application/pdf"))
    }

    @Test
    fun `video and audio never get an in-app preview`() {
        assertEquals(FilePreviewMode.SummaryOnly, FilePreviewRules.previewFor(FileKind.Video, 10, "video/mp4"))
        assertEquals(FilePreviewMode.SummaryOnly, FilePreviewRules.previewFor(FileKind.Audio, 10, "audio/mpeg"))
        assertEquals(FilePreviewMode.SummaryOnly, FilePreviewRules.previewFor(FileKind.Document, 10, "application/zip"))
    }
}
