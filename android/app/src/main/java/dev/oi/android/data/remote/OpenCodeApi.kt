package dev.oi.android.data.remote

import dev.oi.android.core.net.OpenCodeException
import dev.oi.android.core.net.ServerConnection
import dev.oi.android.core.net.ServerContact
import dev.oi.android.data.remote.dto.AgentDto
import dev.oi.android.data.remote.dto.CommandDto
import dev.oi.android.data.remote.dto.FileEntryDto
import dev.oi.android.data.remote.dto.FormDto
import dev.oi.android.data.remote.dto.FormValueDto
import dev.oi.android.data.remote.dto.InboxItemDto
import dev.oi.android.data.remote.dto.MAX_MESSAGE_PAGE
import dev.oi.android.data.remote.dto.MessagePage
import dev.oi.android.data.remote.dto.ModelDto
import dev.oi.android.data.remote.dto.PermissionDecision
import dev.oi.android.data.remote.dto.PermissionRequestDto
import dev.oi.android.data.remote.dto.PromptFileDto
import dev.oi.android.data.remote.dto.PromptSkillDto
import dev.oi.android.data.remote.dto.ServerInfoDto
import dev.oi.android.data.remote.dto.SessionDto
import dev.oi.android.data.remote.dto.SessionPage
import dev.oi.android.data.remote.dto.SkillDto
import dev.oi.android.data.remote.dto.SubagentDto
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.add
import kotlinx.serialization.json.addJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody

/** One session as the detail route returns it. */
data class SessionDetail(
    val session: SessionDto,
    val head: String,
    val busy: Boolean,
)

/**
 * Thin typed wrapper over the oi `/v1` HTTP API.
 *
 * The class keeps the OpenCode Mobile method names so the copied UI can stay
 * unchanged; every method talks to an oi route and maps the reply into the
 * existing UI models.
 */
class OpenCodeApi(
    private val connection: ServerConnection,
    private val client: OkHttpClient,
    private val json: Json = defaultJson,
) {

    internal val httpBaseUrl: String get() = connection.baseUrl

    private var selectedAgent: String? = null
    private var selectedModel: String? = null
    private var selectedEffort: String? = null
    private var currentModel: String? = null
    private var currentEffort: String? = null

    val currentModelKey: String? get() = currentModel
    val currentEffortKey: String? get() = currentEffort

    suspend fun serverInfo(): ServerInfoDto =
        get("v1/info") { body -> json.decodeFromString(ServerInfoDto.serializer(), body) }

    suspend fun sessionPage(
        limit: Int = DEFAULT_SESSION_PAGE,
        cursor: String? = null,
    ): SessionPage {
        val query = buildMap {
            put("limit", limit.toString())
            if (!cursor.isNullOrBlank()) put("cursor", cursor)
        }
        return get("v1/sessions", query) { body ->
            val root = OiMapping.parse(body) ?: JsonObject(emptyMap())
            val sessions = OiMapping.arr(root["sessions"]).mapNotNull { element ->
                OiMapping.obj(element)?.let(OiMapping::session)
            }
            val next = (root["next_cursor"] as? JsonPrimitive)?.contentOrNull
            SessionPage(sessions, next)
        }
    }

    suspend fun createSession(title: String? = null, directory: String? = null): SessionDto {
        val payload = buildJsonObject {
            if (!directory.isNullOrBlank()) put("cwd", directory)
        }
        val id = post("v1/sessions", payload) { body ->
            OiMapping.string(OiMapping.parse(body) ?: JsonObject(emptyMap()), "id")
        }
        val detail = runCatching { sessionDetail(id) }.getOrNull()
        return detail?.session ?: SessionDto(
            id = id,
            title = title,
            location = directory?.takeIf { it.isNotBlank() }?.let { dev.oi.android.data.remote.dto.LocationDto(it) },
        )
    }

    suspend fun sessionDetail(sessionID: String): SessionDetail =
        get("v1/sessions/$sessionID") { body ->
            val root = OiMapping.parse(body) ?: JsonObject(emptyMap())
            val session = OiMapping.session(root)
                ?: error("Session $sessionID was not returned.")
            SessionDetail(
                session = session,
                head = OiMapping.string(root, "head"),
                busy = OiMapping.bool(root, "busy"),
            )
        }

    suspend fun sessionBusy(sessionID: String): Boolean =
        runCatching { sessionDetail(sessionID).busy }.getOrDefault(false)

    suspend fun projects(): List<dev.oi.android.data.remote.dto.ProjectDto> {
        val page = sessionPage(limit = 500)
        val seen = LinkedHashMap<String, dev.oi.android.data.remote.dto.ProjectDto>()
        page.sessions.forEach { session ->
            val cwd = session.location?.directory.orEmpty()
            if (cwd.isNotBlank() && cwd !in seen) seen[cwd] = OiMapping.project(cwd)
        }
        return seen.values.toList()
    }

    suspend fun messagePage(
        sessionID: String,
        limit: Int = MAX_MESSAGE_PAGE,
        cursor: String? = null,
    ): MessagePage {
        val query = buildMap {
            put("limit", limit.coerceAtMost(MAX_MESSAGE_PAGE).toString())
            if (cursor.isNullOrBlank()) put("tail", "1") else put("before_seq", cursor)
        }
        return get("v1/sessions/$sessionID/messages", query) { body ->
            val root = OiMapping.parse(body) ?: JsonObject(emptyMap())
            val messages = OiMapping.arr(root["messages"]).mapNotNull { it as? JsonObject }
            val previous = (root["prev_seq"] as? JsonPrimitive)?.contentOrNull
            // The UI's history code expects newest first and reverses once.
            MessagePage(messages.asReversed(), previous)
        }
    }

    suspend fun messages(sessionID: String, limit: Int = MAX_MESSAGE_PAGE): List<JsonObject> =
        messagePage(sessionID, limit).messages

    suspend fun findFiles(
        query: String,
        directory: String,
        limit: Int = FILE_SEARCH_LIMIT,
    ): List<FileEntryDto> {
        val parameters = buildMap {
            put("query", query)
            put("cwd", directory)
            put("limit", limit.toString())
        }
        return get("v1/fs/find", parameters) { body ->
            OiMapping.fileMatches(OiMapping.parse(body) ?: JsonObject(emptyMap()))
        }
    }

    suspend fun skills(directory: String?): List<SkillDto> {
        val parameters = if (directory.isNullOrBlank()) emptyMap() else mapOf("cwd" to directory)
        return get("v1/skills", parameters) { body ->
            val root = OiMapping.parse(body) ?: JsonObject(emptyMap())
            OiMapping.arr(root["skills"]).mapNotNull { OiMapping.obj(it)?.let(OiMapping::skill) }
        }
    }

    suspend fun commands(directory: String?): List<CommandDto> {
        val parameters = if (directory.isNullOrBlank()) emptyMap() else mapOf("cwd" to directory)
        return get("v1/commands", parameters) { body ->
            val root = OiMapping.parse(body) ?: JsonObject(emptyMap())
            OiMapping.arr(root["commands"]).mapNotNull { OiMapping.obj(it)?.let(OiMapping::command) }
        }
    }

    suspend fun runCommand(sessionID: String, command: String, arguments: String) {
        val text = if (arguments.isBlank()) "/$command" else "/$command $arguments"
        sendPrompt(sessionID, text = text, files = emptyList(), skills = emptyList(), delivery = null)
    }

    suspend fun sendPrompt(
        sessionID: String,
        text: String,
        files: List<PromptFileDto> = emptyList(),
        skills: List<PromptSkillDto> = emptyList(),
        delivery: String? = null,
        id: String? = null,
    ) {
        val payload = OiMapping.promptBody(
            text = text,
            files = files,
            skills = skills,
            delivery = delivery,
            agent = selectedAgent,
            model = selectedModel,
            effort = selectedEffort,
            id = id,
        )
        post("v1/sessions/$sessionID/prompts", payload) { }
    }

    suspend fun children(sessionID: String): List<SubagentDto> =
        get("v1/sessions/$sessionID/children") { body ->
            OiMapping.children(OiMapping.parse(body) ?: JsonObject(emptyMap()))
        }

    suspend fun agents(): List<AgentDto> =
        get("v1/agents") { body ->
            val root = OiMapping.parse(body) ?: JsonObject(emptyMap())
            OiMapping.arr(root["agents"]).mapNotNull { OiMapping.obj(it)?.let(OiMapping::agent) }
        }

    suspend fun models(): List<ModelDto> =
        get("v1/models") { body ->
            val root = OiMapping.parse(body) ?: JsonObject(emptyMap())
            val current = OiMapping.string(root, "current")
            val effort = OiMapping.string(root, "effort")
            if (current.isNotBlank()) {
                currentModel = current
                if (selectedModel.isNullOrBlank()) selectedModel = current
            }
            if (effort.isNotBlank()) {
                currentEffort = effort
                if (selectedEffort.isNullOrBlank()) selectedEffort = effort
            }
            OiMapping.arr(root["models"]).mapNotNull { element ->
                OiMapping.obj(element)?.let { OiMapping.model(it, current, effort) }
            }
        }

    suspend fun switchAgent(sessionID: String, agentID: String) {
        selectedAgent = agentID.takeIf { it.isNotBlank() }
    }

    suspend fun switchModel(
        sessionID: String,
        providerID: String,
        modelID: String,
        variant: String?,
    ) {
        selectedModel = if (providerID.isBlank()) modelID else "$providerID/$modelID"
        selectedEffort = variant?.takeIf { it.isNotBlank() }
    }

    suspend fun interrupt(sessionID: String) {
        post("v1/sessions/$sessionID/interrupt", buildJsonObject { }, ignore = setOf(409)) { }
    }

    suspend fun inbox(sessionID: String): List<InboxItemDto> =
        get("v1/sessions/$sessionID/inbox") { body ->
            OiMapping.inbox(OiMapping.parse(body) ?: JsonObject(emptyMap()))
        }

    suspend fun cancelInbox(sessionID: String, inboxID: String) {
        delete("v1/sessions/$sessionID/inbox/$inboxID", ignore = setOf(404))
    }

    suspend fun setInboxDelivery(sessionID: String, inboxID: String, delivery: String) {
        val payload = buildJsonObject { put("delivery", delivery) }
        patch("v1/sessions/$sessionID/inbox/$inboxID", payload, ignore = setOf(404)) { }
    }

    suspend fun activeSessions(): Set<String> =
        get("v1/sessions", mapOf("limit" to "500")) { body ->
            val root = OiMapping.parse(body) ?: JsonObject(emptyMap())
            OiMapping.arr(root["sessions"]).mapNotNull { element ->
                val item = OiMapping.obj(element) ?: return@mapNotNull null
                if (!OiMapping.bool(item, "busy")) return@mapNotNull null
                OiMapping.string(item, "id").takeIf { it.isNotBlank() }
            }.toSet()
        }

    suspend fun deleteSession(sessionID: String) {
        delete("v1/sessions/$sessionID")
    }

    suspend fun pendingPermissions(sessionID: String): List<PermissionRequestDto> =
        get("v1/permissions") { body ->
            OiMapping.permissions(OiMapping.parse(body) ?: JsonObject(emptyMap()))
                .filter { it.sessionID.isBlank() || it.sessionID == sessionID }
        }

    suspend fun replyToPermission(
        sessionID: String,
        requestID: String,
        decision: PermissionDecision,
        message: String? = null,
    ) {
        val wire = when (decision) {
            PermissionDecision.Once -> "allow"
            PermissionDecision.Always -> "always"
            PermissionDecision.Reject -> "reject"
        }
        val payload = buildJsonObject { put("decision", wire) }
        post("v1/permissions/$requestID/reply", payload, ignore = setOf(404)) { }
    }

    suspend fun pendingForms(sessionID: String): List<FormDto> =
        get("v1/questions") { body ->
            OiMapping.questions(OiMapping.parse(body) ?: JsonObject(emptyMap()))
                .filter { it.sessionID.isBlank() || it.sessionID == sessionID }
        }

    suspend fun replyToForm(sessionID: String, formID: String, answer: Map<String, FormValueDto>) {
        val answers = answer.entries
            .sortedBy { (key, _) -> key.removePrefix("q").toIntOrNull() ?: Int.MAX_VALUE }
            .map { (_, value) -> value.strings ?: listOfNotNull(value.string) }
        val payload = buildJsonObject {
            putJsonArray("answers") {
                answers.forEach { list ->
                    addJsonArray { list.forEach { add(it) } }
                }
            }
        }
        post("v1/questions/$formID/reply", payload, ignore = setOf(404)) { }
    }

    internal suspend fun <T> get(
        path: String,
        query: Map<String, String> = emptyMap(),
        decode: (String) -> T,
    ): T {
        val url = "${connection.baseUrl}/$path".toHttpUrl().newBuilder().apply {
            query.forEach { (key, value) -> addQueryParameter(key, value) }
        }.build()
        val request = Request.Builder().url(url).get().build()
        return execute(request, decode = decode)
    }

    internal suspend fun <T> post(
        path: String,
        payload: JsonObject,
        ignore: Set<Int> = emptySet(),
        decode: (String) -> T,
    ): T {
        val body = payload.toString().toRequestBody(JSON_MEDIA_TYPE)
        val request = Request.Builder()
            .url("${connection.baseUrl}/$path")
            .post(body)
            .build()
        return execute(request, ignore = ignore, decode = decode)
    }

    internal suspend fun delete(path: String, ignore: Set<Int> = emptySet()) {
        val request = Request.Builder().url("${connection.baseUrl}/$path").delete().build()
        execute(request, ignore = ignore) { }
    }

    internal suspend fun <T> patch(
        path: String,
        payload: JsonObject,
        ignore: Set<Int> = emptySet(),
        decode: (String) -> T,
    ): T {
        val body = payload.toString().toRequestBody(JSON_MEDIA_TYPE)
        val request = Request.Builder()
            .url("${connection.baseUrl}/$path")
            .patch(body)
            .build()
        return execute(request, ignore = ignore, decode = decode)
    }

    internal suspend fun <T> execute(
        request: Request,
        ignore: Set<Int> = emptySet(),
        decode: (String) -> T,
    ): T = withContext(Dispatchers.IO) {
        try {
            client.newCall(request).execute().use { response ->
                ServerContact.note()
                val body = response.body?.string()
                when {
                    response.isSuccessful -> decode(body.orEmpty())
                    response.code == 401 -> throw OpenCodeException.unauthorized()
                    response.code in ignore -> decode("")
                    else -> throw OpenCodeException.unexpected(response.code, body)
                }
            }
        } catch (e: OpenCodeException) {
            throw e
        } catch (e: Exception) {
            throw OpenCodeException.network(e)
        }
    }

    companion object {
        private val JSON_MEDIA_TYPE = "application/json; charset=utf-8".toMediaType()

        val defaultJson = Json {
            ignoreUnknownKeys = true
            isLenient = true
            explicitNulls = false
            coerceInputValues = true
        }

        const val DEFAULT_SESSION_PAGE = 50
        const val FILE_SEARCH_LIMIT = 20
    }
}
