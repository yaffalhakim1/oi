package dev.oi.android.data.remote

import dev.oi.android.data.remote.dto.AgentDto
import dev.oi.android.data.remote.dto.CommandDto
import dev.oi.android.data.remote.dto.FileEntryDto
import dev.oi.android.data.remote.dto.FormDto
import dev.oi.android.data.remote.dto.FormFieldDto
import dev.oi.android.data.remote.dto.FormOptionDto
import dev.oi.android.data.remote.dto.InboxItemDto
import dev.oi.android.data.remote.dto.InboxPayloadDto
import dev.oi.android.data.remote.dto.InboxTimeDto
import dev.oi.android.data.remote.dto.LocationDto
import dev.oi.android.data.remote.dto.ModelCapabilitiesDto
import dev.oi.android.data.remote.dto.ModelDto
import dev.oi.android.data.remote.dto.ModelRefDto
import dev.oi.android.data.remote.dto.ModelVariantDto
import dev.oi.android.data.remote.dto.PermissionRequestDto
import dev.oi.android.data.remote.dto.ProjectDto
import dev.oi.android.data.remote.dto.SessionDto
import dev.oi.android.data.remote.dto.SkillDto
import dev.oi.android.data.remote.dto.SubagentDto
import dev.oi.android.data.remote.dto.TimeRange
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.addJsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject
import java.net.URLDecoder
import java.util.Base64

/** Pure conversions from oi wire objects to the models the copied UI renders. */
internal object OiMapping {

    val json: Json = OpenCodeApi.defaultJson

    fun string(obj: JsonObject, key: String): String =
        (obj[key] as? JsonPrimitive)?.contentOrNull.orEmpty()

    fun bool(obj: JsonObject, key: String, fallback: Boolean = false): Boolean =
        when (val p = obj[key] as? JsonPrimitive) {
            null -> fallback
            else -> p.contentOrNull?.equals("true", ignoreCase = true) ?: fallback
        }

    fun long(obj: JsonObject, key: String): Long =
        (obj[key] as? JsonPrimitive)?.contentOrNull?.toLongOrNull() ?: 0L

    private fun headTimestampNs(head: String): Long? {
        if (!head.startsWith("e_") || head.length < 18) return null
        return head.substring(2, 18).toLongOrNull(16)?.takeIf { it > 0 }
    }

    fun obj(element: JsonElement?): JsonObject? = element as? JsonObject

    fun arr(element: JsonElement?): List<JsonElement> = (element as? JsonArray).orEmpty()

    fun parse(raw: String): JsonObject? =
        runCatching { json.parseToJsonElement(raw) as? JsonObject }.getOrNull()

    fun session(obj: JsonObject): SessionDto? {
        val id = string(obj, "id")
        if (id.isBlank()) return null
        val cwd = string(obj, "cwd")
        val createdNs = long(obj, "created_ns")
        val headNs = headTimestampNs(string(obj, "head"))
        // Older daemons omit updated_ns; the head event id starts with its ns time.
        val updatedNs = long(obj, "updated_ns").takeIf { it > 0 } ?: headNs ?: createdNs
        val createdMs = (createdNs / 1_000_000L).toDouble()
        val updatedMs = (updatedNs / 1_000_000L).toDouble()
        return SessionDto(
            id = id,
            title = string(obj, "title").ifBlank { null },
            location = cwd.takeIf { it.isNotBlank() }?.let(::LocationDto),
            time = TimeRange(created = createdMs, updated = updatedMs),
        )
    }

    fun project(cwd: String): ProjectDto {
        val name = cwd.trimEnd('/', '\\').substringAfterLast('/').substringAfterLast('\\')
        return ProjectDto(id = cwd, canonical = cwd, name = name.ifBlank { cwd })
    }

    fun model(obj: JsonObject, current: String, currentEffort: String): ModelDto? {
        val ref = string(obj, "id")
        if (ref.isBlank()) return null
        val provider = string(obj, "provider").ifBlank { ref.substringBefore('/', "") }
        val modelID = if (ref.contains('/')) ref.substringAfter('/') else ref
        val efforts = when (val element = obj["efforts"]) {
            null, is JsonNull -> ALL_EFFORTS
            is JsonArray -> element.mapNotNull { (it as? JsonPrimitive)?.contentOrNull }
            else -> emptyList()
        }
        val variants = (if (ref == current && currentEffort.isNotBlank()) {
            listOf(currentEffort) + efforts.filterNot { it == currentEffort }
        } else {
            efforts
        }).map(::ModelVariantDto)
        return ModelDto(
            id = ref,
            modelID = modelID,
            providerID = provider,
            name = string(obj, "name").ifBlank { modelID },
            variants = variants,
            capabilities = ModelCapabilitiesDto(
                tools = true,
                input = listOf("text"),
                output = listOf("text"),
            ),
        )
    }

    fun agent(obj: JsonObject): AgentDto? {
        val name = string(obj, "name")
        if (name.isBlank()) return null
        val mode = string(obj, "mode").let { if (it == "subagent") "subagent" else "primary" }
        val model = obj["model"]?.let { element ->
            val m = (element as? JsonObject) ?: return@let null
            val ref = string(m, "id")
            if (ref.isBlank()) return@let null
            ModelRefDto(
                id = if (ref.contains('/')) ref.substringAfter('/') else ref,
                providerID = string(m, "providerID").ifBlank { ref.substringBefore('/', "") },
            )
        }
        return AgentDto(
            id = name,
            name = name,
            description = string(obj, "description"),
            mode = mode,
            model = model,
        )
    }

    fun command(obj: JsonObject): CommandDto? {
        val name = string(obj, "name")
        if (name.isBlank()) return null
        return CommandDto(
            id = name,
            name = name,
            description = string(obj, "description"),
            // oi expands every entry from /v1/commands, including skills, when it
            // arrives as the first word of a prompt.
            source = "command",
        )
    }

    fun skill(obj: JsonObject): SkillDto? {
        val name = string(obj, "name")
        if (name.isBlank()) return null
        return SkillDto(
            id = string(obj, "path").ifBlank { name },
            name = name,
            description = string(obj, "description"),
        )
    }

    fun children(obj: JsonObject): List<SubagentDto> =
        arr(obj["children"]).mapNotNull { element ->
            val child = obj(element) ?: return@mapNotNull null
            val id = string(child, "id")
            if (id.isBlank()) return@mapNotNull null
            SubagentDto(
                id = id,
                agent = string(child, "agent"),
                title = string(child, "title"),
                state = string(child, "state").ifBlank { "done" },
            )
        }

    fun fileMatches(obj: JsonObject): List<FileEntryDto> {
        val seen = HashSet<String>()
        return arr(obj["matches"]).mapNotNull { element ->
            val match = obj(element) ?: return@mapNotNull null
            val path = string(match, "path")
            if (path.isBlank() || !seen.add(path)) return@mapNotNull null
            FileEntryDto(path = path, type = "file")
        }
    }

    fun inbox(obj: JsonObject): List<InboxItemDto> =
        arr(obj["inbox"]).mapNotNull { element ->
            val item = obj(element) ?: return@mapNotNull null
            val id = string(item, "prompt_id")
            if (id.isBlank()) return@mapNotNull null
            InboxItemDto(
                id = id,
                type = "user",
                delivery = string(item, "delivery").ifBlank { "queue" },
                payload = InboxPayloadDto(text = string(item, "text")),
            )
        }

    fun permissions(obj: JsonObject): List<PermissionRequestDto> =
        arr(obj["permissions"]).mapNotNull(::permission)

    private fun permission(element: JsonElement): PermissionRequestDto? {
        val update = obj(element) ?: return null
        val toolId = string(update, "tool_id")
        val raw = parse(string(update, "raw")) ?: JsonObject(emptyMap())
        val id = string(raw, "permission_id").ifBlank { toolId }
        if (id.isBlank()) return null
        val command = string(raw, "command")
        val diff = string(raw, "diff")
        val summary = cleanPermissionSummary(string(update, "text"), id)
        val target = command.ifBlank { diff.ifBlank { summary } }
        return PermissionRequestDto(
            id = id,
            sessionID = string(update, "root_session_id").ifBlank { string(update, "session_id") },
            action = "",
            resources = listOfNotNull(target.takeIf { it.isNotBlank() }),
            save = arr(raw["rules"]).mapNotNull { (it as? JsonPrimitive)?.contentOrNull },
            message = diff.takeIf { it.isNotBlank() && command.isNotBlank() }?.take(3000),
        )
    }

    fun questions(obj: JsonObject): List<FormDto> =
        arr(obj["questions"]).mapNotNull(::question)

    private fun question(element: JsonElement): FormDto? {
        val update = obj(element) ?: return null
        val toolId = string(update, "tool_id")
        val raw = parse(string(update, "raw")) ?: JsonObject(emptyMap())
        val id = string(raw, "question_id").ifBlank { toolId }
        if (id.isBlank()) return null
        val answers = arr(raw["questions"])
        val fields = answers.mapIndexed { index, item ->
            val q = obj(item) ?: JsonObject(emptyMap())
            val options = arr(q["options"]).mapNotNull { option ->
                val o = obj(option) ?: return@mapNotNull null
                val label = string(o, "label")
                if (label.isBlank()) return@mapNotNull null
                FormOptionDto(value = label, label = label, description = string(o, "description"))
            }
            FormFieldDto(
                key = "q$index",
                title = string(q, "header").ifBlank { null },
                description = string(q, "question"),
                type = if (bool(q, "multiple") && options.isNotEmpty()) "multiselect" else "string",
                required = true,
                options = options,
                placeholder = if (options.isEmpty()) "Type an answer" else null,
            )
        }
        val first = answers.firstOrNull()?.let(::obj)
        return FormDto(
            id = id,
            sessionID = string(update, "root_session_id").ifBlank { string(update, "session_id") },
            title = first?.let { string(it, "header") }.orEmpty().ifBlank { "The agent needs an answer" },
            fields = fields,
        )
    }

    private fun cleanPermissionSummary(text: String, id: String): String {
        var out = text
        val prefix = "permission $id: "
        if (out.startsWith(prefix)) out = out.removePrefix(prefix)
        val hint = out.lastIndexOf(" (POST /permission/")
        if (hint >= 0) out = out.substring(0, hint)
        return out.trim()
    }

    fun promptBody(
        text: String,
        files: List<dev.oi.android.data.remote.dto.PromptFileDto>,
        delivery: String?,
        agent: String?,
        model: String?,
        effort: String?,
    ): JsonObject = buildJsonObject {
        put("text", text)
        if (!delivery.isNullOrBlank()) put("delivery", delivery)
        if (!agent.isNullOrBlank()) put("agent", agent)
        if (!model.isNullOrBlank()) put("model", model)
        if (!effort.isNullOrBlank()) put("effort", effort)
        val images = mutableListOf<Pair<String, String>>()
        val other = mutableListOf<Triple<String, String?, String>>()
        files.forEach { file ->
            val parsed = parseDataUri(file.uri) ?: return@forEach
            val (mime, data) = parsed
            if (mime.startsWith("image/")) {
                images += mime to data
            } else {
                other += Triple(file.name.orEmpty(), mime.takeIf { it.isNotBlank() }, data)
            }
        }
        if (images.isNotEmpty()) {
            putJsonArray("images") {
                images.forEach { (mime, data) ->
                    addJsonObject {
                        put("media_type", mime)
                        put("data", data)
                    }
                }
            }
        }
        if (other.isNotEmpty()) {
            putJsonArray("files") {
                other.forEach { (name, mime, data) ->
                    addJsonObject {
                        if (name.isNotBlank()) put("name", name)
                        if (mime != null) put("media_type", mime)
                        put("data", data)
                    }
                }
            }
        }
    }

    fun parseDataUri(uri: String): Pair<String, String>? {
        if (!uri.startsWith("data:", ignoreCase = true)) return null
        val comma = uri.indexOf(',')
        if (comma <= 5) return null
        val meta = uri.substring(5, comma)
        val base64 = meta.split(';').any { it.equals("base64", ignoreCase = true) }
        val mime = meta.substringBefore(';').ifBlank { "application/octet-stream" }
        val payload = uri.substring(comma + 1)
        val data = if (base64) {
            payload
        } else {
            runCatching { Base64.getEncoder().encodeToString(URLDecoder.decode(payload, "UTF-8").toByteArray()) }
                .getOrNull() ?: return null
        }
        return mime to data
    }

    fun sessionBaseUrl(baseUrl: String, path: String): String =
        "${baseUrl.trimEnd('/')}/$path"

    private val ALL_EFFORTS = listOf("minimal", "low", "medium", "high", "xhigh", "max")
}
