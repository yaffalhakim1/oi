package dev.oi.android.data.chat

import dev.oi.android.data.files.FileKind
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Files attached to a user message.
 *
 * Newer servers send named `file` and `image` parts; older transcripts carry
 * only the text, so `@path` mentions stand in for the chips.
 */
class MessageMapperFileTest {

    private fun user(parts: String): ChatEntry.User {
        val message = Json.parseToJsonElement(
            """{"id":"msg_1","role":"user","created_ns":1000000,"parts":$parts}"""
        ).jsonObject
        return MessageMapper.toEntry(message) as ChatEntry.User
    }

    @Test
    fun `a named file part becomes a chip with a viewer reference`() {
        val entry = user(
            """[
              {"id":"p1","type":"text","text":"look at this"},
              {"id":"p2","type":"file","name":"report.pdf","path":"reports/report.pdf","media_type":"application/pdf","bytes":2048}
            ]"""
        )

        val file = entry.files.single()
        assertEquals("report.pdf", file.name)
        assertEquals("reports/report.pdf", file.path)
        assertEquals("application/pdf", file.mime)
        assertEquals(2048L, file.bytes)
        assertEquals("PDF", file.typeLabel)
        assertNotNull(file.reference)
        assertEquals("reports/report.pdf", file.reference?.path)
    }

    @Test
    fun `an image part is a chip too`() {
        val entry = user(
            """[{"id":"p1","type":"image","name":"shot.png","path":"screens/shot.png","media_type":"image/png","bytes":99}]"""
        )

        val file = entry.files.single()
        assertEquals("shot.png", file.name)
        assertEquals("PNG image", file.typeLabel)
        assertEquals(FileKind.Image, file.reference?.kind)
        assertEquals("shot.png", file.reference?.name)
    }

    @Test
    fun `a file part without a name is ignored`() {
        val entry = user("""[{"id":"p1","type":"file","path":"a/b.pdf"}]""")

        assertTrue(entry.files.isEmpty())
    }

    @Test
    fun `a file part with no path is still a chip but has no reference`() {
        val entry = user("""[{"id":"p1","type":"file","name":"notes.txt","media_type":"text/plain"}]""")

        val file = entry.files.single()
        assertEquals("notes.txt", file.name)
        assertNull(file.reference)
        assertNull(file.path)
    }

    @Test
    fun `legacy text with at mentions becomes chips`() {
        val entry = user("""[{"id":"p1","type":"text","text":"please check @src/Main.kt and @docs/plan.md"}]""")

        assertEquals(listOf("src/Main.kt", "docs/plan.md"), entry.files.map { it.path })
        assertNotNull(entry.files.first().reference)
    }

    @Test
    fun `named parts win over the text mentions`() {
        val entry = user(
            """[
              {"id":"p1","type":"text","text":"check @src/Main.kt"},
              {"id":"p2","type":"file","name":"shot.png","path":"shot.png","media_type":"image/png"}
            ]"""
        )

        assertEquals(1, entry.files.size)
        assertEquals("shot.png", entry.files.single().name)
    }

    @Test
    fun `a text-only message with no mention has no chips`() {
        val entry = user("""[{"id":"p1","type":"text","text":"hello there"}]""")

        assertTrue(entry.files.isEmpty())
    }
}
