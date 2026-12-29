package dev.oi.android.ui.chat

import dev.oi.android.data.chat.ChatEntry
import dev.oi.android.data.chat.HistoryWindow
import dev.oi.android.data.remote.dto.MessagePage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ChatHistoryTest {

    @Test
    fun `a gap resets the merged window`() {
        val old = ChatEntry.User("u1", "old", 1L)
        val fresh = ChatEntry.User("u2", "new", 2L)

        val result = HistoryWindow.merge(listOf(old), listOf(fresh), loadedNewestSeq = 10, incomingOldestSeq = 40)

        assertTrue(result.reset)
        assertEquals(listOf(fresh), result.entries)
    }

    @Test
    fun `an overlapping window keeps older pages`() {
        val old = ChatEntry.User("u1", "old", 1L)
        val shared = ChatEntry.User("u2", "mid", 2L)
        val fresh = ChatEntry.User("u3", "new", 3L)

        val result = HistoryWindow.merge(listOf(old, shared), listOf(shared, fresh), 20, 20)

        assertFalse(result.reset)
        assertEquals(listOf("u1", "u2", "u3"), result.entries.map { it.id })
    }

    @Test
    fun `contiguous and open windows are not gaps`() {
        assertTrue(HistoryWindow.hasGap(10, 12))
        assertFalse(HistoryWindow.hasGap(10, 11))
        assertFalse(HistoryWindow.hasGap(10, 5))
        assertFalse(HistoryWindow.hasGap(null, 5))
        assertFalse(HistoryWindow.hasGap(10, null))
    }

    @Test
    fun `a newest window folds into the current timeline`() {
        val cached = ChatEntry.User("u1", "old", 1L)
        val newest = ChatEntry.Assistant(
            id = "a2",
            blocks = listOf(dev.oi.android.data.chat.AssistantBlock.Text("new")),
            createdAt = 2L,
            isStreaming = false,
        )
        val window = NewestWindow(
            page = MessagePage(emptyList(), olderCursor = "cursor-1"),
            entries = listOf(cached, newest),
            incomingOldestSeq = 1,
            newestSeq = 2,
            olderCursor = "cursor-1",
            busy = true,
        )

        val state = ChatTimelineState(entries = listOf(cached), isLoading = true, newestSeq = 1)
        val next = state.withNewest(window)

        assertEquals(listOf("u1", "a2"), next.entries.map { it.id })
        assertFalse(next.isLoading)
        assertTrue(next.isRunning)
        assertEquals("cursor-1", next.olderCursor)
        assertEquals(2L, next.newestSeq)
    }

    @Test
    fun `the newest window is applied to the latest state not a snapshot`() {
        // A live row that arrives while the fetch is in flight lives in the
        // current state. Folding the page into that state keeps the row. The
        // old shape folded into a snapshot and wrote the snapshot back.
        val live = ChatEntry.Assistant(
            id = "live-m1",
            blocks = listOf(dev.oi.android.data.chat.AssistantBlock.Text("streaming text")),
            createdAt = 3L,
            isStreaming = true,
        )
        val server = ChatEntry.User("u1", "old", 1L)
        val window = NewestWindow(
            page = MessagePage(emptyList(), olderCursor = null),
            entries = listOf(server),
            incomingOldestSeq = 1,
            newestSeq = 1,
            olderCursor = null,
            busy = null,
        )

        val current = ChatTimelineState(entries = listOf(server, live), isLoading = false)
        val next = current.withNewest(window)

        assertTrue(next.entries.any { it.id == "live-m1" })
        assertEquals("u1", next.entries.first().id)
    }

    @Test
    fun `a newest window does not turn off a running turn it cannot see`() {
        val window = NewestWindow(
            page = MessagePage(emptyList(), olderCursor = null),
            entries = emptyList(),
            incomingOldestSeq = null,
            newestSeq = null,
            olderCursor = null,
            busy = null,
        )
        val state = ChatTimelineState(isRunning = true)
        assertTrue(state.withNewest(window).isRunning)
    }
}
