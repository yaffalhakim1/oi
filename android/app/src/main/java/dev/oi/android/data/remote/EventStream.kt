package dev.oi.android.data.remote


import dev.oi.android.core.net.HttpClientFactory
import dev.oi.android.core.net.ServerConnection
import dev.oi.android.core.net.ServerContact
import dev.oi.android.data.settings.CursorStore
import dev.oi.android.data.remote.dto.ArtifactUpdateDto
import dev.oi.android.data.remote.dto.FormDto
import dev.oi.android.data.remote.dto.PermissionRequestDto
import dev.oi.android.data.remote.dto.StreamEventDto
import dev.oi.android.data.remote.dto.TextDeltaPayload
import dev.oi.android.data.remote.dto.TextEndedPayload
import dev.oi.android.data.remote.dto.ToolEventPayload
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.channels.trySendBlocking
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.serialization.DeserializationStrategy
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.sse.EventSource
import okhttp3.sse.EventSourceListener
import okhttp3.sse.EventSources

/**
 * Live event feed from `GET /v1/events`.
 *
 * oi sends both live frames and durable replay frames as `data: {json}` lines.
 * The copied OpenCode UI expects named events with camelCase fields, so this
 * class translates each frame before handing it to the view models. The stream
 * filter is set when the event stream is opened for one session.
 */
class EventStream(
    private val connection: ServerConnection,
    private val sessionFilter: String? = null,
    private val json: Json = OpenCodeApi.defaultJson,
    private val cursorStore: CursorStore? = null,
) {

    private val client: OkHttpClient by lazy { HttpClientFactory.createStreaming(connection) }

    @Volatile
    private var after: String = ""

    /** Durable ids already applied, so a replay after reconnect is a no-op. */
    private val applied = object : LinkedHashSet<String>() {
        fun addBounded(id: String): Boolean {
            if (!add(id)) return false
            while (size > MAX_APPLIED_IDS) remove(iterator().next())
            return true
        }
    }

    fun setAfter(cursor: String) {
        after = cursor
        persist(cursor)
    }

    /** Forgets the resume cursor after the server reports it expired. */
    fun resetAfter() {
        after = ""
        applied.clear()
        sessionFilter?.takeIf { it.isNotBlank() }?.let { cursorStore?.clear(it) }
    }

    private fun persist(cursor: String) {
        val key = sessionFilter?.takeIf { it.isNotBlank() } ?: return
        if (cursor.isNotBlank()) cursorStore?.set(key, cursor)
    }

    fun subscribe(): Flow<StreamSignal> = callbackFlow {
        val url = "${connection.baseUrl}/v1/events".toHttpUrl().newBuilder().apply {
            if (!sessionFilter.isNullOrBlank()) {
                addQueryParameter("session", sessionFilter)
                if (after.isNotBlank()) addQueryParameter("after", after)
            }
        }.build()
        val request = Request.Builder()
            .url(url)
            .header("Accept", "text/event-stream")
            .header("Cache-Control", "no-cache")
            .apply { if (after.isNotBlank()) header("Last-Event-ID", after) }
            .build()

        val listener = object : EventSourceListener() {
            override fun onOpen(eventSource: EventSource, response: Response) {
                ServerContact.note()
                trySendBlocking(StreamSignal.Connected)
            }

            override fun onEvent(eventSource: EventSource, id: String?, type: String?, data: String) {
                ServerContact.note()
                val normalized = acceptFrame(data, id) ?: return
                when (normalized.type) {
                    "stream.overflow" -> trySendBlocking(StreamSignal.Overflow)
                    "stream.expired" -> trySendBlocking(StreamSignal.Expired)
                    else -> trySendBlocking(StreamSignal.Event(normalized))
                }
            }

            override fun onClosed(eventSource: EventSource) {
                trySendBlocking(StreamSignal.Disconnected("Stream closed by the server."))
                close()
            }

            override fun onFailure(eventSource: EventSource, t: Throwable?, response: Response?) {
                if (response?.code == 401) {
                    trySendBlocking(StreamSignal.Unauthorized)
                    close()
                    return
                }
                val reason = t?.message ?: response?.let { "HTTP ${it.code}" } ?: "Connection lost."
                trySendBlocking(StreamSignal.Disconnected(reason))
                close()
            }
        }

        val source = EventSources.createFactory(client).newEventSource(request, listener)
        awaitClose { source.cancel() }
    }

    fun textDelta(event: StreamEventDto): TextDeltaPayload? =
        decode(event, TextDeltaPayload.serializer())

    /** A `form.created` event carries the whole form. */
    fun form(event: StreamEventDto): FormDto? {
        val data = event.data as? JsonObject ?: return null
        val element = data["form"] ?: return null
        return runCatching { json.decodeFromJsonElement(FormDto.serializer(), element) }.getOrNull()
    }

    fun formID(event: StreamEventDto): String? {
        val data = event.data as? JsonObject ?: return null
        return data["formID"]?.jsonPrimitive?.contentOrNull
            ?: (data["form"] as? JsonObject)
                ?.get("id")?.jsonPrimitive?.contentOrNull
    }

    fun permission(event: StreamEventDto): PermissionRequestDto? {
        val data = event.data ?: return null
        return runCatching { json.decodeFromJsonElement(PermissionRequestDto.serializer(), data) }
            .getOrNull()
            ?.takeIf { it.id.isNotBlank() }
    }

    fun permissionID(event: StreamEventDto): String? {
        val data = event.data as? JsonObject ?: return null
        return data["requestID"]?.jsonPrimitive?.contentOrNull
            ?: data["id"]?.jsonPrimitive?.contentOrNull
    }

    fun textEnded(event: StreamEventDto): TextEndedPayload? =
        decode(event, TextEndedPayload.serializer())

    fun artifactUpdate(event: StreamEventDto): ArtifactUpdateDto? =
        decode(event, ArtifactUpdateDto.serializer())

    fun toolPayload(event: StreamEventDto): ToolEventPayload? =
        decode(event, ToolEventPayload.serializer())

    private fun parse(raw: String): JsonObject? = OiMapping.parse(raw)

    /**
     * Parses one SSE frame and remembers its durable cursor.
     *
     * Durable frames carry the log event id at the top level. The next
     * reconnect sends it as `after`, so the server replays from that point
     * instead of resending the whole session log. Live frames have no id and
     * must not move the cursor.
     */
    internal fun acceptFrame(raw: String, eventId: String? = null): StreamEventDto? {
        val frame = parse(raw) ?: return null
        val cursor = OiMapping.string(frame, "id").ifBlank { eventId.orEmpty() }
        if (cursor.isNotBlank()) {
            if (!applied.addBounded(cursor)) return null
            after = cursor
            persist(cursor)
        }
        return normalize(frame)
    }

    internal fun currentAfter(): String = after

    private fun <T> decode(event: StreamEventDto, serializer: DeserializationStrategy<T>): T? {
        val data = event.data ?: return null
        return runCatching { json.decodeFromJsonElement(serializer, data) }.getOrNull()
    }

    internal fun normalize(frame: JsonObject): StreamEventDto? {
        val type = OiMapping.string(frame, "type")
        val sessionID = OiMapping.string(frame, "session_id").ifBlank { OiMapping.string(frame, "root_session_id") }
        val data = frame["data"] as? JsonObject ?: JsonObject(emptyMap())
        return when (type) {
            "part.delta" -> {
                val part = OiMapping.string(data, "part")
                val messageID = "live-" + OiMapping.string(data, "message_id").ifBlank { sessionID }
                val mappedType = if (part == "reasoning") "session.reasoning.delta" else "session.text.delta"
                event(mappedType, buildJsonObject {
                    put("sessionID", sessionID)
                    put("assistantMessageID", messageID)
                    put("ordinal", 0)
                    put("delta", OiMapping.string(data, "text"))
                    put("chunk", OiMapping.long(data, "chunk").toInt())
                })
            }

            "tool.started" -> event("session.tool.input.started", buildJsonObject {
                put("sessionID", sessionID)
                put("assistantMessageID", "")
                put("id", OiMapping.string(data, "tool_id"))
                put("name", OiMapping.string(data, "name"))
                put("input", parseInput(data["input"]))
            })

            "tool.completed" -> {
                val failed = OiMapping.bool(data, "is_error")
                val output = OiMapping.string(data, "output")
                event(if (failed) "session.tool.failed" else "session.tool.success", buildJsonObject {
                    put("sessionID", sessionID)
                    put("assistantMessageID", "")
                    put("id", OiMapping.string(data, "tool_id"))
                    if (failed) {
                        put("error", output)
                    } else {
                        putJsonArray("content") {
                            add(buildJsonObject {
                                put("type", "text")
                                put("text", output)
                            })
                        }
                    }
                })
            }

            "session.busy" -> {
                val busy = OiMapping.bool(data, "busy")
                val stopReason = OiMapping.string(data, "stop_reason")
                val mappedType = if (busy) "session.execution.started" else stopReasonEvent(stopReason)
                event(mappedType, buildJsonObject {
                    put("sessionID", sessionID)
                    if (busy) {
                        put("run_id", OiMapping.string(data, "run_id"))
                        put("user_event_id", OiMapping.string(data, "user_event_id"))
                    } else {
                        put("stop_reason", stopReason)
                        (data["usage"] as? JsonObject)?.let { put("usage", it) }
                    }
                })
            }

            "message.completed" -> event("session.message.completed", buildJsonObject {
                put("sessionID", sessionID)
                put(
                    "assistantMessageID",
                    OiMapping.string(data, "transcript_id").ifBlank { OiMapping.string(data, "id") },
                )
                put("message_id", OiMapping.string(data, "message_id"))
                put("event_id", OiMapping.string(data, "event_id"))
                put("stop_reason", OiMapping.string(data, "stop_reason"))
            })

            "stream.overflow" -> event("stream.overflow", buildJsonObject { put("sessionID", sessionID) })

            "stream.expired" -> event("stream.expired", buildJsonObject { put("sessionID", sessionID) })

            "session.updated" -> event("session.renamed", buildJsonObject {
                put("sessionID", sessionID)
                put("title", OiMapping.string(data, "title"))
            })

            "inbox.updated" -> event("session.inbox.enqueued", buildJsonObject {
                put("sessionID", sessionID)
            })

            "artifact.updated" -> artifactEvent(sessionID, data)

            "subagent.activity" -> {
                val parent = OiMapping.string(data, "parent_session_id")
                val owner = parent.ifBlank { sessionID }.ifBlank { OiMapping.string(frame, "root_session_id") }
                event("session.subagent.activity", buildJsonObject {
                    put("sessionID", owner)
                    put("agent", OiMapping.string(data, "agent"))
                    put("text", OiMapping.string(data, "text"))
                    put("parentSessionID", parent)
                    put("toolID", OiMapping.string(data, "tool_id"))
                    put("depth", OiMapping.long(data, "depth").toInt())
                })
            }

            "notice" -> notice(frame, data, sessionID)

            "error" -> event("session.execution.failed", buildJsonObject {
                put("sessionID", sessionID)
            })

            // Compaction adds a system notice to the projected transcript.
            // The durable frame carries no text, so ask the chat to refresh.
            "compaction.completed" -> event("session.compaction", buildJsonObject {
                put("sessionID", sessionID)
            })

            else -> null
        }
    }

    /** A turn end's mapped type comes from the server's stop reason. */
    private fun stopReasonEvent(stopReason: String): String = when (stopReason.lowercase()) {
        "cancelled", "canceled", "interrupted" -> "session.execution.interrupted"
        "error", "failed", "timeout", "max_tokens" -> "session.execution.failed"
        else -> "session.execution.succeeded"
    }

    private fun notice(frame: JsonObject, data: JsonObject, sessionID: String): StreamEventDto? {
        val toolName = OiMapping.string(data, "tool_name")
        if (toolName == "artifact") {
            // An artifact notice carries its metadata as a JSON string in `raw`,
            // the same way a permission notice carries its request.
            val metadata = OiMapping.parse(OiMapping.string(data, "raw")) ?: JsonObject(emptyMap())
            val artifactSession = sessionID
                .ifBlank { OiMapping.string(metadata, "session_id") }
                .ifBlank { OiMapping.string(metadata, "root_session_id") }
            return artifactEvent(artifactSession, metadata)
        }
        val toolID = OiMapping.string(data, "tool_id")
        if (toolID.isBlank()) return null
        val wrapper = buildJsonObject {
            if (toolName == "question") {
                putJsonArray("questions") { add(frame) }
            } else {
                putJsonArray("permissions") { add(frame) }
            }
        }
        return if (toolName == "question") {
            val form = OiMapping.questions(wrapper).firstOrNull() ?: return null
            val element = json.encodeToJsonElement(FormDto.serializer(), form)
            event("form.created", buildJsonObject { put("form", element) })
        } else {
            val permission = OiMapping.permissions(wrapper).firstOrNull() ?: return null
            val element = json.encodeToJsonElement(PermissionRequestDto.serializer(), permission)
            event("permission.asked", element)
        }
    }

    /**
     * Both durable `artifact.updated` frames and live artifact notices reduce
     * to one event: a signal to refresh the session's artifacts.
     */
    private fun artifactEvent(sessionID: String, metadata: JsonObject): StreamEventDto =
        event("artifact.updated", buildJsonObject {
            put("sessionID", sessionID)
            put("action", OiMapping.string(metadata, "action"))
            put("artifact_id", OiMapping.string(metadata, "artifact_id"))
            put("version", OiMapping.long(metadata, "version").toInt())
            put("status", OiMapping.string(metadata, "status"))
            put("kind", OiMapping.string(metadata, "kind"))
            put("title", OiMapping.string(metadata, "title"))
            put("summary", OiMapping.string(metadata, "summary"))
        })

    private fun parseInput(element: JsonElement?): JsonElement {
        if (element == null || element is JsonNull) return JsonNull
        val raw = (element as? JsonPrimitive)?.contentOrNull ?: return element
        return runCatching { json.parseToJsonElement(raw) }.getOrDefault(element)
    }

    private fun event(type: String, data: JsonElement): StreamEventDto =
        StreamEventDto(type = type, data = data)
}

sealed interface StreamSignal {
    data object Connected : StreamSignal
    data class Event(val event: StreamEventDto) : StreamSignal
    data class Disconnected(val reason: String) : StreamSignal

    /** The live queue dropped frames; reconnect from the last durable cursor. */
    data object Overflow : StreamSignal

    /** The replay cursor was too old; reload history from scratch. */
    data object Expired : StreamSignal

    /** The token was refused; the app must return to the pair screen. */
    data object Unauthorized : StreamSignal
}

private const val MAX_APPLIED_IDS = 512
