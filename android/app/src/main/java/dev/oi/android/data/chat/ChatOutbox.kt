package dev.oi.android.data.chat

import dev.oi.android.data.remote.OpenCodeApi
import dev.oi.android.data.remote.dto.PromptFileDto
import dev.oi.android.data.remote.dto.PromptSkillDto
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json
import java.io.File
import java.util.UUID

@Serializable
enum class OutboxStatus { Pending, Sending, Failed }

/**
 * One send the user asked for, kept until the server accepts it.
 *
 * The client id survives a retry so the server can drop a duplicate prompt
 * instead of starting a second turn.
 */
@Serializable
data class OutboxItem(
    val id: String,
    val text: String = "",
    val files: List<PromptFileDto> = emptyList(),
    val skills: List<PromptSkillDto> = emptyList(),
    val delivery: String? = null,
    val status: OutboxStatus = OutboxStatus.Pending,
    val attempts: Int = 0,
    val createdAt: Long = 0L,
    val error: String? = null,
)

/** Where the outbox is persisted; a fake store makes the state machine testable. */
interface OutboxStore {
    fun load(sessionID: String): List<OutboxItem>
    fun save(sessionID: String, items: List<OutboxItem>)
}

class MemoryOutboxStore : OutboxStore {
    private val items = mutableMapOf<String, List<OutboxItem>>()
    override fun load(sessionID: String): List<OutboxItem> = items[sessionID].orEmpty()
    override fun save(sessionID: String, items: List<OutboxItem>) {
        this.items[sessionID] = items.toList()
    }
}

/** JSON file store in the app files directory, one file per session. */
class FileOutboxStore(
    private val directory: File,
    private val json: Json = OpenCodeApi.defaultJson,
) : OutboxStore {
    private val serializer = ListSerializer(OutboxItem.serializer())

    override fun load(sessionID: String): List<OutboxItem> {
        val file = fileFor(sessionID)
        if (!file.exists()) return emptyList()
        return runCatching { json.decodeFromString(serializer, file.readText()) }
            .getOrDefault(emptyList())
    }

    override fun save(sessionID: String, items: List<OutboxItem>) {
        runCatching {
            directory.mkdirs()
            fileFor(sessionID).writeText(json.encodeToString(serializer, items))
        }
    }

    private fun fileFor(sessionID: String): File =
        File(directory, "outbox-" + sessionID.replace(Regex("[^A-Za-z0-9_.-]"), "_") + ".json")
}

/**
 * The send queue state machine for one session.
 *
 * Pending and Sending live only during one attempt; Failed survives a restart
 * so the user can retry or edit the text instead of losing it.
 */
class ChatOutbox(
    private val sessionID: String,
    private val store: OutboxStore,
    private val newID: () -> String = { UUID.randomUUID().toString() },
    private val now: () -> Long = { System.currentTimeMillis() },
) {
    private val items: MutableList<OutboxItem> = store.load(sessionID).toMutableList()

    fun all(): List<OutboxItem> = items.toList()

    fun failed(): List<OutboxItem> = items.filter { it.status == OutboxStatus.Failed }

    fun enqueue(
        text: String,
        files: List<PromptFileDto> = emptyList(),
        skills: List<PromptSkillDto> = emptyList(),
        delivery: String? = null,
    ): OutboxItem {
        val item = OutboxItem(
            id = newID(),
            text = text,
            files = files,
            skills = skills,
            delivery = delivery,
            status = OutboxStatus.Pending,
            createdAt = now(),
        )
        items += item
        persist()
        return item
    }

    /** Records the files and skills read for a send before it goes out. */
    fun updatePayload(
        id: String,
        files: List<PromptFileDto>,
        skills: List<PromptSkillDto>,
    ): OutboxItem? = update(id) { it.copy(files = files, skills = skills) }

    fun markSending(id: String): OutboxItem? = update(id) {
        it.copy(status = OutboxStatus.Sending, attempts = it.attempts + 1, error = null)
    }

    fun markFailed(id: String, error: String): OutboxItem? = update(id) {
        it.copy(status = OutboxStatus.Failed, error = error)
    }

    fun markSent(id: String) {
        if (items.removeAll { it.id == id }) persist()
    }

    /** Returns a failed item to pending for a user-initiated retry. */
    fun retry(id: String): OutboxItem? {
        val index = items.indexOfFirst { it.id == id && it.status == OutboxStatus.Failed }
        if (index < 0) return null
        val updated = items[index].copy(status = OutboxStatus.Pending, error = null)
        items[index] = updated
        persist()
        return updated
    }

    /** Replaces the text of a failed send; a send in flight cannot be edited. */
    fun edit(id: String, text: String): OutboxItem? {
        val index = items.indexOfFirst { it.id == id && it.status != OutboxStatus.Sending }
        if (index < 0) return null
        val updated = items[index].copy(text = text, status = OutboxStatus.Pending, error = null)
        items[index] = updated
        persist()
        return updated
    }

    fun delete(id: String): Boolean {
        val removed = items.removeAll { it.id == id }
        if (removed) persist()
        return removed
    }

    /** The backoff before retrying a failed item, or null when it is not failed. */
    fun retryDelay(id: String): Long? {
        val item = items.firstOrNull { it.id == id } ?: return null
        if (item.status != OutboxStatus.Failed) return null
        return backoffMs(item.attempts)
    }

    fun backoffMs(attempts: Int): Long =
        minOf(BACKOFF_CAP_MS, BACKOFF_BASE_MS shl (attempts - 1).coerceIn(0, 10))

    private fun update(id: String, transform: (OutboxItem) -> OutboxItem): OutboxItem? {
        val index = items.indexOfFirst { it.id == id }
        if (index < 0) return null
        val updated = transform(items[index])
        items[index] = updated
        persist()
        return updated
    }

    private fun persist() {
        store.save(sessionID, items.toList())
    }

    private companion object {
        const val BACKOFF_BASE_MS = 500L
        const val BACKOFF_CAP_MS = 15_000L
    }
}