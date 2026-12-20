package dev.oi.android.ui.chat

import dev.oi.android.data.chat.AttachedFile
import dev.oi.android.data.chat.ChatEntry
import dev.oi.android.data.chat.MentionSpan
import dev.oi.android.data.chat.MentionedFile
import dev.oi.android.data.files.FileReference
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Mention chips in the composer, removing a mention, and the optimistic row.
 *
 * The server matches a mention by its character span in the prompt text, so
 * removing one has to move the spans that come after it.
 */
class MentionChipTest {

    private fun mentioned(path: String, span: MentionSpan) = MentionedFile(
        path = "/home/me/project/$path",
        relativePath = path,
        span = span,
    )

    @Test
    fun `removing a mention takes its text out of the draft`() {
        val file = mentioned("src/a.kt", MentionSpan(8, 17, "@src/a.kt"))
        val state = ChatUiState(
            composer = ChatComposerState(draft = "look at @src/a.kt please"),
            mention = MentionState(attachedFiles = listOf(file)),
        )

        val next = state.withRemovedMention(file)

        assertEquals("look at  please", next.composer.draft)
        assertTrue(next.mention.attachedFiles.isEmpty())
    }

    @Test
    fun `a mention after the removed one moves left`() {
        val first = mentioned("a.kt", MentionSpan(0, 5, "@a.kt"))
        val second = mentioned("b.kt", MentionSpan(10, 15, "@b.kt"))
        val state = ChatUiState(
            composer = ChatComposerState(draft = "@a.kt and @b.kt"),
            mention = MentionState(attachedFiles = listOf(first, second)),
        )

        val next = state.withRemovedMention(first)

        val remaining = next.mention.attachedFiles.single()
        assertEquals("b.kt", remaining.relativePath)
        assertEquals(5, remaining.span.start)
        assertEquals(10, remaining.span.end)
        assertEquals(" and @b.kt", next.composer.draft)
        assertEquals("@b.kt", next.composer.draft.substring(remaining.span.start, remaining.span.end))
    }

    @Test
    fun `a skill after the removed mention moves left too`() {
        val file = mentioned("a.kt", MentionSpan(0, 5, "@a.kt"))
        val skill = dev.oi.android.data.chat.MentionedSkill(
            id = "s1",
            name = "review",
            span = MentionSpan(6, 13, "/review"),
        )
        val state = ChatUiState(
            composer = ChatComposerState(draft = "@a.kt /review"),
            mention = MentionState(attachedFiles = listOf(file), attachedSkills = listOf(skill)),
        )

        val next = state.withRemovedMention(file)

        assertEquals(1, next.mention.attachedSkills.single().span.start)
        assertEquals("/review", next.composer.draft.substring(1, 8))
    }

    @Test
    fun `a cancelled span is dropped when the ranges overlap`() {
        val span = MentionSpan(4, 12, "@b.kt")
        val shifted = dev.oi.android.data.chat.Mentions.shiftOnRemove(span, 0, 6)

        assertNull(shifted)
    }

    @Test
    fun `a span before the removal does not move`() {
        val span = MentionSpan(0, 5, "@a.kt")
        val shifted = dev.oi.android.data.chat.Mentions.shiftOnRemove(span, 10, 15)

        assertEquals(span, shifted)
    }

    @Test
    fun `the optimistic row shows picker attachments and mentions`() {
        val state = ChatUiState(
            composer = ChatComposerState(
                draft = "see @src/a.kt",
                attachments = listOf(PendingAttachment(null, "shot.png", "image/png", 42)),
            ),
            mention = MentionState(
                attachedFiles = listOf(mentioned("src/a.kt", MentionSpan(4, 13, "@src/a.kt"))),
            ),
        )

        val files = state.optimisticFiles()

        assertEquals(listOf("shot.png", "a.kt"), files.map { it.name })
        assertNull(files.first().reference)
        assertEquals("PNG image", files.first().typeLabel)
        assertNotNull(files.last().reference)
        assertEquals("src/a.kt", files.last().reference?.path)
    }

    @Test
    fun `the optimistic user row carries the files`() {
        val entry = ChatEntry.User(
            id = "local-1",
            text = "see @src/a.kt",
            createdAt = 1L,
            pending = true,
            files = listOf(
                AttachedFile(
                    name = "a.kt",
                    path = "src/a.kt",
                    reference = FileReference(path = "src/a.kt"),
                )
            ),
        )

        assertEquals(1, entry.files.size)
        assertEquals("KT file", entry.files.single().typeLabel)
    }
}
