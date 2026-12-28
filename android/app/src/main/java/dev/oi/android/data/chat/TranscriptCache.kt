package dev.oi.android.data.chat

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import java.io.File
import java.security.MessageDigest

/** The last message page shown for one session. */
@Serializable
data class CachedTranscript(
    val updatedAt: Long,
    val messages: List<JsonObject> = emptyList(),
    val olderCursor: String? = null,
)

/**
 * Keeps the last rendered message page per session on disk.
 *
 * A reopened chat shows its rows at once instead of a spinner. The cache is
 * bounded in entries, bytes and age, because old sessions are never read again
 * and a phone should not keep every transcript forever.
 */
class TranscriptCache(
    private val dir: File,
    private val now: () -> Long = { System.currentTimeMillis() },
    private val maxEntries: Int = MAX_ENTRIES,
    private val maxBytes: Long = MAX_BYTES,
    private val maxAgeMs: Long = MAX_AGE_MS,
) {
    private val json = Json { ignoreUnknownKeys = true }

    fun load(server: String, sessionID: String): CachedTranscript? {
        val file = fileFor(server, sessionID)
        if (!file.isFile) return null
        val cached = runCatching {
            json.decodeFromString(CachedTranscript.serializer(), file.readText())
        }.getOrNull() ?: return null
        if (now() - cached.updatedAt > maxAgeMs) {
            file.delete()
            return null
        }
        return cached
    }

    fun save(server: String, sessionID: String, messages: List<JsonObject>, olderCursor: String?) {
        if (messages.isEmpty()) return
        val encoded = json.encodeToString(
            CachedTranscript.serializer(),
            CachedTranscript(now(), messages, olderCursor),
        )
        if (encoded.toByteArray().size > maxBytes) return
        runCatching {
            dir.mkdirs()
            val file = fileFor(server, sessionID)
            file.writeText(encoded)
            prune(keep = file)
        }
    }

    fun fileFor(server: String, sessionID: String): File =
        File(dir, digest("$server|$sessionID") + ".json")

    /** Drops expired files, then the oldest ones past the count and size limits. */
    private fun prune(keep: File) {
        val files = dir.listFiles { file -> file.isFile && file.extension == "json" }
            ?.sortedByDescending { it.lastModified() }
            ?: return
        var total = keep.length()
        var kept = 1
        files.forEach { file ->
            if (file == keep) return@forEach
            val expired = now() - file.lastModified() > maxAgeMs
            val overCount = kept >= maxEntries
            val overBytes = total + file.length() > maxBytes
            if (expired || overCount || overBytes) {
                file.delete()
            } else {
                kept += 1
                total += file.length()
            }
        }
    }

    private fun digest(value: String): String =
        MessageDigest.getInstance("SHA-256")
            .digest(value.toByteArray())
            .joinToString("") { (it.toInt() and 0xff).toString(16).padStart(2, '0') }
            .take(40)

    companion object {
        const val MAX_ENTRIES = 16
        const val MAX_BYTES = 4L * 1024 * 1024
        const val MAX_AGE_MS = 14L * 24 * 60 * 60 * 1000
    }
}
