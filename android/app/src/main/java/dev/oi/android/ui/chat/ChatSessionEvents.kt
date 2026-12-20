package dev.oi.android.ui.chat

import dev.oi.android.data.chat.ChatEntry
import dev.oi.android.data.chat.TimelineReducer
import dev.oi.android.data.remote.EventStream
import dev.oi.android.data.remote.dto.StreamEventDto
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive

/**
 * The events that change flags rather than the timeline: the turn's lifecycle,
 * the agent and model in use, the queued prompt counter, and the two things
 * the agent can be blocked on.
 */
class ChatSessionEvents(private val events: EventStream) {

    /**
     * Switching agent is echoed back so the composer stays in sync when the
     * change came from another client.
     *
     * The event is `session.agent.selected`, and it carries the new agent on
     * `data.agent`.
     */
    fun agentSelected(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val agent = event.stringField("agent") ?: return ChatEventOutcome(state)
        val selection = state.composer.selection.copy(agentID = agent)
        return ChatEventOutcome(state.copy(composer = state.composer.copy(selection = selection)))
    }

    /**
     * The model event is `session.model.selected` and it nests the model as
     * `data.model: { id, providerID, variant? }`, not as flat fields.
     */
    fun modelSelected(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val model = (event.data as? JsonObject)?.get("model") as? JsonObject
            ?: return ChatEventOutcome(state)
        val providerID = model["providerID"]?.jsonPrimitive?.contentOrNull ?: return ChatEventOutcome(state)
        val modelID = model["id"]?.jsonPrimitive?.contentOrNull ?: return ChatEventOutcome(state)
        val variant = model["variant"]?.jsonPrimitive?.contentOrNull
        val selection = state.composer.selection.copy(
            modelKey = "$providerID/$modelID",
            variant = variant,
        )
        return ChatEventOutcome(state.copy(composer = state.composer.copy(selection = selection)))
    }

    /**
     * A model step finished.
     *
     * The live assistant row is keyed by the `m_` id from `part.delta`, while
     * the completed frame carries the transcript id. The text itself comes from
     * the refresh, so the row is only settled here.
     */
    fun messageCompleted(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val id = event.stringField("assistantMessageID") ?: return ChatEventOutcome(state)
        val data = event.data as? JsonObject ?: return ChatEventOutcome(state)
        val transcript = data["assistantMessageID"]?.jsonPrimitive?.contentOrNull.orEmpty()
        val entries = if (transcript.isBlank()) {
            state.timeline.entries
        } else {
            state.timeline.entries.map { entry ->
                if (entry is ChatEntry.Assistant && entry.id.startsWith("live-")) {
                    entry.copy(isStreaming = false)
                } else {
                    entry
                }
            }
        }
        val running = event.stringField("stop_reason")
        val settled = running.isNullOrBlank() || running == "tool_use" || running == "tool_calls"
        return ChatEventOutcome(
            state = state.copy(timeline = state.timeline.copy(entries = entries, isRunning = settled)),
        )
    }

    fun executionStarted(state: ChatUiState): ChatEventOutcome {
        val running = state.copy(timeline = state.timeline.copy(isRunning = true))
        return ChatEventOutcome(
            state = running,
            // The turn may have begun before this client connected, so the
            // deltas for its opening text were never seen. Pull the history
            // once now rather than waiting for the turn to finish.
            //
            // A turn that starts can also be a turn that blocks on a question
            // or a permission, so the watcher goes up with it.
            effects = setOf(ChatEventEffect.Resync, ChatEventEffect.WatchBlocking),
        )
    }

    fun executionEnded(state: ChatUiState): ChatEventOutcome {
        val settled = state.copy(
            timeline = state.timeline.copy(isRunning = false),
            blocking = ChatBlockingState(),
        )
        return ChatEventOutcome(
            state = settled,
            // Terminal events carry fields the live stream does not merge, so
            // settle the timeline from the projected history.
            effects = setOf(ChatEventEffect.Refresh),
        )
    }

    fun idle(state: ChatUiState): ChatEventOutcome =
        ChatEventOutcome(state.copy(timeline = state.timeline.copy(isRunning = false)))

    fun renamed(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val title = event.stringField("title") ?: return ChatEventOutcome(state)
        return ChatEventOutcome(state.copy(timeline = state.timeline.copy(title = title)))
    }

    /** Compaction adds a system notice; the transcript is the source for its text. */
    fun compaction(state: ChatUiState): ChatEventOutcome =
        ChatEventOutcome(state, effects = setOf(ChatEventEffect.Refresh))

    /**
     * A queued prompt was delivered or withdrawn.
     *
     * The list is re-read rather than decremented: the server decides what is
     * still waiting, and a counter would drift from it.
     */
    fun inboxChanged(state: ChatUiState): ChatEventOutcome =
        ChatEventOutcome(state, effects = setOf(ChatEventEffect.RefreshInbox))

    /**
     * A `question` tool raises a form and blocks the turn. The event carries
     * the whole form, so it can be rendered immediately — no fetch, and no
     * race with the form being created after the tool event.
     */
    fun formCreated(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val form = events.form(event) ?: return ChatEventOutcome(state)
        if (state.blocking.forms.any { it.id == form.id }) return ChatEventOutcome(state)
        val forms = state.blocking.forms + form
        return ChatEventOutcome(
            state = state.copy(blocking = state.blocking.copy(forms = forms)),
            // The turn is now blocked, so start watching: the feed drops
            // events, and a lost form leaves the session stuck.
            effects = setOf(ChatEventEffect.WatchBlocking),
        )
    }

    fun formSettled(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val id = events.formID(event) ?: return ChatEventOutcome(state)
        val forms = state.blocking.forms.filterNot { it.id == id }
        return ChatEventOutcome(state.copy(blocking = state.blocking.copy(forms = forms)))
    }

    /**
     * A permission request blocks the turn exactly like a question. The event
     * carries the whole request, so it renders immediately.
     */
    fun permissionAsked(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val request = events.permission(event) ?: return ChatEventOutcome(state)
        if (state.blocking.permissions.any { it.id == request.id }) return ChatEventOutcome(state)
        val permissions = state.blocking.permissions + request
        return ChatEventOutcome(
            state = state.copy(blocking = state.blocking.copy(permissions = permissions)),
            effects = setOf(ChatEventEffect.WatchBlocking),
        )
    }

    fun permissionSettled(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val id = events.permissionID(event) ?: return ChatEventOutcome(state)
        val permissions = state.blocking.permissions.filterNot { it.id == id }
        return ChatEventOutcome(state.copy(blocking = state.blocking.copy(permissions = permissions)))
    }

    /**
     * An artifact was created, updated, commented on, or reviewed.
     *
     * The frame only says that something changed. The revision bump lets the
     * artifacts screen refresh an open detail, and the effect reloads the list
     * and the pending review count from the server.
     */
    fun artifactUpdated(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val artifacts = state.artifacts.copy(revision = state.artifacts.revision + 1)
        val update = events.artifactUpdate(event)
        val entries = if (update != null && update.artifactID.isNotBlank()) {
            TimelineReducer.upsert(
                state.timeline.entries,
                ChatEntry.Artifact(
                    id = "artifact-${update.artifactID}",
                    artifactId = update.artifactID,
                    kind = update.kind,
                    title = update.title,
                    version = update.version,
                    status = update.status,
                    summary = update.summary,
                    createdAt = System.currentTimeMillis(),
                ),
            )
        } else {
            state.timeline.entries
        }
        return ChatEventOutcome(
            state = state.copy(
                artifacts = artifacts,
                timeline = state.timeline.copy(entries = entries),
            ),
            effects = setOf(ChatEventEffect.RefreshArtifacts),
        )
    }

    /** A child agent started, changed status or ended. */
    fun subagentActivity(state: ChatUiState): ChatEventOutcome =
        ChatEventOutcome(state, effects = setOf(ChatEventEffect.RefreshSubagents))
}
