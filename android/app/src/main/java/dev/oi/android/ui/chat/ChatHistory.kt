package dev.oi.android.ui.chat

import dev.oi.android.core.net.Retry
import dev.oi.android.data.chat.ChatEntry
import dev.oi.android.data.chat.HistoryWindow
import dev.oi.android.data.chat.MessageMapper
import dev.oi.android.data.chat.TimelineReducer
import dev.oi.android.data.remote.OpenCodeApi
import dev.oi.android.data.remote.dto.MessagePage
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

/** One decoded newest-window page, ready to fold into the current timeline. */
class NewestWindow(
    val page: MessagePage,
    val entries: List<ChatEntry>,
    val incomingOldestSeq: Long?,
    val newestSeq: Long?,
    val olderCursor: String?,
    val busy: Boolean?,
)

/**
 * Fetches the conversation's windows.
 *
 * The history is read as pages. A newest window is folded into the state that
 * is current when it lands, through [withNewest]. Nothing here holds a
 * snapshot of the screen, so no answer can put an old timeline back on screen.
 */
class ChatHistory(
    private val sessionID: String,
    private val api: OpenCodeApi,
) {

    /** The newest window of history plus the busy flag. */
    suspend fun newest(): NewestWindow = window(Retry.read { api.messagePage(sessionID) })

    /** One older page, for scrolling back. */
    suspend fun older(cursor: String): MessagePage =
        Retry.read { api.messagePage(sessionID, cursor = cursor) }

    private suspend fun window(page: MessagePage): NewestWindow {
        val entries = page.messages.mapNotNull(MessageMapper::toEntry).asReversed()
        val incomingOldest = page.messages.firstOrNull()?.seq() ?: page.messages.lastOrNull()?.seq()
        val newest = page.messages.lastOrNull()?.seq()
        val busy = runCatching { api.sessionBusy(sessionID) }.getOrNull()
        return NewestWindow(
            page = page,
            entries = entries,
            incomingOldestSeq = incomingOldest,
            newestSeq = newest,
            olderCursor = page.olderCursor,
            busy = busy,
        )
    }
}

/**
 * Folds a newest window into the current timeline.
 *
 * The window is merged rather than replacing the timeline, because older pages
 * the user scrolled back to are not in it, and live text may be ahead of the
 * server projection.
 */
fun ChatTimelineState.withNewest(window: NewestWindow): ChatTimelineState {
    val merged = HistoryWindow.merge(entries, window.entries, newestSeq, window.incomingOldestSeq)
    val nextNewest = if (merged.reset) window.newestSeq else window.newestSeq ?: newestSeq
    return copy(
        entries = merged.entries,
        isLoading = false,
        isRunning = window.busy ?: isRunning,
        olderCursor = TimelineReducer.nextOlderCursor(olderCursor, window.olderCursor),
        newestSeq = nextNewest,
        title = title.ifBlank { merged.entries.firstUserLine() },
    )
}

/** Prepends one older page to the current timeline, without duplicates. */
fun ChatTimelineState.withOlder(page: MessagePage, cursor: String): ChatTimelineState {
    val older = page.messages.mapNotNull(MessageMapper::toEntry).asReversed()
    val existing = entries.mapTo(HashSet()) { it.id }
    return copy(
        entries = older.filterNot { it.id in existing } + entries,
        // Another refresh may have moved the cursor while this page was in
        // flight. Only a page fetched for the current cursor moves it on.
        olderCursor = if (olderCursor == cursor) page.olderCursor else olderCursor,
        loadingOlder = false,
    )
}

/** The first thing the user said, as a title for a session that has none. */
internal fun List<ChatEntry>.firstUserLine(): String =
    filterIsInstance<ChatEntry.User>()
        .firstOrNull()
        ?.text
        ?.lineSequence()
        ?.firstOrNull()
        ?.trim()
        ?.take(60)
        .orEmpty()

/** A history row's branch seq, when the page carries one. */
internal fun JsonObject.seq(): Long? =
    (this["seq"] as? JsonPrimitive)?.contentOrNull?.toLongOrNull()
