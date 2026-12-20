package dev.oi.android.data.chat

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class MessageUsageTest {

    @Test
    fun `assistant usage is kept on the entry`() {
        val message = Json.parseToJsonElement(
            """{"id":"msg_1","role":"assistant","created_ns":1000000,"usage":{"input":120,"output":40},"parts":[]}"""
        ).jsonObject
        val entry = MessageMapper.toEntry(message) as ChatEntry.Assistant
        assertEquals(TokenUsage(input = 120, output = 40), entry.usage)
    }

    @Test
    fun `a user message carries no usage`() {
        val message = Json.parseToJsonElement(
            """{"id":"msg_2","role":"user","created_ns":1000000,"parts":[{"type":"text","text":"hi"}]}"""
        ).jsonObject
        val entry = MessageMapper.toEntry(message) as ChatEntry.User
        assertNull((entry as? ChatEntry.Assistant)?.usage)
    }
}