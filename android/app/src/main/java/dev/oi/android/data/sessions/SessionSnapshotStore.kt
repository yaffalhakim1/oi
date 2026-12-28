package dev.oi.android.data.sessions

import dev.oi.android.data.remote.dto.SessionDto
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File

/** The last session list shown, with its paging cursor. */
@Serializable
data class CachedSessions(
    val updatedAt: Long = 0L,
    val sessions: List<SessionDto> = emptyList(),
    val olderCursor: String? = null,
)

/** Keeps the last session list on disk, so a reopen shows rows before the network answers. */
class SessionSnapshotStore(
    private val file: File,
    private val now: () -> Long = { System.currentTimeMillis() },
    private val maxAgeMs: Long = MAX_AGE_MS,
) {
    private val json = Json { ignoreUnknownKeys = true }

    fun load(): CachedSessions? {
        if (!file.isFile) return null
        val cached = runCatching {
            json.decodeFromString(CachedSessions.serializer(), file.readText())
        }.getOrNull() ?: return null
        if (now() - cached.updatedAt > maxAgeMs) return null
        return cached
    }

    fun save(sessions: List<SessionDto>, olderCursor: String?) {
        runCatching {
            file.parentFile?.mkdirs()
            file.writeText(
                json.encodeToString(
                    CachedSessions.serializer(),
                    CachedSessions(now(), sessions, olderCursor),
                ),
            )
        }
    }

    private companion object {
        const val MAX_AGE_MS = 14L * 24 * 60 * 60 * 1000
    }
}
