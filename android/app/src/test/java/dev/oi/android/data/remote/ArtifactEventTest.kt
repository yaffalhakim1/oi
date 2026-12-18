package dev.oi.android.data.remote

import dev.oi.android.core.net.ServerConnection
import dev.oi.android.data.chat.ArtifactContent
import dev.oi.android.data.chat.ArtifactContentDecoder
import dev.oi.android.data.chat.ArtifactKinds
import dev.oi.android.data.chat.ArtifactsState
import dev.oi.android.data.chat.ChatEntry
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

class ArtifactEventTest {

    private val json = Json { ignoreUnknownKeys = true; isLenient = true }
    private val connection = ServerConnection("http://localhost", "x")
    private val events = EventStream(connection = connection, json = json)

    private fun frame(raw: String): JsonObject = json.parseToJsonElement(raw).jsonObject

    @Test
    fun `a durable artifact updated frame is normalized with its metadata`() {
        val normalized = events.normalize(
            frame(
                """{"type":"artifact.updated","session_id":"ses_1","data":
                   {"action":"create","artifact_id":"art_1","version":1,"status":"pending_review",
                    "kind":"plan","title":"Plan","summary":"Do the thing"}}"""
            )
        )
        assertNotNull(normalized)
        assertEquals("artifact.updated", normalized!!.type)
        val data = normalized.data as JsonObject
        assertEquals("ses_1", data["sessionID"]?.jsonPrimitive?.content)
        assertEquals("art_1", data["artifact_id"]?.jsonPrimitive?.content)
        assertEquals("pending_review", data["status"]?.jsonPrimitive?.content)
        assertEquals("create", data["action"]?.jsonPrimitive?.content)
        assertEquals("1", data["version"]?.jsonPrimitive?.content)
    }

    @Test
    fun `an artifact notice maps its raw json metadata to the same event`() {
        val normalized = events.normalize(
            frame(
                """{"type":"notice","session_id":"ses_1","data":
                   {"text":"artifact updated","tool_id":"art_1","tool_name":"artifact",
                    "raw":"{\"action\":\"update\",\"artifact_id\":\"art_1\",\"version\":2,\"status\":\"approved\",\"kind\":\"diff\",\"title\":\"Diff\",\"summary\":\"Small fix\"}"}}"""
            )
        )
        assertNotNull(normalized)
        assertEquals("artifact.updated", normalized!!.type)
        val data = normalized.data as JsonObject
        assertEquals("ses_1", data["sessionID"]?.jsonPrimitive?.content)
        assertEquals("art_1", data["artifact_id"]?.jsonPrimitive?.content)
        assertEquals("update", data["action"]?.jsonPrimitive?.content)
        assertEquals("approved", data["status"]?.jsonPrimitive?.content)
        assertEquals("diff", data["kind"]?.jsonPrimitive?.content)
    }

    @Test
    fun `an artifact updated event asks the chat to refresh artifacts`() {
        val handler = ChatEventHandler(events, "ses_1")
        val event = dev.oi.android.data.remote.dto.StreamEventDto(
            type = "artifact.updated",
            data = json.parseToJsonElement(
                """{"sessionID":"ses_1","action":"create","artifact_id":"art_1","status":"pending_review"}"""
            ),
        )

        val outcome = handler.apply(ChatUiState(artifacts = ArtifactsState(revision = 4)), event)

        assertTrue(ChatEventEffect.RefreshArtifacts in outcome.effects)
        assertEquals(5L, outcome.state.artifacts.revision)
    }

    @Test
    fun `an artifact event adds one timeline card and updates it in place`() {
        val handler = ChatEventHandler(events, "ses_1")
        val create = dev.oi.android.data.remote.dto.StreamEventDto(
            type = "artifact.updated",
            data = json.parseToJsonElement(
                """{"sessionID":"ses_1","action":"create","artifact_id":"art_1","version":1,
                    "status":"pending_review","kind":"plan","title":"Plan","summary":"First"}"""
            ),
        )
        val first = handler.apply(ChatUiState(), create)
        assertEquals(1, first.state.timeline.entries.size)
        val card = first.state.timeline.entries.single() as ChatEntry.Artifact
        assertEquals("art_1", card.artifactId)
        assertEquals(1, card.version)
        assertEquals("pending_review", card.status)

        val update = dev.oi.android.data.remote.dto.StreamEventDto(
            type = "artifact.updated",
            data = json.parseToJsonElement(
                """{"sessionID":"ses_1","action":"reviewed","artifact_id":"art_1","version":2,
                    "status":"approved","kind":"plan","title":"Plan","summary":"Second"}"""
            ),
        )
        val second = handler.apply(first.state, update)
        assertEquals(1, second.state.timeline.entries.size)
        val updated = second.state.timeline.entries.single() as ChatEntry.Artifact
        assertEquals(2, updated.version)
        assertEquals("approved", updated.status)
        assertEquals("Second", updated.summary)
    }

    @Test
    fun `an artifact event for another session is ignored`() {
        val handler = ChatEventHandler(events, "ses_1")
        val event = dev.oi.android.data.remote.dto.StreamEventDto(
            type = "artifact.updated",
            data = json.parseToJsonElement("""{"sessionID":"ses_other","artifact_id":"art_1"}"""),
        )

        val outcome = handler.apply(ChatUiState(artifacts = ArtifactsState(revision = 4)), event)

        assertTrue(outcome.effects.isEmpty())
        assertEquals(4L, outcome.state.artifacts.revision)
    }

    @Test
    fun `content decoder uses utf8 for text and keeps image bytes`() {
        val text = ArtifactContentDecoder.decode("hello".toByteArray(), "text/markdown", ArtifactKinds.Plan)
        assertEquals("hello", (text as ArtifactContent.Text).text)

        val image = ArtifactContentDecoder.decode(byteArrayOf(1, 2, 3), "image/png", ArtifactKinds.Image)
        assertTrue(image is ArtifactContent.Image)

        val svg = ArtifactContentDecoder.decode(
            "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>".toByteArray(),
            "image/svg+xml",
            ArtifactKinds.Image,
        )
        assertTrue(svg is ArtifactContent.Svg)
    }
}
