package dev.oi.android.ui.chat

import dev.oi.android.data.chat.AssistantBlock
import dev.oi.android.data.chat.ChatEntry
import dev.oi.android.data.chat.DELIVERY_QUEUE
import dev.oi.android.data.chat.TimelineReducer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class OptimisticSendTest {

    private fun attachment(name: String = "a.png") =
        PendingAttachment(uri = null, name = name, mime = "image/png", sizeBytes = 10)

    private fun pending(id: String = "local-1", text: String = "hello") =
        ChatEntry.User(id = id, text = text, createdAt = 1L, pending = true)

    private val old = ChatEntry.User(id = "msg_0", text = "old", createdAt = 0L)

    @Test
    fun `optimistic send clears the composer and adds a pending row`() {
        val state = ChatUiState(
            timeline = ChatTimelineState(isLoading = false, entries = listOf(old)),
            composer = ChatComposerState(draft = "hello", attachments = listOf(attachment())),
            error = "old error",
        )

        val next = state.withOptimisticSend(pending())

        assertEquals("", next.composer.draft)
        assertTrue(next.composer.attachments.isEmpty())
        assertNull(next.error)
        assertTrue(next.timeline.isRunning)
        assertEquals("local-1", next.timeline.entries.last().id)
        assertTrue((next.timeline.entries.last() as ChatEntry.User).pending)
    }

    @Test
    fun `failed send removes the pending row and restores the draft and files`() {
        val files = listOf(attachment("shot.png"))
        val original = ChatUiState(
            timeline = ChatTimelineState(isLoading = false, entries = listOf(old)),
            composer = ChatComposerState(draft = "hello", attachments = files),
        )
        val optimistic = original.withOptimisticSend(pending())

        val failed = optimistic.restoreAfterFailedSend(
            text = "hello",
            attachments = original.composer.attachments,
            mentions = MentionState(),
            delivery = null,
            message = "No connection.",
            pendingId = "local-1",
        )

        assertEquals(listOf(old), failed.timeline.entries)
        assertEquals("hello", failed.composer.draft)
        assertEquals(files, failed.composer.attachments)
        assertFalse(failed.timeline.isRunning)
        assertEquals("No connection.", failed.error)
    }

    @Test
    fun `failed queued send keeps the running turn`() {
        val state = ChatUiState(
            timeline = ChatTimelineState(isRunning = true, entries = listOf(old)),
        ).withOptimisticSend(pending(id = "local-2", text = "queued"))

        val failed = state.restoreAfterFailedSend(
            text = "queued",
            attachments = emptyList(),
            mentions = MentionState(),
            delivery = DELIVERY_QUEUE,
            message = "No connection.",
            pendingId = "local-2",
        )

        assertTrue(failed.timeline.isRunning)
        assertEquals(listOf(old), failed.timeline.entries)
    }

    @Test
    fun `merge replaces the optimistic row with the stored user message`() {
        val server = listOf(old, ChatEntry.User("msg_1", "hello", 2L))

        val merged = TimelineReducer.merge(listOf(old, pending()), server)

        assertEquals(listOf("msg_0", "msg_1"), merged.map { it.id })
    }

    @Test
    fun `merge keeps the optimistic row until the server has it`() {
        val merged = TimelineReducer.merge(listOf(old, pending()), listOf(old))

        assertEquals(listOf("msg_0", "local-1"), merged.map { it.id })
        assertTrue((merged.last() as ChatEntry.User).pending)
    }

    @Test
    fun `merge keeps the optimistic row before a streaming reply`() {
        val streaming = ChatEntry.Assistant(
            id = "live-session",
            blocks = listOf(AssistantBlock.Text("working")),
            createdAt = 3L,
            isStreaming = true,
        )

        val merged = TimelineReducer.merge(listOf(old, pending(), streaming), listOf(old))

        assertEquals(listOf("msg_0", "local-1", "live-session"), merged.map { it.id })
    }

    @Test
    fun `merge does not match the optimistic row to an older message with the same text`() {
        val earlier = ChatEntry.User("msg_0", "hello", 0L)
        val merged = TimelineReducer.merge(listOf(earlier, pending()), listOf(earlier))

        assertEquals(listOf("msg_0", "local-1"), merged.map { it.id })
    }

    @Test
    fun `merge drops only the confirmed optimistic row`() {
        val second = pending(id = "local-2", text = "two")
        val server = listOf(old, ChatEntry.User("msg_1", "hello", 2L))

        val merged = TimelineReducer.merge(listOf(old, pending(), second), server)

        assertEquals(listOf("msg_0", "msg_1", "local-2"), merged.map { it.id })
    }
}
