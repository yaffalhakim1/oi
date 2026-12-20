package dev.oi.android.data.remote

import dev.oi.android.data.remote.dto.JobDto
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

/** Background jobs a session still runs, for the shell chip row. */
suspend fun OpenCodeApi.jobs(sessionID: String): List<JobDto> =
    get("v1/sessions/$sessionID/jobs") { body ->
        val root = OiMapping.parse(body) ?: JsonObject(emptyMap())
        OiMapping.arr(root["jobs"]).mapNotNull { element ->
            val obj = element as? JsonObject ?: return@mapNotNull null
            JobDto(
                id = OiMapping.string(obj, "id"),
                kind = OiMapping.string(obj, "kind"),
                status = OiMapping.string(obj, "status"),
                summary = OiMapping.string(obj, "summary"),
                startedNs = OiMapping.long(obj, "started_ns"),
            )
        }
    }

/** Starts a compaction turn. A busy or empty session answers 409 and is ignored. */
suspend fun OpenCodeApi.compact(sessionID: String, focus: String? = null) {
    val payload = buildJsonObject { if (!focus.isNullOrBlank()) put("focus", focus) }
    post("v1/sessions/$sessionID/compact", payload, ignore = setOf(409)) { }
}

/** Forks the branch at [eventID], or the current head when it is empty. */
suspend fun OpenCodeApi.forkSession(sessionID: String, eventID: String? = null): String {
    val payload = buildJsonObject { if (!eventID.isNullOrBlank()) put("event_id", eventID) }
    return post("v1/sessions/$sessionID/fork", payload) { body ->
        val root = OiMapping.parse(body) ?: JsonObject(emptyMap())
        OiMapping.string(root, "id")
    }
}

suspend fun OpenCodeApi.moveSession(sessionID: String, cwd: String) {
    post("v1/sessions/$sessionID/move", buildJsonObject { put("cwd", cwd) }, ignore = setOf(409)) { }
}

suspend fun OpenCodeApi.renameSession(sessionID: String, title: String) {
    patch("v1/sessions/$sessionID", buildJsonObject { put("title", title) }, ignore = setOf(404)) { }
}

suspend fun OpenCodeApi.archiveSession(sessionID: String) {
    post("v1/sessions/$sessionID/archive", buildJsonObject { }, ignore = setOf(404)) { }
}

suspend fun OpenCodeApi.unarchiveSession(sessionID: String) {
    post("v1/sessions/$sessionID/unarchive", buildJsonObject { }, ignore = setOf(404)) { }
}

suspend fun OpenCodeApi.switchModelOnServer(
    sessionID: String,
    model: String,
    effort: String? = null,
    fast: Boolean? = null,
) {
    val payload = buildJsonObject {
        put("model", model)
        if (!effort.isNullOrBlank()) put("effort", effort)
        if (fast != null) put("fast", fast)
    }
    post("v1/sessions/$sessionID/model", payload, ignore = setOf(404)) { }
}

suspend fun OpenCodeApi.switchAgentOnServer(sessionID: String, agent: String) {
    post("v1/sessions/$sessionID/agent", buildJsonObject { put("agent", agent) }, ignore = setOf(404)) { }
}

/** Dismisses a pending question, optionally with feedback for the model. */
suspend fun OpenCodeApi.dismissQuestion(sessionID: String, formID: String, message: String? = null) {
    val payload = buildJsonObject {
        put("dismiss", true)
        if (!message.isNullOrBlank()) put("message", message)
    }
    post("v1/questions/$formID/reply", payload, ignore = setOf(404)) { }
}

/**
 * Long-polls until the session is idle.
 *
 * Returns true when the session is idle and false when the poll timed out.
 * The HTTP client's read timeout must be larger than [timeoutMs].
 */
suspend fun OpenCodeApi.waitForIdle(sessionID: String, timeoutMs: Int = 25_000): Boolean {
    val url = "${httpBaseUrl}/v1/sessions/$sessionID/wait".toHttpUrl().newBuilder()
        .addQueryParameter("timeout_ms", timeoutMs.toString())
        .build()
    val request = Request.Builder()
        .url(url)
        .post("{}".toRequestBody("application/json; charset=utf-8".toMediaType()))
        .build()
    return execute(request) { body ->
        val root = OiMapping.parse(body) ?: JsonObject(emptyMap())
        !OiMapping.bool(root, "busy") && !OiMapping.bool(root, "timed_out")
    }
}