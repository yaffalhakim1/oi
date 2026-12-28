package dev.oi.android.ui.chat

import dev.oi.android.core.net.Retry
import dev.oi.android.data.chat.ChatEntry
import dev.oi.android.data.chat.HistoryWindow
import dev.oi.android.data.chat.MessageMapper
import dev.oi.android.data.chat.TimelineReducer
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import dev.oi.android.data.remote.OpenCodeApi
import dev.oi.android.data.remote.dto.MessagePage
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private const val RESYNC_DELAY_MS = 900L
private const val POLL_PAGE_SIZE = 20

/**
 * Fetches and pages the conversation.
 *
 * The server caps a page at 200 messages, so a long session is read a window
 * at a time. The newest window is the one that matters: fetching from the
 * start would show the beginning of the conversation forever and never the
 * current turn.
 */
class ChatHistory(
    private val sessionID: String,
    private val api: OpenCodeApi,
    /** Called with every newest-window page, so the transcript cache stays fresh. */
    private val onPage: (MessagePage) -> Unit = {},
) {

    private var resyncJob: Job? = null

    /** Every refresh and page takes a ticket; an older answer is dropped. */
    private val gate = RequestGate()

    /** Seq of the newest loaded row, used to spot a gap between windows. */
    private var loadedNewestSeq: Long? = null

    /**
     * Pulls the projected history, debounced.
     *
     * The event feed is live-only: text the client never saw — because the
     * socket was down, or the turn began before it connected — only exists on
     * the server.
     *
     * Debounced because deltas arrive many times a second and each resync is a
     * full message fetch.
     */
    fun scheduleResync(
        scope: CoroutineScope,
        current: () -> ChatTimelineState,
        onTimeline: (ChatTimelineState) -> Unit,
    ) {
        if (resyncJob?.isActive == true) return
        resyncJob = scope.launch {
            delay(RESYNC_DELAY_MS)
            val timeline = runCatching { resync(current()) }.getOrNull() ?: return@launch
            onTimeline(timeline)
        }
    }

    fun stop() {
        resyncJob?.cancel()
        resyncJob = null
    }

    /**
     * The newest window of history, folded into what is already loaded.
     *
     * The window is merged rather than replacing the timeline, because the
     * pages the user scrolled back and loaded are not in it.
     */
    suspend fun refresh(current: ChatTimelineState): ChatTimelineState {
        val ticket = gate.start()
        val page = Retry.read { api.messagePage(sessionID) }
        if (!gate.isCurrent(ticket)) return current
        onPage(page)
        val entries = page.messages.mapNotNull(MessageMapper::toEntry).asReversed()
        val incomingOldest = page.messages.firstOrNull()?.seq() ?: page.messages.lastOrNull()?.seq()
        val merged = HistoryWindow.merge(current.entries, entries, loadedNewestSeq, incomingOldest)
        val newest = page.messages.lastOrNull()?.seq()
        loadedNewestSeq = if (merged.reset) newest else newest ?: loadedNewestSeq
        val busy = runCatching { api.sessionBusy(sessionID) }.getOrNull()
        return current.copy(
            entries = merged.entries,
            isLoading = false,
            isRunning = busy ?: current.isRunning,
            olderCursor = TimelineReducer.nextOlderCursor(current.olderCursor, page.olderCursor),
            // A new session has no server-side title yet. The first user line
            // is a better label than the word "Session".
            title = current.title.ifBlank { merged.entries.firstUserLine() },
        )
    }

    /**
     * The projected history, for the debounced resync during a live turn.
     *
     * The event feed is live-only: text the client never saw — because the
     * socket was down, or the turn began before it connected — only exists on
     * the server.
     *
     * [isRunning] is deliberately left alone. It is the turn's lifecycle, which
     * the execution events own; deriving it from the projection here meant a
     * resync that landed between two steps could turn it off, and the Stop
     * button disappeared in the middle of a long turn.
     */
    suspend fun resync(current: ChatTimelineState): ChatTimelineState {
        val ticket = gate.start()
        val page = Retry.read { api.messagePage(sessionID) }
        if (!gate.isCurrent(ticket)) return current
        onPage(page)
        val entries = page.messages.mapNotNull(MessageMapper::toEntry).asReversed()
        val newest = page.messages.lastOrNull()?.seq()
        loadedNewestSeq = newest ?: loadedNewestSeq
        return current.copy(
            entries = TimelineReducer.merge(current.entries, entries),
            isLoading = false,
            olderCursor = TimelineReducer.nextOlderCursor(current.olderCursor, page.olderCursor),
        )
    }

    /**
     * A light newest-window reconcile for the polling fallback.
     *
     * A tunnel can keep TCP open while it stops delivering SSE frames, so the
     * screen cannot rely on the stream alone to end a turn. The poll reads only
     * the newest 20 messages plus the busy flag, and leaves the older-page
     * cursor alone so scrollback stays intact.
     */
    suspend fun poll(current: ChatTimelineState): ChatTimelineState {
        val ticket = gate.start()
        val page = Retry.read { api.messagePage(sessionID, limit = POLL_PAGE_SIZE) }
        if (!gate.isCurrent(ticket)) return current
        val newest = page.messages.mapNotNull(MessageMapper::toEntry).asReversed()
        val merged = TimelineReducer.merge(current.entries, newest)
        val busy = runCatching { api.sessionBusy(sessionID) }.getOrNull()
        return current.copy(
            entries = merged,
            isLoading = false,
            isRunning = busy ?: current.isRunning,
            title = current.title.ifBlank { merged.firstUserLine() },
        )
    }

    /**
     * The next older page, prepended, so scrolling up reaches the start of a
     * long conversation instead of stopping at the newest 200 messages.
     */
    suspend fun loadOlder(current: ChatTimelineState): ChatTimelineState {
        val cursor = current.olderCursor ?: return current
        val ticket = gate.start()
        val page = api.messagePage(sessionID, cursor = cursor)
        if (!gate.isCurrent(ticket)) return current.copy(loadingOlder = false)
        val older = page.messages.mapNotNull(MessageMapper::toEntry).asReversed()
        // Guard against a resync having replaced the timeline while this page
        // was in flight.
        val existing = current.entries.map { it.id }.toSet()
        return current.copy(
            entries = older.filterNot { it.id in existing } + current.entries,
            olderCursor = page.olderCursor,
            loadingOlder = false,
        )
    }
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

/**
 * Hands out request tickets and tells whether a ticket is still the newest.
 *
 * A refresh and a scrollback page can overlap, and the slower answer can land
 * last. Applying it would show a window that is older than what is on screen.
 */
class RequestGate {
    private var latest = 0L
    fun start(): Long = ++latest
    fun isCurrent(ticket: Long): Boolean = ticket == latest
}

/** A history row's branch seq, when the page carries one. */
internal fun JsonObject.seq(): Long? =
    (this["seq"] as? JsonPrimitive)?.contentOrNull?.toLongOrNull()

/** Drops the loading flag after a stale older-page answer is ignored. */
private val ChatTimelineState.timelineLoadingOlder: ChatTimelineState
    get() = copy(loadingOlder = false)
