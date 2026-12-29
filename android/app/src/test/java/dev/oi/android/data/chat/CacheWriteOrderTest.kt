package dev.oi.android.data.chat

import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Test

class CacheWriteOrderTest {

    private val dir: File = Files.createTempDirectory("oi-cache-order").toFile()

    @Test
    fun `a newer page replaces a pending older one`() = runBlocking {
        val cache = TranscriptCache(File(dir, "debounced"))
        val writer = TranscriptCacheWriter(cache, "http://server", "s1", debounceMs = 30)
        writer.offer(listOf(message("old")), null)
        writer.offer(listOf(message("new")), "cursor")
        writer.close()
        val loaded = awaitLoaded(cache)
        assertEquals(listOf("new"), loaded.messages.map { it.id() })
        assertEquals("cursor", loaded.olderCursor)
    }

    @Test
    fun `flush writes without waiting for the debounce`() = runBlocking {
        val cache = TranscriptCache(File(dir, "flush"))
        val writer = TranscriptCacheWriter(cache, "http://server", "s1", debounceMs = 60_000)
        writer.offer(listOf(message("flushed")), null)
        writer.flush()
        val loaded = awaitLoaded(cache)
        assertEquals(listOf("flushed"), loaded.messages.map { it.id() })
        writer.close()
    }

    @Test
    fun `a close writes the pending page`() = runBlocking {
        val cache = TranscriptCache(File(dir, "close"))
        val writer = TranscriptCacheWriter(cache, "http://server", "s1", debounceMs = 60_000)
        writer.offer(listOf(message("closed")), null)
        writer.close()
        val loaded = awaitLoaded(cache)
        assertEquals(listOf("closed"), loaded.messages.map { it.id() })
    }

    private suspend fun awaitLoaded(cache: TranscriptCache): CachedTranscript {
        var loaded: CachedTranscript? = null
        withTimeout(2_000) {
            while (loaded == null) {
                loaded = cache.load("http://server", "s1")
                if (loaded == null) delay(10)
            }
        }
        return loaded!!
    }

    private fun message(id: String): JsonObject = buildJsonObject {
        put("id", id)
        put("role", "user")
    }

    private fun JsonObject.id(): String? = (this["id"] as? kotlinx.serialization.json.JsonPrimitive)?.content
}
