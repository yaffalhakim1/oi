package dev.oi.android.ui.markdown

import dev.oi.android.data.files.FileKind
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * File paths in a rendered reply.
 *
 * Inline code that names a file becomes a tappable span, and non-text files
 * earn a card under their paragraph. A fence is code, not a file card.
 */
class MarkdownFileReferenceTest {

    private fun parse(src: String) = MarkdownParserAdapter.parse(src)

    @Test
    fun `inline code naming a source file becomes a tappable span`() {
        val inline = (parse("Edit `src/Main.kt` now").single() as MdBlock.Paragraph).inline
        val span = inline.spans.single { it.file != null }

        assertEquals("src/Main.kt", inline.text.substring(span.start, span.end))
        assertEquals("src/Main.kt", span.file?.path)
        assertNull(span.url)
        assertTrue(MdSpanStyle.Link in span.styles)
        assertTrue(MdSpanStyle.Code in span.styles)
    }

    @Test
    fun `a tap on the file span finds the file`() {
        val inline = (parse("Edit `src/Main.kt` now").single() as MdBlock.Paragraph).inline

        val file = inline.fileAt(6)

        assertNotNull(file)
        assertEquals("src/Main.kt", file!!.path)
    }

    @Test
    fun `a tap on plain text finds no file`() {
        val inline = (parse("Edit `src/Main.kt` now").single() as MdBlock.Paragraph).inline

        assertNull(inline.fileAt(0))
    }

    @Test
    fun `inline code that is not a path stays plain code`() {
        val inline = (parse("Call `/v1/fs/read` or `--port`").single() as MdBlock.Paragraph).inline

        assertTrue(inline.spans.all { it.file == null })
        assertNull(inline.fileAt(6))
    }

    @Test
    fun `a local markdown link becomes a file span not a web url`() {
        val inline = parse("See [the report](reports/report.pdf)")
            .filterIsInstance<MdBlock.Paragraph>()
            .single()
            .inline
        val span = inline.spans.single { it.file != null }

        assertEquals("reports/report.pdf", span.file?.path)
        assertNull(span.url)
        assertEquals("the report", inline.text.substring(span.start, span.end))
        // A PDF is a card file, so the paragraph is followed by a card block.
        assertTrue(parse("See [the report](reports/report.pdf)").any { it is MdBlock.Files })
    }

    @Test
    fun `a paragraph naming a video also gets a card block`() {
        val blocks = parse("Open `demo.mp4` to see it.")

        val paragraph = blocks.filterIsInstance<MdBlock.Paragraph>().single()
        val files = blocks.filterIsInstance<MdBlock.Files>().single()
        assertEquals(FileKind.Video, files.files.single().kind)
        assertEquals(paragraph, blocks.first())
    }

    @Test
    fun `a paragraph naming only text files has no card block`() {
        val blocks = parse("Edit `src/Main.kt` and `README.md`.")

        assertTrue(blocks.none { it is MdBlock.Files })
    }

    @Test
    fun `the same video named twice gives one card`() {
        val blocks = parse("`demo.mp4` and again `demo.mp4`")

        assertEquals(1, blocks.filterIsInstance<MdBlock.Files>().single().files.size)
    }

    @Test
    fun `an image syntax pointing at a video becomes a file card`() {
        val block = parse("![demo](demo.mp4)").single()

        assertTrue(block is MdBlock.Files)
        assertEquals("demo.mp4", (block as MdBlock.Files).files.single().path)
    }

    @Test
    fun `an image syntax pointing at an image stays an image block`() {
        val block = parse("![shot](shot.png)").single()

        assertTrue(block is MdBlock.Image)
    }

    @Test
    fun `a file path inside a code fence is not a card`() {
        val blocks = parse("```\nsrc/Main.kt\n```")

        assertTrue(blocks.single() is MdBlock.Code)
        assertTrue(blocks.none { it is MdBlock.Files })
    }

    @Test
    fun `a link with a relative web path is not guessed into https`() {
        val inline = (parse("See [docs](docs/guide)").single() as MdBlock.Paragraph).inline

        assertTrue(inline.spans.all { it.url == null })
        assertTrue(inline.spans.all { it.file == null })
    }
}
