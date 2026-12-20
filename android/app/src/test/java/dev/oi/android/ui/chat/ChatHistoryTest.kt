package dev.oi.android.ui.chat

import dev.oi.android.data.chat.ChatEntry
import dev.oi.android.data.chat.HistoryWindow
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ChatHistoryTest {

    @Test
    fun `a newer request makes an older one stale`() {
        val gate = RequestGate()
        val first = gate.start()
        assertTrue(gate.isCurrent(first))
        val second = gate.start()
        assertFalse(gate.isCurrent(first))
        assertTrue(gate.isCurrent(second))
    }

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
}