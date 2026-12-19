package dev.oi.android.data.remote

import dev.oi.android.core.net.ServerConnection
import dev.oi.android.ui.chat.ChatEventEffect
import dev.oi.android.ui.chat.ChatEventHandler
import dev.oi.android.ui.chat.ChatUiState
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class StreamCursorTest {

    private val json = Json { ignoreUnknownKeys = true; isLenient = true }
    private val events = EventStream(
        connection = ServerConnection("http://localhost", "x"),
        json = json,
    )

    @Test
    fun `a durable frame advances the cursor even when its payload is bookkeeping`() {
        val event = events.acceptFrame(
            """{"id":"e_123","seq":1,"type":"message.created","session_id":"s_1","data":{"id":"msg_e_123","role":"user","text":"hi"}}"""
        )
        assertNull(event)
        assertEquals("e_123", events.currentAfter())
    }

    @Test
    fun `a live frame leaves the cursor alone`() {
        events.setAfter("e_prev")
        val event = events.acceptFrame(
            """{"type":"part.delta","session_id":"s_1","ephemeral":true,"data":{"message_id":"m_1","part":"text","text":"hi"}}"""
        )
        assertNotNull(event)
        assertEquals("session.text.delta", event!!.type)
        assertEquals("e_prev", events.currentAfter())
    }

    @Test
    fun `a durable SSE id is used when the frame has no JSON id`() {
        events.acceptFrame("""{"type":"message.created","session_id":"s_1","data":{}}""", "e_sse")
        assertEquals("e_sse", events.currentAfter())
    }

    @Test
    fun `compaction asks the chat to refresh the transcript`() {
        val event = events.acceptFrame(
            """{"id":"e_9","seq":9,"type":"compaction.completed","session_id":"s_1","data":{"id":"msg_e_9"}}"""
        )
        assertEquals("session.compaction", event!!.type)
        assertEquals("e_9", events.currentAfter())
        val outcome = ChatEventHandler(events, "s_1").apply(ChatUiState(), event)
        assertTrue(ChatEventEffect.Refresh in outcome.effects)
    }
}
