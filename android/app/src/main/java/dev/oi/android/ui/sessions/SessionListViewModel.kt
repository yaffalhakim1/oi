package dev.oi.android.ui.sessions

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import dev.oi.android.core.net.AlwaysOnlinePath
import dev.oi.android.core.net.ConnectionStatus
import dev.oi.android.core.net.ConnectionWatcher
import dev.oi.android.core.net.OpenCodeException
import dev.oi.android.core.net.Retry
import dev.oi.android.data.remote.EventStream
import dev.oi.android.data.remote.OpenCodeApi
import dev.oi.android.data.remote.dto.ProjectDto
import dev.oi.android.data.remote.dto.SessionDto
import dev.oi.android.data.remote.dto.SessionPage
import dev.oi.android.data.sessions.SessionSnapshotStore
import dev.oi.android.data.settings.SettingsStore
import dev.oi.android.ui.StreamHub
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.withContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

data class SessionsUiState(
    val sessions: List<SessionDto> = emptyList(),
    val projects: List<ProjectDto> = emptyList(),
    /** Sessions the server reports as actively running, used by the Running filter. */
    val running: Set<String> = emptySet(),
    val isLoading: Boolean = true,
    val isRefreshing: Boolean = false,
    val error: String? = null,
    val creating: Boolean = false,
    val grouping: SessionGrouping = SessionGrouping.Updated,
    val filter: SessionFilter = SessionFilter.All,
    val query: String = "",
    /** Section titles the user has expanded past the first page. */
    val expandedSections: Set<String> = emptySet(),
    /** Cursor for the next older page of sessions, or null at the end. */
    val olderCursor: String? = null,
    /** True while the next older page is being fetched. */
    val loadingMore: Boolean = false,
    /** The connection banner state; Connected hides the banner. */
    val connection: ConnectionStatus = ConnectionStatus.Connected,
    /** Session ids the user pinned, in no particular order. */
    val pinned: Set<String> = emptySet(),
) {
    val isEmpty: Boolean get() = !isLoading && sessions.isEmpty() && error == null

    /** Sections after filtering and grouping. Empty when a filter hides everything. */
    fun sections(now: Long): List<SessionSection> =
        SessionListShaper.apply(sessions, grouping, filter, query, running, now, pinned)
}

/** The visible flags when a load starts. A quiet refresh changes none of them. */
internal fun SessionsUiState.beginningLoad(initial: Boolean, quiet: Boolean): SessionsUiState = when {
    quiet -> this
    initial && sessions.isEmpty() -> copy(isLoading = true, isRefreshing = false, error = null)
    else -> copy(isRefreshing = true, error = null)
}

/** The state after a page arrived. The rows replace the list and every flag clears. */
internal fun SessionsUiState.withPage(page: SessionPage): SessionsUiState = copy(
    sessions = page.sessions,
    olderCursor = page.olderCursor,
    isLoading = false,
    isRefreshing = false,
    error = null,
)

/** The state after a load failed. A cached list stays on screen. */
internal fun SessionsUiState.loadFailed(message: String): SessionsUiState = copy(
    isLoading = false,
    isRefreshing = false,
    error = if (sessions.isEmpty()) message else error,
)
class SessionListViewModel(
    private val api: OpenCodeApi,
    private val events: EventStream,
    private val settings: SettingsStore,
    private val hub: StreamHub? = null,
    private val snapshots: SessionSnapshotStore? = null,
    private val onUnauthorized: () -> Unit = {},
) : ViewModel() {

    private val _state = MutableStateFlow(SessionsUiState())
    val state: StateFlow<SessionsUiState> = _state.asStateFlow()

    private val path = hub?.path ?: AlwaysOnlinePath

    /** Debounces a reload asked for by the live feed. */
    private var reloadJob: Job? = null
    private var pauseJob: Job? = null

    /** Single-flight list load: one request at a time, one queued follow-up. */
    private var loading = false
    private var pendingLoad = false

    private val connection = ConnectionWatcher(
        scope = viewModelScope,
        onChange = { status -> _state.update { it.copy(connection = status) } },
    )

    private val feed = SessionListLiveFeed(
        events = events,
        scope = viewModelScope,
        onTurnChanged = ::onTurnChanged,
        onSessionChanged = ::scheduleReload,
        onConnectionChanged = ::onStreamConnection,
        onReconnect = ::refreshQuietly,
        onUnauthorized = onUnauthorized,
        path = path,
        canRetry = { hub?.isForeground ?: true },
    )

    init {
        if (seedFromSnapshot()) refreshQuietly() else requestLoad(initial = true)
        viewModelScope.launch {
            settings.pinnedSessions.collect { ids -> _state.update { it.copy(pinned = ids) } }
        }
    }

    /** Starts the live feed while the list screen is visible. */
    fun resume() {
        pauseJob?.cancel()
        pauseJob = null
        val saved = hub?.cursor("list").orEmpty()
        if (saved.isNotBlank()) events.setAfter(saved)
        feed.restart()
        // A quiet refresh keeps the shown rows still. The spinner is only for
        // a list that has nothing to show yet.
        if (!_state.value.isLoading) refreshQuietly()
    }

    /**
     * Holds the feed for a short while after the app leaves the screen.
     *
     * A quick app switch returns to a live feed; staying away stops it.
     */
    fun pause() {
        pauseJob?.cancel()
        pauseJob = viewModelScope.launch {
            delay(BACKGROUND_HOLD_MS)
            stopLive()
        }
    }

    /** The user tapped Try again: show retrying and reload at once. */
    fun retry() {
        connection.retrying()
        feed.restart()
        requestLoad()
    }

    /** Refreshes the list in place, with no spinner and no pull indicator. */
    fun refreshQuietly() {
        requestLoad(quiet = true)
    }

    private fun stopLive() {
        feed.stop()
        reloadJob?.cancel()
    }

    private fun onStreamConnection(connected: Boolean) {
        if (connected) connection.connected() else connection.lost(noNetwork = !path.isOnline())
    }

    /** Shows the last known list at once, so a reopen never flashes a spinner. */
    private fun seedFromSnapshot(): Boolean {
        val cached = snapshots?.load() ?: return false
        if (cached.sessions.isEmpty()) return false
        _state.update {
            it.copy(
                sessions = cached.sessions,
                olderCursor = cached.olderCursor,
                isLoading = false,
            )
        }
        return true
    }

    /**
     * A turn started or finished.
     *
     * The running set is patched in place rather than re-fetched: the event
     * says exactly what changed, and the list is what the user is watching.
     * A finished turn also changes the session's timestamp, which moves it in
     * the "Updated" grouping, so the list is re-read once the turn settles.
     */
    private fun onTurnChanged(sessionID: String, running: Boolean) {
        _state.update { current ->
            val next = if (running) current.running + sessionID else current.running - sessionID
            current.copy(running = next)
        }
        if (!running) scheduleReload()
    }

    /**
     * Reloads the list, coalescing a burst into one request.
     *
     * Creating a session emits several events in a row, and each one would
     * otherwise be a round trip for the same answer.
     */
    private fun scheduleReload() {
        if (reloadJob?.isActive == true) return
        reloadJob = viewModelScope.launch {
            delay(RELOAD_DEBOUNCE_MS)
            refreshQuietly()
        }
    }

    /** Pull to refresh and the retry action: both show a visible indicator. */
    fun load(initial: Boolean = false) {
        requestLoad(initial = initial)
    }

    private fun requestLoad(initial: Boolean = false, quiet: Boolean = false) {
        if (loading) {
            pendingLoad = true
            _state.update { it.beginningLoad(initial = initial, quiet = quiet) }
            return
        }
        loading = true
        _state.update { it.beginningLoad(initial = initial, quiet = quiet) }
        viewModelScope.launch {
            var page: SessionPage? = null
            var failure: String? = null
            try {
                // A phone changes networks, and a name that did not resolve a
                // moment ago usually resolves now. Retrying a read is free;
                // showing an error the user has to clear by hand is not.
                page = Retry.read { api.sessionPage() }
            } catch (e: CancellationException) {
                loading = false
                throw e
            } catch (e: OpenCodeException) {
                failure = e.message
            } catch (e: Exception) {
                failure = e.message
            }
            val loaded = page
            if (loaded != null) {
                withContext(Dispatchers.IO) { snapshots?.save(loaded.sessions, loaded.olderCursor) }
                _state.update { it.withPage(loaded) }
            } else {
                _state.update { it.loadFailed(failure ?: "Could not load sessions.") }
            }
            refreshRunning()
            loading = false
            if (pendingLoad) {
                pendingLoad = false
                requestLoad(quiet = true)
            }
        }
    }

    /**
     * Loads the next older page of sessions.
     *
     * The server caps a page, and the cursor walks towards older sessions. The
     * page is prepended to what is already loaded, so the list grows instead
     * of being replaced.
     */
    fun loadMore() {
        val cursor = _state.value.olderCursor ?: return
        if (_state.value.loadingMore) return
        _state.update { it.copy(loadingMore = true) }

        viewModelScope.launch {
            try {
                val page = api.sessionPage(cursor = cursor)
                _state.update { current ->
                    val existing = current.sessions.map { it.id }.toSet()
                    val merged = current.sessions + page.sessions.filterNot { it.id in existing }
                    current.copy(
                        sessions = merged,
                        olderCursor = page.olderCursor,
                        loadingMore = false,
                    )
                }
            } catch (e: Exception) {
                _state.update {
                    it.copy(
                        loadingMore = false,
                        error = e.message ?: "Could not load more sessions.",
                    )
                }
            }
        }
    }

    /**
     * `/api/session/active` answers with a map of the sessions this process is
     * currently draining, which is the only reliable "is it running" signal — a
     * session's own timestamps cannot distinguish idle from mid-turn.
     *
     * The live feed keeps this current once it is connected; this is the
     * starting point, and the reconciliation after a reconnect.
     */
    private fun refreshRunning() {
        viewModelScope.launch {
            runCatching { api.activeSessions() }
                .onSuccess { ids -> _state.update { it.copy(running = ids) } }
        }
    }

    override fun onCleared() {
        pauseJob?.cancel()
        stopLive()
        super.onCleared()
    }

    fun setGrouping(grouping: SessionGrouping) {
        _state.update { it.copy(grouping = grouping) }
    }

    fun setFilter(filter: SessionFilter) {
        _state.update { it.copy(filter = filter) }
    }

    fun setQuery(query: String) {
        _state.update { it.copy(query = query, expandedSections = emptySet()) }
    }

    /**
     * Pins or unpins one session.
     *
     * Applied to the screen first and written second, like the theme: a pin is a
     * local preference, so waiting for DataStore's commit would make the tap feel
     * dropped. The store then emits the same set back, which changes nothing.
     */
    fun togglePin(sessionID: String) {
        _state.update { current ->
            val next = if (sessionID in current.pinned) {
                current.pinned - sessionID
            } else {
                current.pinned + sessionID
            }
            current.copy(pinned = next, expandedSections = emptySet())
        }
        viewModelScope.launch { settings.togglePinned(sessionID) }
    }

    /** Reveals the rest of one section. */
    fun expandSection(title: String) {
        _state.update { it.copy(expandedSections = it.expandedSections + title) }
    }

    /** Loaded once, lazily, when the user opens the project picker. */
    fun loadProjects() {
        if (_state.value.projects.isNotEmpty()) return
        viewModelScope.launch {
            runCatching { api.projects() }
                .onSuccess { projects -> _state.update { it.copy(projects = projects) } }
        }
    }

    fun createSession(
        project: ProjectDto?,
        onCreated: (SessionDto) -> Unit,
    ) {
        if (_state.value.creating) return
        _state.update { it.copy(creating = true, error = null) }
        viewModelScope.launch {
            try {
                val session = api.createSession(title = null, directory = project?.canonical)
                _state.update { it.copy(creating = false) }
                onCreated(session)
            } catch (e: OpenCodeException) {
                _state.update { it.copy(creating = false, error = e.message) }
            } catch (e: Exception) {
                _state.update { it.copy(creating = false, error = e.message ?: "Could not create a session.") }
            }
        }
    }

    fun deleteSession(sessionID: String) {
        val previous = _state.value.sessions
        _state.update { it.copy(sessions = it.sessions.filterNot { s -> s.id == sessionID }) }
        viewModelScope.launch {
            try {
                api.deleteSession(sessionID)
            } catch (e: Exception) {
                _state.update { it.copy(sessions = previous, error = e.message ?: "Could not delete the session.") }
            }
        }
    }

    private companion object {
        /**
         * Long enough to fold the burst of events a single action emits into
         * one reload, short enough that the list still feels live.
         */
        const val RELOAD_DEBOUNCE_MS = 350L

        /** How long the live feed stays open after the app leaves the screen. */
        const val BACKGROUND_HOLD_MS = 30_000L
    }
}
