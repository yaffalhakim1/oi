package dev.oi.android.ui.chat

import dev.oi.android.data.chat.ChatEntry
import dev.oi.android.data.chat.MessageMapper
import dev.oi.android.data.chat.TimelineReducer
import dev.oi.android.data.chat.ToolStatus
import dev.oi.android.data.remote.EventStream
import dev.oi.android.data.remote.dto.StreamEventDto
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.contentOrNull

/**
 * The events that write to the timeline: text, reasoning and tool calls.
 *
 * These all reduce to one of the pure transformations in `TimelineReducer`, so
 * each one is a single reducer call plus the state copy around it.
 */
class ChatTimelineEvents(private val events: EventStream) {

    fun textDelta(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val payload = events.textDelta(event) ?: return ChatEventOutcome(state)
        val entries = TimelineReducer.appendText(
            state.timeline.entries, payload.assistantMessageID, payload.ordinal, payload.delta,
        )
        // The live delta already carries the text. Polling and the turn-end
        // refresh reconcile anything the stream dropped; fetching 200 messages
        // after every delta flooded slow tunnel connections.
        return ChatEventOutcome(state.withEntries(entries, running = true))
    }

    fun textEnded(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val payload = events.textEnded(event) ?: return ChatEventOutcome(state)
        val entries = TimelineReducer.finishText(
            state.timeline.entries, payload.assistantMessageID, payload.ordinal, payload.text,
        )
        return ChatEventOutcome(state.withEntries(entries))
    }

    fun reasoningDelta(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val payload = events.textDelta(event) ?: return ChatEventOutcome(state)
        val entries = TimelineReducer.appendReasoning(
            state.timeline.entries, payload.assistantMessageID, payload.ordinal, payload.delta,
        )
        return ChatEventOutcome(state.withEntries(entries))
    }

    fun reasoningEnded(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val payload = events.textEnded(event) ?: return ChatEventOutcome(state)
        val entries = TimelineReducer.finishReasoning(
            state.timeline.entries, payload.assistantMessageID, payload.ordinal, payload.text,
        )
        return ChatEventOutcome(state.withEntries(entries))
    }

    fun toolStarted(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val payload = events.toolPayload(event) ?: return ChatEventOutcome(state)
        val entries = TimelineReducer.startToolAny(
            state.timeline.entries, payload.id, payload.name, MessageMapper.flattenInput(payload.input),
        )
        return ChatEventOutcome(state.withEntries(entries))
    }

    fun toolCalled(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val payload = events.toolPayload(event) ?: return ChatEventOutcome(state)
        val entries = TimelineReducer.updateToolAny(
            state.timeline.entries,
            payload.id,
            status = ToolStatus.Running,
            input = MessageMapper.flattenInput(payload.input),
        )
        return ChatEventOutcome(state.withEntries(entries))
    }

    fun toolSucceeded(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val payload = events.toolPayload(event) ?: return ChatEventOutcome(state)
        val entries = TimelineReducer.updateToolAny(
            state.timeline.entries,
            payload.id,
            status = ToolStatus.Completed,
            output = payload.content?.let(::joinContent),
        )
        return ChatEventOutcome(state.withEntries(entries))
    }

    fun toolFailed(state: ChatUiState, event: StreamEventDto): ChatEventOutcome {
        val payload = events.toolPayload(event) ?: return ChatEventOutcome(state)
        val entries = TimelineReducer.updateToolAny(
            state.timeline.entries,
            payload.id,
            status = ToolStatus.Failed,
            error = payload.error?.let { element ->
                (element as? kotlinx.serialization.json.JsonPrimitive)?.contentOrNull ?: element.toString()
            }?.take(2000),
        )
        return ChatEventOutcome(state.withEntries(entries))
    }

    private fun joinContent(content: List<JsonElement>): String? =
        MessageMapper.flattenContent(JsonArray(content))
}

/** Replaces the timeline's entries, optionally marking the turn as running. */
internal fun ChatUiState.withEntries(
    entries: List<ChatEntry>,
    running: Boolean = timeline.isRunning,
): ChatUiState = copy(timeline = timeline.copy(entries = entries, isRunning = running))
