package dev.oi.android.data.chat

import dev.oi.android.data.remote.dto.SessionDto
import dev.oi.android.data.sessions.SessionSnapshotStore
import java.io.File
import java.nio.file.Files
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class TranscriptCacheTest {

    private val dir: File = Files.createTempDirectory("oi-cache-test").toFile()

    @Test
    fun `a saved page loads back with its cursor`() {
        val cache = TranscriptCache(File(dir, "transcripts"))
        val messages = listOf(message("m1"), message("m2"))
        cache.save("http://server", "s1", messages, olderCursor = "12")
        val loaded = cache.load("http://server", "s1")
        assertNotNull(loaded)
        assertEquals(messages, loaded!!.messages)
        assertEquals("12", loaded.olderCursor)
        assertNull(cache.load("http://other", "s1"))
    }

    @Test
    fun `an expired entry is dropped`() {
        var clock = 0L
        val cache = TranscriptCache(File(dir, "expired"), now = { clock }, maxAgeMs = 1_000)
        cache.save("http://server", "s1", listOf(message("m1")), null)
        clock = 2_000L
        assertNull(cache.load("http://server", "s1"))
    }

    @Test
    fun `the cache keeps at most the newest entries`() {
        val store = File(dir, "bounded")
        val cache = TranscriptCache(store, maxEntries = 2, maxBytes = 1_000_000)
        repeat(4) { index ->
            cache.save("http://server", "s$index", listOf(message("m$index")), null)
        }
        val files = store.listFiles { file -> file.isFile && file.extension == "json" }.orEmpty()
        assertEquals(2, files.size)
        assertNotNull(cache.load("http://server", "s3"))
    }

    @Test
    fun `the session snapshot loads back and expires`() {
        var clock = 0L
        val file = File(dir, "sessions.json")
        val store = SessionSnapshotStore(file, now = { clock }, maxAgeMs = 1_000)
        store.save(listOf(SessionDto(id = "s1", title = "One")), olderCursor = "9")
        val loaded = store.load()
        assertNotNull(loaded)
        assertEquals("s1", loaded!!.sessions.single().id)
        assertEquals("9", loaded.olderCursor)
        clock = 2_000L
        assertNull(store.load())
    }

    private fun message(id: String): JsonObject = buildJsonObject {
        put("id", id)
        put("role", "user")
    }
}
