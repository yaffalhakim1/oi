package dev.oi.android.data.remote

import dev.oi.android.core.net.ServerConnection
import dev.oi.android.data.chat.Subagent
import dev.oi.android.data.chat.activeSubagents
import dev.oi.android.ui.chat.ChatEventEffect
import dev.oi.android.ui.chat.ChatEventHandler
import dev.oi.android.ui.chat.ChatUiState
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SubagentEventTest {

    private val json = Json { ignoreUnknownKeys = true; isLenient = true }
    private val connection = ServerConnection("http://localhost", "x")
    private val events = EventStream(connection = connection, json = json)

    private fun frame(raw: String): JsonObject = json.parseToJsonElement(raw).jsonObject

    @Test
    fun `live child activity is routed to the parent session`() {
        val normalized = events.normalize(
            frame(
                """{"type":"subagent.activity","session_id":"s_child","data":
                   {"agent":"explore","text":"scanning auth","parent_session_id":"s_root","tool_id":"call_1","depth":1}}"""
            )
        )
        assertNotNull(normalized)
        assertEquals("session.subagent.activity", normalized!!.type)
        val data = normalized.data as JsonObject
        assertEquals("s_root", data["sessionID"]?.jsonPrimitive?.content)
        assertEquals("explore", data["agent"]?.jsonPrimitive?.content)
        assertEquals("scanning auth", data["text"]?.jsonPrimitive?.content)
        assertEquals("call_1", data["toolID"]?.jsonPrimitive?.content)
        assertEquals("s_root", data["parentSessionID"]?.jsonPrimitive?.content)
    }

    @Test
    fun `durable subagent activity stays on its own session`() {
        val normalized = events.normalize(
            frame("""{"type":"subagent.activity","session_id":"s_root","data":{"id":"e_1"}}""")
        )
        assertNotNull(normalized)
        assertEquals("session.subagent.activity", normalized!!.type)
        val data = normalized.data as JsonObject
        assertEquals("s_root", data["sessionID"]?.jsonPrimitive?.content)
    }

    @Test
    fun `a subagent activity event asks the chat to refresh children`() {
        val handler = ChatEventHandler(events, "s_root")
        val event = events.normalize(
            frame(
                """{"type":"subagent.activity","session_id":"s_child","data":
                   {"agent":"explore","text":"scanning","parent_session_id":"s_root","depth":1}}"""
            )
        )!!

        val outcome = handler.apply(ChatUiState(), event)
        assertTrue(ChatEventEffect.RefreshSubagents in outcome.effects)

        val otherOutcome = ChatEventHandler(events, "s_other").apply(ChatUiState(), event)
        assertTrue(otherOutcome.effects.isEmpty())
    }

    @Test
    fun `the children response maps child state and ignores blank ids`() {
        val root = json.parseToJsonElement(
            """{"children":[
                {"id":"s_child","agent":"explore","title":"Scan auth","state":"running","events":3},
                {"id":"s_done","agent":"general","title":"Fix tests","state":"done","events":9},
                {"id":"","agent":"general","title":"Broken","state":"running"}
            ]}"""
        ).jsonObject

        val children = OiMapping.children(root)
        assertEquals(listOf("s_child", "s_done"), children.map { it.id })
        assertEquals("explore", children[0].agent)
        assertEquals("Scan auth", children[0].title)
        assertEquals("running", children[0].state)
        assertEquals("done", children[1].state)
    }

    @Test
    fun `only queued and running children keep a chip`() {
        val list = listOf(
            Subagent("s_1", "explore", "scan", "queued"),
            Subagent("s_2", "general", "fix", "running"),
            Subagent("s_3", "general", "done", "done"),
        )

        assertEquals(listOf("s_1", "s_2"), list.activeSubagents().map { it.id })
        assertEquals("queued", list[0].statusLabel)
        assertEquals("running", list[1].statusLabel)
        assertEquals("sub-agent", Subagent("s_4", "", "", "running").label)
    }
}
