package dev.oi.android.data.remote

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Test

class OiMappingSessionTest {

    private fun parse(raw: String) = OiMapping.session(Json.parseToJsonElement(raw).jsonObject)!!

    @Test
    fun `updated_ns wins when the daemon sends it`() {
        val session = parse(
            """{"id":"s_1","created_ns":1000000000,"updated_ns":5000000000,"head":"e_0000000000000001aa"}""",
        )
        assertEquals(1000.0, session.time.created, 0.0)
        assertEquals(5000.0, session.time.updated ?: 0.0, 0.0)
    }

    @Test
    fun `old daemon falls back to the head event timestamp`() {
        val session = parse(
            """{"id":"s_1","created_ns":1000000000,"head":"e_0000000077359400aa"}""",
        )
        assertEquals(2000.0, session.time.updated ?: 0.0, 0.0)
    }
}
