package dev.oi.android.data.chat

import dev.oi.android.data.remote.dto.PromptFileDto
import dev.oi.android.data.remote.dto.PromptSkillDto
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ChatOutboxTest {

    private class FakeStore : OutboxStore {
        val saved = mutableMapOf<String, List<OutboxItem>>()
        override fun load(sessionID: String): List<OutboxItem> = saved[sessionID].orEmpty()
        override fun save(sessionID: String, items: List<OutboxItem>) {
            saved[sessionID] = items.toList()
        }
    }

    @Test
    fun `a failed send survives a restart`() {
        val store = FakeStore()
        val outbox = ChatOutbox("s_1", store, newID = { "c_1" }, now = { 10L })
        val item = outbox.enqueue(
            text = "hello",
            files = listOf(PromptFileDto(uri = "file:///a.txt", name = "a.txt")),
            skills = listOf(PromptSkillDto(id = "skill_a")),
            delivery = "queue",
        )
        assertEquals(OutboxStatus.Pending, item.status)
        outbox.markSending(item.id)
        outbox.markFailed(item.id, "offline")

        val reloaded = ChatOutbox("s_1", store)
        val failed = reloaded.all().single()
        assertEquals(OutboxStatus.Failed, failed.status)
        assertEquals("hello", failed.text)
        assertEquals(1, failed.attempts)
        assertEquals("offline", failed.error)
        assertEquals("queue", failed.delivery)
        assertEquals(1, failed.files.size)
        assertEquals("skill_a", failed.skills.single().id)
    }

    @Test
    fun `a user retry returns the item to pending`() {
        val outbox = ChatOutbox("s_1", FakeStore(), newID = { "c_2" })
        val item = outbox.enqueue("retry me")
        outbox.markSending(item.id)
        outbox.markFailed(item.id, "offline")

        val retried = outbox.retry(item.id)
        assertEquals(OutboxStatus.Pending, retried?.status)
        assertNull(retried?.error)
        assertNull("a pending send has no retry delay", outbox.retryDelay(item.id))
    }

    @Test
    fun `editing replaces the text of a failed send`() {
        val outbox = ChatOutbox("s_1", FakeStore(), newID = { "c_3" })
        val item = outbox.enqueue("typo")
        outbox.markSending(item.id)
        outbox.markFailed(item.id, "offline")

        val edited = outbox.edit(item.id, "fixed")
        assertEquals("fixed", edited?.text)
        assertEquals(OutboxStatus.Pending, edited?.status)
        assertNull(edited?.error)
    }

    @Test
    fun `a send in flight cannot be edited`() {
        val outbox = ChatOutbox("s_1", FakeStore(), newID = { "c_4" })
        val item = outbox.enqueue("sending")
        outbox.markSending(item.id)
        assertNull(outbox.edit(item.id, "changed"))
    }

    @Test
    fun `mark sent and delete remove the item from the store`() {
        val store = FakeStore()
        var next = 0
        val outbox = ChatOutbox("s_1", store, newID = { "c_5_${++next}" })
        val sent = outbox.enqueue("one")
        val dropped = outbox.enqueue("two")
        outbox.markSending(sent.id)
        outbox.markSent(sent.id)
        assertTrue(outbox.delete(dropped.id))
        assertFalse(outbox.delete(dropped.id))
        assertTrue(ChatOutbox("s_1", store).all().isEmpty())
    }

    @Test
    fun `the retry delay grows with attempts and caps`() {
        val outbox = ChatOutbox("s_1", FakeStore(), newID = { "c_6" })
        val item = outbox.enqueue("backoff")
        outbox.markSending(item.id)
        outbox.markFailed(item.id, "offline")
        assertEquals(500L, outbox.retryDelay(item.id))
        repeat(5) {
            outbox.markSending(item.id)
            outbox.markFailed(item.id, "offline")
        }
        assertEquals(15_000L, outbox.retryDelay(item.id))
        assertEquals(15_000L, outbox.backoffMs(30))
    }
}