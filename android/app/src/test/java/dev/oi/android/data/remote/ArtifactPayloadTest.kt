package dev.oi.android.data.remote

import dev.oi.android.data.chat.ArtifactDecision
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test

class ArtifactPayloadTest {

    @Test
    fun `approve review sends version decision resume and queue delivery`() {
        val body = ArtifactPayloads.reviewBody(
            version = 2,
            decision = ArtifactDecision.Approve,
            note = null,
            resume = true,
            delivery = "queue",
        )

        assertEquals(2, body["version"]?.jsonPrimitive?.int)
        assertEquals("approve", body["decision"]?.jsonPrimitive?.content)
        assertEquals(true, body["resume"]?.jsonPrimitive?.boolean)
        assertEquals("queue", body["delivery"]?.jsonPrimitive?.content)
        assertNull(body["note"])
    }

    @Test
    fun `reject review sends the optional note and omits a blank one`() {
        val withNote = ArtifactPayloads.reviewBody(1, ArtifactDecision.Reject, "Use a smaller diff", true, "queue")
        val blank = ArtifactPayloads.reviewBody(1, ArtifactDecision.Reject, "   ", true, "queue")

        assertEquals("Use a smaller diff", withNote["note"]?.jsonPrimitive?.content)
        assertFalse(blank.containsKey("note"))
    }

    @Test
    fun `line comment sends anchors and quote while general comment omits them`() {
        val line = ArtifactPayloads.commentBody(3, "Fix this", 7, 7, "old text")
        val general = ArtifactPayloads.commentBody(3, "Looks good")

        assertEquals(3, line["version"]?.jsonPrimitive?.int)
        assertEquals(7, line["line_start"]?.jsonPrimitive?.int)
        assertEquals(7, line["line_end"]?.jsonPrimitive?.int)
        assertEquals("old text", line["quote"]?.jsonPrimitive?.content)
        assertEquals("Fix this", line["body"]?.jsonPrimitive?.content)
        assertEquals("Looks good", general["body"]?.jsonPrimitive?.content)
        assertFalse(general.containsKey("line_start"))
        assertFalse(general.containsKey("quote"))
    }

    @Test
    fun `review payload is a json object with only the contract keys`() {
        val body: JsonObject = ArtifactPayloads.reviewBody(4, ArtifactDecision.Approve)
        assertEquals(setOf("version", "decision", "resume", "delivery"), body.keys)
    }
}
