package dev.oi.android.ui.chat

import android.content.Context
import android.net.Uri
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import dev.oi.android.data.chat.AppliedMention
import dev.oi.android.data.chat.AttachmentPayload
import dev.oi.android.data.chat.ChatEntry
import dev.oi.android.data.chat.ChatOutbox
import dev.oi.android.data.chat.ChatSync
import dev.oi.android.data.chat.FileOutboxStore
import dev.oi.android.data.chat.MemoryOutboxStore
import dev.oi.android.data.chat.Commands
import dev.oi.android.data.chat.DELIVERY_QUEUE
import dev.oi.android.data.chat.MentionSpan
import dev.oi.android.data.chat.MentionTrigger
import dev.oi.android.data.chat.MentionedFile
import dev.oi.android.data.chat.MentionedSkill
import dev.oi.android.data.chat.Mentions
import dev.oi.android.data.chat.MessageMapper
import dev.oi.android.data.chat.SyncOutcome
import dev.oi.android.data.chat.TranscriptCache
import dev.oi.android.data.chat.TranscriptCacheWriter
import dev.oi.android.data.chat.QueuedPrompt
import dev.oi.android.data.chat.TimelineReducer
import dev.oi.android.data.settings.SettingsStore
import dev.oi.android.core.net.AlwaysOnlinePath
import dev.oi.android.core.net.ConnectionWatcher
import dev.oi.android.data.remote.ArtifactsApi
import dev.oi.android.data.remote.EventStream
import dev.oi.android.data.remote.OpenCodeApi
import dev.oi.android.data.remote.StreamSignal
import dev.oi.android.data.remote.archiveSession
import dev.oi.android.data.remote.compact
import dev.oi.android.data.remote.dismissQuestion
import dev.oi.android.data.remote.forkSession
import dev.oi.android.data.remote.jobs
import dev.oi.android.data.remote.moveSession
import dev.oi.android.data.remote.renameSession
import dev.oi.android.data.remote.dto.FileEntryDto
import dev.oi.android.data.remote.dto.FormDto
import dev.oi.android.data.remote.dto.FormValueDto
import dev.oi.android.data.remote.dto.PermissionDecision
import dev.oi.android.data.remote.dto.PermissionRequestDto
import dev.oi.android.data.remote.dto.PromptFileDto
import dev.oi.android.data.remote.dto.SkillDto
import dev.oi.android.data.remote.dto.StreamEventDto
import dev.oi.android.ui.StreamHub
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * How long the file search waits for the user to stop typing.
 *
 * Long enough that a path is typed in one go, short enough that the list
 * keeps up with the typing.
 */
private const val MENTION_DEBOUNCE_MS = 220L

/** How long a live stream stays open after the app leaves the screen. */
private const val BACKGROUND_HOLD_MS = 30_000L

/** How long the event resync waits to fold a burst of events into one fetch. */
private const val RESYNC_DELAY_MS = 900L

/**
 * The chat screen's state holder.
 *
 * The work is split across a few collaborators so this file stays about
 * orchestration: [ChatEventHandler] maps stream events onto the state,
 * [ChatAttachmentReader] deals with files, and the pure transformations live
 * in `TimelineReducer`.
 */
class ChatViewModel(
    private val sessionID: String,
    private val api: OpenCodeApi,
    private val artifactsApi: ArtifactsApi,
    private val events: EventStream,
    private val sessionTitle: String?,
    private val sessionAgent: String? = null,
    private val sessionModelKey: String? = null,
    /** The project's directory on the server, so files can be mentioned. */
    private val sessionDirectory: String? = null,
    appContext: Context? = null,
    private val hub: StreamHub? = null,
    private val settings: SettingsStore? = null,
    private val onUnauthorized: () -> Unit = {},
) : ViewModel() {

    private val path = hub?.path ?: AlwaysOnlinePath
    private val cache = appContext?.let { TranscriptCache(File(it.filesDir, "transcript_cache")) }
    private var pauseJob: Job? = null
    private val connection = ConnectionWatcher(
        scope = viewModelScope,
        onChange = { status -> _state.update { it.copy(connection = status) } },
    )

    private val outbox = ChatOutbox(
        sessionID,
        appContext?.filesDir?.let { FileOutboxStore(File(it, "outbox")) } ?: MemoryOutboxStore(),
    )

    private val _state = MutableStateFlow(
        ChatUiState(
            timeline = ChatTimelineState(title = sessionTitle.orEmpty()),
            outbox = outbox.all(),
        )
    )
    val state: StateFlow<ChatUiState> = _state.asStateFlow()

    /** Debounces the file search; every keystroke would be a round trip. */
    private var mentionJob: Job? = null

    /** Debounces the event-driven resync into one fetch. */
    private var resyncJob: Job? = null

    private val handler = ChatEventHandler(events, sessionID)
    private val attachments = ChatAttachmentReader(appContext)
    private val selectionController = ChatSelectionController(sessionID, api, sessionAgent, sessionModelKey)
    private val history = ChatHistory(sessionID, api)

    /** Writes transcript pages sequentially on IO, so no write lands out of order. */
    private val cacheWriter = cache?.let { TranscriptCacheWriter(it, api.httpBaseUrl, sessionID) }

    /** Serializes newest-window fetches; each page folds into the state current at landing. */
    private val sync = ChatSync {
        val window = history.newest()
        cacheWriter?.offer(window.page.messages, window.page.olderCursor)
        _state.update { current ->
            current.copy(timeline = current.timeline.withNewest(window), error = null)
        }
    }

    private val poller = ChatPoller(
        poll = {
            val outcome = sync.sync()
            if (outcome != SyncOutcome.Failed && (_state.value.timeline.isRunning || _state.value.subagents.isNotEmpty())) refreshSubagents()
            outcome != SyncOutcome.Failed
        },
        isOnline = path::isOnline,
        awaitOnline = path::awaitOnline,
    )
    private val blocking = ChatBlockingWatcher(sessionID, api)
    private val sender = ChatPromptSender(sessionID, api, attachments)
    private val mentions = ChatMentions(api, sessionDirectory)
    private val inbox = ChatInbox(sessionID, api)
    private val artifactLoader = ChatArtifacts(sessionID, artifactsApi)
    private val subagentsLoader = ChatSubagents(sessionID, api)
    private var subagentsJob: Job? = null
    private val sendCoordinator = ChatSendCoordinator(
        sessionID = sessionID,
        api = api,
        sender = sender,
        attachments = attachments,
        mentions = mentions,
        scope = viewModelScope,
        state = _state,
        onRefreshInbox = ::refreshInbox,
        onNudge = poller::nudge,
        onRefresh = ::refresh,
        outbox = outbox,
        onOutboxChanged = { _state.update { it.copy(outbox = outbox.all()) } },
    )
    private val stream = ChatStreamConnection(
        events = events,
        scope = viewModelScope,
        onEvent = ::handleEvent,
        onConnectionChanged = ::onStreamConnection,
        onReconnect = ::syncAll,
        onUnauthorized = onUnauthorized,
        onExpired = { hub?.clearCursor(sessionID) },
        path = path,
        canRetry = { hub?.isForeground ?: true },
    )

    init {
        seedFromCache()
        settings?.let { store ->
            viewModelScope.launch {
                store.showTokenUsage.collect { show ->
                    _state.update { it.copy(showTokenUsage = show) }
                }
            }
        }
        loadCatalog()
        refreshBlockingOnce()
        refreshInbox()
        refreshArtifacts()
        refreshSubagents()
    }

    /**
     * Starts live updates while the chat screen is on screen.
     *
     * The view model lives in the activity store, so leaving the chat does not
     * clear it. Stopping the stream and the poller in [pause] prevents one
     * hidden chat per visited session from holding a connection open.
     */
    fun resume() {
        pauseJob?.cancel()
        pauseJob = null
        seedCursor()
        syncAll()
        stream.restart()
        startPolling()
        if (_state.value.timeline.isRunning) watchBlocking()
    }

    /**
     * Refreshes every server-owned part of the screen.
     *
     * Called when the screen returns to the foreground and when the stream
     * reconnects. A stream that was down may have missed a turn end, a queued
     * prompt, a permission or a question, so one refresh has to cover all of
     * them, not just the messages.
     */
    private fun syncAll() {
        refresh()
        refreshBlockingOnce()
        refreshInbox()
        refreshArtifacts()
    }

    /**
     * Holds live updates for a short while after the app leaves the screen.
     *
     * A quick app switch returns to a live stream with nothing to rebuild.
     * Coming back sooner cancels the stop; staying away stops the work.
     */
    fun pause() {
        // Flush the transcript cache now: the next open may come long after the
        // hold below has stopped the stream.
        cacheWriter?.flush()
        pauseJob?.cancel()
        pauseJob = viewModelScope.launch {
            delay(BACKGROUND_HOLD_MS)
            stopLive()
        }
    }

    private fun stopLive() {
        stream.stop()
        poller.stop()
        resyncJob?.cancel()
        blocking.stop()
        mentionJob?.cancel()
        subagentsJob?.cancel()
    }

    private fun onStreamConnection(connected: Boolean) {
        if (connected) connection.connected() else connection.lost(noNetwork = !path.isOnline())
    }

    /** Shows the last saved window at once, so a reopen never flashes a spinner. */
    private fun seedFromCache() {
        val store = cache ?: return
        val cached = store.load(api.httpBaseUrl, sessionID) ?: return
        val entries = cached.messages.mapNotNull(MessageMapper::toEntry).asReversed()
        if (entries.isEmpty()) return
        _state.update {
            it.copy(
                timeline = it.timeline.copy(
                    entries = entries,
                    isLoading = false,
                    olderCursor = cached.olderCursor ?: it.timeline.olderCursor,
                ),
            )
        }
    }

    // ---- composer ----------------------------------------------------------

    fun onDraftChange(value: String) {
        _state.update { it.copy(composer = it.composer.copy(draft = value)) }
    }

    fun jumpToBottom() {
        _state.update { it.copy(timeline = it.timeline.copy(scrollRequest = it.timeline.scrollRequest + 1)) }
    }

    fun dismissError() {
        _state.update { it.copy(error = null) }
    }

    fun toggleReasoning(messageID: String, ordinal: Int) {
        _state.update {
            val entries = TimelineReducer.toggleReasoning(it.timeline.entries, messageID, ordinal)
            it.copy(timeline = it.timeline.copy(entries = entries))
        }
    }

    // ---- mentions ----------------------------------------------------------

    /**
     * The draft changed, and the caret with it.
     *
     * The caret matters: a mention is placed where it was typed, and the
     * server is told which characters of the prompt it covers.
     */
    fun onDraftChange(text: String, caret: Int) {
        _state.update { it.copy(composer = it.composer.copy(draft = text, caret = caret)) }
        updateMention(text, caret)
    }

    /**
     * Opens or closes the mention list, and fetches what it should show.
     */
    private fun updateMention(text: String, caret: Int) {
        val trigger = Mentions.detect(text, caret)
        _state.update { it.copy(mention = it.mention.copy(trigger = trigger)) }
        mentionJob?.cancel()
        if (trigger == null) {
            _state.update {
                it.copy(mention = it.mention.copy(suggestions = emptyList(), loading = false))
            }
            return
        }
        // Debounced: every keystroke would otherwise be a round trip to the
        // server, and the answer is the same for most of them.
        mentionJob = viewModelScope.launch {
            delay(MENTION_DEBOUNCE_MS)
            _state.update { it.copy(mention = it.mention.copy(loading = true)) }
            val suggestions = mentions.suggest(trigger)
            // The user kept typing while the search was in flight, so the
            // answer is for a query they have already moved past.
            if (_state.value.mention.trigger?.query != trigger.query) return@launch
            _state.update {
                it.copy(mention = it.mention.copy(suggestions = suggestions, loading = false))
            }
        }
    }

    /** Puts the chosen mention into the prompt. */
    fun mentionPicked(suggestion: MentionSuggestion) {
        val current = _state.value
        val trigger = current.mention.trigger ?: return
        when (suggestion) {
            is MentionSuggestion.File -> {
                val text = "${Mentions.FILE_MARKER}${suggestion.entry.path}"
                val applied = Mentions.apply(current.composer.draft, trigger, text)
                val file = MentionedFile(
                    path = Mentions.absolutePath(sessionDirectory.orEmpty(), suggestion.entry.path),
                    relativePath = suggestion.entry.path,
                    span = MentionSpan(applied.start, applied.end, text),
                )
                _state.update { it.withMention(applied, file = file, skill = null) }
            }

            is MentionSuggestion.Entry -> {
                if (Commands.isCommand(suggestion.entry)) {
                    // A command is not an attachment: it is the message. So
                    // choosing one closes the list and starts the line with
                    // the command, leaving the arguments to be typed.
                    val applied = Commands.insertion(suggestion.entry.name)
                    _state.update { it.withPendingCommand(applied) }
                } else {
                    attachSkill(current, trigger, suggestion.entry.name, suggestion.entry.id)
                }
            }

            is MentionSuggestion.Skill ->
                attachSkill(current, trigger, suggestion.skill.name, suggestion.skill.id)
        }
    }

    /** The project's folder on the server, for file reads and mentions. */
    val directory: String? get() = sessionDirectory

    /**
     * Removes one mentioned file from the draft and its chip from the row.
     *
     * The server matches mentions by span in the text it receives, so the draft
     * text and every later span move together.
     */
    fun removeMention(file: MentionedFile) {
        _state.update { it.withRemovedMention(file) }
    }

    /** Puts a skill into the prompt as a mention the server attaches. */
    private fun attachSkill(
        current: ChatUiState,
        trigger: MentionTrigger,
        name: String,
        id: String,
    ) {
        val text = "${Mentions.SKILL_MARKER}$name"
        val applied = Mentions.apply(current.composer.draft, trigger, text)
        val skill = MentionedSkill(
            id = id,
            name = name,
            span = MentionSpan(applied.start, applied.end, text),
        )
        _state.update { it.withMention(applied, file = null, skill = skill) }
    }

    // ---- catalog and selection ---------------------------------------------

    private fun loadCatalog() {
        viewModelScope.launch {
            try {
                val (catalog, picked) = selectionController.load()
                _state.update {
                    it.copy(
                        composer = it.composer.copy(
                            catalog = catalog,
                            selection = picked,
                            selectionLoading = false,
                        )
                    )
                }
            } catch (e: Exception) {
                _state.update { it.copy(composer = it.composer.copy(selectionLoading = false)) }
            }
        }
    }

    fun selectAgent(agentID: String) {
        _state.update { it.withSelection(it.composer.selection.copy(agentID = agentID)) }
        viewModelScope.launch {
            runCatching { selectionController.switchAgent(agentID) }
                .onFailure { reportSelectionFailure(it, "agent") }
        }
    }

    fun selectModel(modelKey: String) {
        val catalog = _state.value.composer.catalog
        val model = catalog.model(modelKey) ?: return
        val variant = catalog.defaultEffort(modelKey)
        _state.update {
            it.withSelection(it.composer.selection.copy(modelKey = modelKey, variant = variant))
        }
        pushModel(model.providerID, model.modelID, variant)
    }

    fun selectEffort(variant: String) {
        val current = _state.value
        val model = current.composer.catalog.model(current.composer.selection.modelKey) ?: return
        _state.update { it.withSelection(it.composer.selection.copy(variant = variant)) }
        pushModel(model.providerID, model.modelID, variant)
    }

    private fun pushModel(providerID: String, modelID: String, variant: String?) {
        viewModelScope.launch {
            runCatching { selectionController.switchModel(providerID, modelID, variant) }
                .onFailure { reportSelectionFailure(it, "model") }
        }
    }

    private fun reportSelectionFailure(error: Throwable, what: String) {
        _state.update {
            it.copy(error = error.message ?: "Could not switch the $what.")
        }
    }

    // ---- attachments --------------------------------------------------------

    /**
     * Resolves a picked document into a pending attachment.
     *
     * A file the provider says is over the cap is refused here, while the user
     * can still pick another one. A file whose size the provider never
     * reported is accepted and checked again when it is read.
     */
    fun attach(uri: Uri) {
        viewModelScope.launch {
            val resolved = attachments.describe(uri)
            if (resolved == null) {
                _state.update { it.copy(error = "Could not read that file.") }
                return@launch
            }
            _state.update { current ->
                when {
                    resolved.isTooLarge -> current.copy(
                        error = "${resolved.name} is larger than ${PendingAttachment.LIMIT_LABEL}."
                    )

                    current.composer.attachments.any { it.uri == uri } -> current
                    else -> current.copy(
                        composer = current.composer.copy(
                            attachments = current.composer.attachments + resolved
                        ),
                        error = null,
                    )
                }
            }
        }
    }

    fun detach(attachment: PendingAttachment) {
        _state.update { current ->
            val remaining = current.composer.attachments.filterNot { it.uri == attachment.uri }
            current.withAttachments(remaining)
        }
    }

    // ---- sending ------------------------------------------------------------

    fun send() {
        sendCoordinator.send()
    }

    fun retryOutbox(id: String) = sendCoordinator.retry(id)

    fun editOutbox(id: String, text: String) = sendCoordinator.edit(id, text)

    fun deleteOutbox(id: String) = sendCoordinator.delete(id)

    /** Resumes the stream from the last durable event this device applied. */
    private fun seedCursor() {
        val saved = hub?.cursor(sessionID).orEmpty()
        if (saved.isNotBlank()) events.setAfter(saved)
    }

    /** How the next prompt is delivered while a turn is running. */
    fun setDelivery(delivery: String) {
        _state.update { it.copy(composer = it.composer.copy(delivery = delivery)) }
    }

    /**
     * The prompts waiting in the inbox.
     *
     * They are the user's own messages: shown as messages so they can be read,
     * withdrawn, or pushed into the running turn.
     */
    private fun refreshInbox() {
        viewModelScope.launch {
            runCatching { inbox.list() }
                .onSuccess { prompts -> _state.update { inbox.inState(it, prompts) } }
        }
    }

    /** Withdraws a queued prompt before the server delivers it. */
    fun cancelQueued(prompt: QueuedPrompt) {
        _state.update { inbox.remove(prompt, it) }
        viewModelScope.launch {
            runCatching { inbox.cancel(prompt) }
                .onFailure { e ->
                    _state.update { inbox.restore(prompt, it).copy(error = e.message ?: "Could not withdraw that message.") }
                }
        }
    }

    /** Sends a queued prompt into the running turn. */
    fun steerQueued(prompt: QueuedPrompt) {
        viewModelScope.launch {
            runCatching { inbox.steerIn(prompt, _state.value) }
                .onSuccess { updated -> _state.value = updated }
                .onFailure { e -> _state.update { it.copy(error = e.message ?: "Could not steer that message.") } }
        }
    }

    fun stop() {
        viewModelScope.launch {
            runCatching { api.interrupt(sessionID) }
                .onFailure { e ->
                    _state.update { it.copy(error = e.message ?: "Could not interrupt the agent.") }
                }
        }
    }

    // ---- what the agent is blocked on ---------------------------------------

    /**
     * Answers a pending question and clears it locally.
     */
    fun answerForm(form: FormDto, answer: Map<String, FormValueDto>) {
        viewModelScope.launch {
            try {
                blocking.answer(form, answer)
                _state.update { it.copy(blocking = it.blocking.withoutForm(form.id)) }
                // Answering unblocks the turn, which may immediately raise the
                // next question, so keep watching.
                watchBlocking()
            } catch (e: Exception) {
                _state.update { it.copy(error = e.message ?: "Could not send that answer.") }
            }
        }
    }

    /**
     * Answers a permission request and clears it locally.
     */
    fun answerPermission(request: PermissionRequestDto, decision: PermissionDecision) {
        viewModelScope.launch {
            try {
                blocking.answer(request, decision)
                _state.update { it.copy(blocking = it.blocking.withoutPermission(request.id)) }
            } catch (e: Exception) {
                _state.update { it.copy(error = e.message ?: "Could not send that decision.") }
            }
        }
    }

    /**
     * Watches for a question or a permission while a turn is running.
     *
     * The watcher goes up with the turn, not only when a request arrives, so
     * a request that the feed dropped is still found.
     */
    private fun watchBlocking() {
        blocking.watch(
            scope = viewModelScope,
            isTurnRunning = { _state.value.timeline.isRunning },
            onChange = { polled -> _state.update { it.copy(blocking = polled) } },
        )
    }

    // ---- history -------------------------------------------------------------

    /**
     * One check on open, so a question or a permission raised while the app was
     * closed is visible without waiting for the stream or the watcher.
     */
    private fun refreshBlockingOnce() {
        viewModelScope.launch {
            runCatching { blocking.pollOnce() }
                .onSuccess { polled -> _state.update { it.copy(blocking = polled) } }
        }
    }

    private fun startPolling() {
        poller.start(scope = viewModelScope, running = { _state.value.timeline.isRunning })
    }

    /**
     * Pulls the projected history while a turn is still running.
     *
     * Debounced because a burst of events arrives in a few milliseconds and the
     * coordinator folds the burst into one fetch.
     */
    private fun scheduleResync() {
        if (resyncJob?.isActive == true) return
        resyncJob = viewModelScope.launch {
            delay(RESYNC_DELAY_MS)
            sync.sync(::onSyncError)
        }
    }

    private fun onSyncError(error: Throwable) {
        _state.update {
            it.copy(
                timeline = it.timeline.copy(isLoading = false),
                error = error.message ?: "Could not load messages.",
            )
        }
    }

    /** Reloads the background shell jobs for the chip row. */
    private fun refreshJobs() {
        viewModelScope.launch {
            runCatching { api.jobs(sessionID) }
                .onSuccess { list -> _state.update { it.copy(jobs = list) } }
        }
    }

    fun renameSession(title: String) {
        if (title.isBlank()) return
        viewModelScope.launch {
            runCatching { api.renameSession(sessionID, title.trim()) }
                .onSuccess { _state.update { it.copy(timeline = it.timeline.copy(title = title.trim())) } }
                .onFailure { _state.update { it.copy(error = it.error ?: "Could not rename the session.") } }
        }
    }

    fun moveSession(cwd: String) {
        if (cwd.isBlank()) return
        viewModelScope.launch {
            runCatching { api.moveSession(sessionID, cwd.trim()) }
                .onFailure { _state.update { it.copy(error = "Could not move the session.") } }
        }
    }

    fun compactSession() {
        viewModelScope.launch {
            runCatching { api.compact(sessionID) }
                .onSuccess { poller.nudge() }
                .onFailure { _state.update { it.copy(error = "Could not compact the session.") } }
        }
    }

    fun forkSession() {
        viewModelScope.launch {
            runCatching { api.forkSession(sessionID) }
                .onSuccess { id ->
                    if (id.isNotBlank()) _state.update { it.copy(error = "Forked to $id") }
                }
                .onFailure { _state.update { it.copy(error = "Could not fork the session.") } }
        }
    }

    fun dismissForm(form: FormDto, message: String? = null) {
        viewModelScope.launch {
            runCatching { api.dismissQuestion(sessionID, form.id, message) }
                .onSuccess { _state.update { it.copy(blocking = it.blocking.withoutForm(form.id)) } }
                .onFailure { _state.update { it.copy(error = "Could not dismiss the question.") } }
        }
    }

    /** Reloads the active child agents for the chip row. */
    fun refreshSubagents() {
        // Skip while one load is in flight: the poller nudges this every two
        // seconds, and cancelling a slow tunnel request would starve the chips.
        if (subagentsJob?.isActive == true) return
        subagentsJob = viewModelScope.launch {
            runCatching { subagentsLoader.load() }
                .onSuccess { active -> _state.update { it.copy(subagents = active) } }
        }
    }

    /**
     * Reloads the newest window of history.
     */
    fun refresh() {
        refreshSubagents()
        refreshJobs()
        sync.request(viewModelScope, ::onSyncError)
    }

    /**
     * Prepends the next older page, so scrolling up reaches the start of a long
     * conversation instead of stopping at the newest 200 messages.
     */
    fun loadOlder() {
        val cursor = _state.value.timeline.olderCursor ?: return
        if (_state.value.timeline.loadingOlder) return
        _state.update { it.copy(timeline = it.timeline.copy(loadingOlder = true)) }

        viewModelScope.launch {
            runCatching { history.older(cursor) }
                .onSuccess { page ->
                    // Fold into the latest entries, so a refresh that landed
                    // while the page was in flight keeps its newer rows.
                    _state.update { current ->
                        current.copy(timeline = current.timeline.withOlder(page, cursor))
                    }
                }
                .onFailure { e ->
                    // A failed page has to say so. Swallowing it left the list
                    // simply stopping at a page boundary, which reads as the
                    // end of the conversation rather than as an error.
                    _state.update {
                        it.copy(
                            timeline = it.timeline.copy(loadingOlder = false),
                            error = e.message ?: "Could not load older messages.",
                        )
                    }
                }
        }
    }

    // ---- artifacts ----------------------------------------------------------

    /** Reloads the session's artifacts and the pending review count. */
    fun refreshArtifacts() {
        viewModelScope.launch {
            _state.update { it.copy(artifacts = it.artifacts.copy(loading = true, error = null)) }
            try {
                val snapshot = artifactLoader.load()
                _state.update {
                    it.copy(
                        artifacts = it.artifacts.copy(
                            items = snapshot.items,
                            pendingReviewCount = snapshot.pendingReviewCount,
                            loading = false,
                            error = null,
                        )
                    )
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _state.update {
                    it.copy(
                        artifacts = it.artifacts.copy(
                            loading = false,
                            error = e.message ?: "Could not load artifacts.",
                        )
                    )
                }
            }
        }
    }

    fun dismissArtifactError() {
        _state.update { it.copy(artifacts = it.artifacts.copy(error = null)) }
    }

    /** Reloads messages, busy state and artifacts after a review resumes the session. */
    fun refreshAfterArtifactReview() {
        refresh()
        refreshArtifacts()
        poller.nudge()
    }

    // ---- the event stream -----------------------------------------------------

    private fun handleEvent(event: StreamEventDto) {
        val outcome = handler.apply(_state.value, event)
        _state.value = outcome.state
        outcome.effects.forEach { effect ->
            when (effect) {
                ChatEventEffect.Resync -> scheduleResync()
                ChatEventEffect.Refresh -> refresh()
                ChatEventEffect.WatchBlocking -> watchBlocking()
                ChatEventEffect.RefreshInbox -> refreshInbox()
                ChatEventEffect.RefreshArtifacts -> refreshArtifacts()
                ChatEventEffect.RefreshSubagents -> refreshSubagents()
            }
        }
    }

    fun reconnect() {
        connection.retrying()
        stream.restart()
        syncAll()
    }

    override fun onCleared() {
        pauseJob?.cancel()
        cacheWriter?.close()
        stopLive()
        super.onCleared()
    }
}