package dev.oi.android.data.files

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Recognizing file paths the agent wrote.
 *
 * Inline code is strict: API routes, flags and identifiers are not files, so
 * they must stay plain code instead of turning into a broken tappable chip.
 */
class FileReferenceParserTest {

    // ---- inline code --------------------------------------------------------

    @Test
    fun `a source path in inline code is a file`() {
        val ref = FileReferenceParser.fromInlineCode("src/main.kt")

        assertNotNull(ref)
        assertEquals("src/main.kt", ref!!.path)
        assertEquals("main.kt", ref.name)
        assertEquals(FileKind.Text, ref.kind)
    }

    @Test
    fun `a video path is a card file`() {
        val ref = FileReferenceParser.fromInlineCode("demo.mp4")!!

        assertEquals(FileKind.Video, ref.kind)
        assertTrue(ref.showsCard)
    }

    @Test
    fun `a trailing line number is split off`() {
        val ref = FileReferenceParser.fromInlineCode("app/Main.kt:42")!!

        assertEquals("app/Main.kt", ref.path)
        assertEquals(42, ref.line)
    }

    @Test
    fun `an api route is not a file`() {
        assertNull(FileReferenceParser.fromInlineCode("/v1/fs/read"))
    }

    @Test
    fun `a command flag is not a file`() {
        assertNull(FileReferenceParser.fromInlineCode("--port"))
    }

    @Test
    fun `a call with arguments is not a file`() {
        assertNull(FileReferenceParser.fromInlineCode("Files.read(path)"))
    }

    @Test
    fun `an identifier is not a file`() {
        assertNull(FileReferenceParser.fromInlineCode("sessionDirectory"))
    }

    @Test
    fun `a web url in inline code is not a file`() {
        assertNull(FileReferenceParser.fromInlineCode("https://example.com/a.md"))
    }

    @Test
    fun `a bare word with an unknown extension is not a file`() {
        assertNull(FileReferenceParser.fromInlineCode("v1.2"))
    }

    // ---- markdown links -----------------------------------------------------

    @Test
    fun `a relative link destination is a file`() {
        val ref = FileReferenceParser.fromLink("reports/summary.pdf")!!

        assertEquals("reports/summary.pdf", ref.path)
        assertEquals(FileKind.Pdf, ref.kind)
    }

    @Test
    fun `a web link is not a file`() {
        assertNull(FileReferenceParser.fromLink("https://example.com/a.pdf"))
    }

    @Test
    fun `a fragment anchor is not a file`() {
        assertNull(FileReferenceParser.fromLink("#section"))
    }

    @Test
    fun `a link with a query is stripped to the file`() {
        val ref = FileReferenceParser.fromLink("notes.md?raw=1")!!

        assertEquals("notes.md", ref.path)
    }

    @Test
    fun `a hash line anchor becomes the line`() {
        val ref = FileReferenceParser.fromLink("src/main.kt#L42")!!

        assertEquals("src/main.kt", ref.path)
        assertEquals(42, ref.line)
    }

    @Test
    fun `a file url with windows drive drops the leading slash`() {
        val ref = FileReferenceParser.fromLink("file:///C:/Users/kit/report.pdf")!!

        assertEquals("C:/Users/kit/report.pdf", ref.path)
    }

    @Test
    fun `a percent encoded name is decoded`() {
        val ref = FileReferenceParser.fromLink("my%20notes.md")!!

        assertEquals("my notes.md", ref.path)
    }

    @Test
    fun `a home path keeps its tilde`() {
        val ref = FileReferenceParser.fromLink("~/notes.md")!!

        assertEquals("~/notes.md", ref.path)
    }

    // ---- mentions -----------------------------------------------------------

    @Test
    fun `at paths in prompt text become references`() {
        val refs = FileReferenceParser.mentions("look at @src/a.kt and @docs/b.md")

        assertEquals(listOf("src/a.kt", "docs/b.md"), refs.map { it.path })
    }

    @Test
    fun `an email address is not a mention`() {
        assertTrue(FileReferenceParser.mentions("write to someone@example.com").isEmpty())
    }

    @Test
    fun `a duplicate mention appears once`() {
        val refs = FileReferenceParser.mentions("@src/a.kt and again @src/a.kt")

        assertEquals(1, refs.size)
    }
}

/**
 * Turning a written path into one `/v1/fs/read` request.
 *
 * The server never reads outside the folder it is given, so an outside path is
 * split into its own parent folder and leaf.
 */
class FilePathsTargetTest {
    private val project = "/home/me/project"

    @Test
    fun `a relative path inside the session folder uses the session folder`() {
        val target = FileReference(path = "src/main.kt").target(project)!!

        assertEquals(project, target.location)
        assertEquals("src/main.kt", target.relativePath)
        assertEquals("main.kt", target.name)
    }

    @Test
    fun `an absolute path inside the session folder is shortened`() {
        val target = FileReference(path = "/home/me/project/src/main.kt").target(project)!!

        assertEquals(project, target.location)
        assertEquals("src/main.kt", target.relativePath)
    }

    @Test
    fun `an absolute path outside the session folder uses its parent folder`() {
        val target = FileReference(path = "/tmp/shot.png").target(project)!!

        assertEquals("/tmp", target.location)
        assertEquals("shot.png", target.relativePath)
    }

    @Test
    fun `a dot-dot path is normalized before the split`() {
        val target = FileReference(path = "src/../docs/a.md").target(project)!!

        assertEquals(project, target.location)
        assertEquals("docs/a.md", target.relativePath)
    }

    @Test
    fun `a home path guesses the home folder from the session folder`() {
        val target = FileReference(path = "~/notes.md").target(project)!!

        assertEquals("/home/me", target.location)
        assertEquals("notes.md", target.relativePath)
    }

    @Test
    fun `a home path with no home folder fails cleanly`() {
        assertNull(FileReference(path = "~/notes.md").target(null))
    }

    @Test
    fun `a relative path with no session folder fails cleanly`() {
        assertNull(FileReference(path = "src/main.kt").target(null))
    }

    @Test
    fun `a windows path inside a windows session stays relative`() {
        val target = FileReference(path = "C:\\project\\src\\main.kt").target("C:/project")!!

        assertEquals("C:/project", target.location)
        assertEquals("src/main.kt", target.relativePath)
    }

    @Test
    fun `a windows path outside the session uses its parent folder`() {
        val target = FileReference(path = "D:\\work\\a.pdf").target("C:/project")!!

        assertEquals("D:/work", target.location)
        assertEquals("a.pdf", target.relativePath)
    }

    @Test
    fun `a server path builds a reference with the server mime`() {
        val ref = FileReference.fromServerPath("/home/me/project/clip.mov", name = "clip.mov", mime = "video/mp4")!!

        assertEquals("clip.mov", ref.name)
        assertEquals(FileKind.Video, ref.kind)
        assertEquals("video/mp4", ref.mime)
    }

    @Test
    fun `a bare slash is not a readable target`() {
        assertNull(FileReference(path = "/").target(project))
    }

    @Test
    fun `an extension picks the chip label`() {
        assertEquals("PDF", FileReference(path = "a.pdf").typeLabel)
        assertEquals("Video · MP4", FileReference(path = "a.mp4").typeLabel)
        assertFalse(FileReference(path = "a.kt").showsCard)
    }

    @Test
    fun `a picker attachment name gets a type label without a reference`() {
        assertEquals("PDF", fileTypeLabel("report.pdf", "application/pdf"))
        assertEquals("PNG image", fileTypeLabel("shot.png", null))
    }
}
