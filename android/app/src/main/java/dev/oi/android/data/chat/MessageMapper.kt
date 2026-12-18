package dev.oi.android.data.chat

import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.jsonPrimitive

/**
 * Turns oi's projected messages into the timeline rows the copied UI renders.
 *
 * Unknown message kinds are dropped rather than failing the whole page. The
 * shape here is the oi one: `role`, `created_ns` and `parts` with `type`.
 */
object MessageMapper {

    fun toEntry(message: JsonObject): ChatEntry? {
        val id = message.string("id") ?: return null
        val role = message.string("role") ?: message.string("type") ?: return null
        val createdAt = (message["created_ns"]?.jsonPrimitive?.contentOrNull?.toLongOrNull() ?: 0L) / 1_000_000L
        return when (role) {
            "user" -> ChatEntry.User(
                id = id,
                text = partsText(message),
                createdAt = createdAt,
            )

            "assistant" -> ChatEntry.Assistant(
                id = id,
                blocks = contentBlocks(message, id),
                createdAt = createdAt,
                isStreaming = false,
                modelLabel = message.string("model"),
            )

            "system" -> ChatEntry.Notice(
                id = id,
                text = partsText(message),
                kind = if (partsText(message).contains("compact", ignoreCase = true)) {
                    NoticeKind.Compaction
                } else {
                    NoticeKind.System
                },
                createdAt = createdAt,
            )

            "report" -> reportEntry(message, id, createdAt)

            else -> null
        }
    }

    private fun reportEntry(message: JsonObject, id: String, createdAt: Long): ChatEntry? {
        val text = partsText(message).ifBlank { return null }
        val label = listOfNotNull(message.string("agent"), message.string("description"))
            .filter { it.isNotBlank() }
            .joinToString(" · ")
            .ifBlank { null }
        return ChatEntry.Assistant(
            id = id,
            blocks = listOf(AssistantBlock.Text(text)),
            createdAt = createdAt,
            isStreaming = false,
            modelLabel = label,
        )
    }

    private fun partsText(message: JsonObject): String =
        message["parts"]?.arr().orEmpty()
            .mapNotNull { part ->
                val objectPart = part.obj() ?: return@mapNotNull null
                if (objectPart.string("type") != "text") return@mapNotNull null
                objectPart.string("text")
            }
            .joinToString("\n\n")

    private fun contentBlocks(message: JsonObject, id: String): List<AssistantBlock> =
        message["parts"]?.arr().orEmpty().mapNotNull { element ->
            val part = element.obj() ?: return@mapNotNull null
            when (part.string("type")) {
                "text" -> AssistantBlock.Text(part.string("text").orEmpty())
                "reasoning" -> AssistantBlock.Reasoning(
                    text = part.string("text").orEmpty(),
                    messageID = id,
                )
                "tool" -> toolBlock(part)
                else -> null
            }
        }

    private fun toolBlock(part: JsonObject): AssistantBlock.Tool {
        val rawState = part.string("state")
        val status = when (rawState) {
            "running", "streaming" -> ToolStatus.Running
            "failed", "error" -> ToolStatus.Failed
            else -> ToolStatus.Completed
        }
        val output = part.string("output")
        return AssistantBlock.Tool(
            callId = part.string("call_id").orEmpty().ifBlank { part.string("id").orEmpty() },
            name = part.string("name").orEmpty(),
            status = status,
            input = part["input"]?.let(::flattenInput),
            output = output?.takeIf { status != ToolStatus.Failed },
            error = output?.takeIf { status == ToolStatus.Failed },
            // A question is answered through the generic form card, not a second
            // inline card; the form endpoint carries every question at once.
            question = null,
        )
    }

    fun errorText(error: JsonObject): String =
        error.string("message")
            ?: error.string("name")
            ?: error.string("type")
            ?: "The request failed."

    /** Tool arguments arrive as an arbitrary JSON object; show them as compact JSON. */
    fun flattenInput(input: JsonElement?): String? {
        val obj = input?.obj() ?: return null
        if (obj.isEmpty()) return null
        return obj.entries.joinToString("\n") { (key, value) ->
            "$key: ${value.plain()}"
        }
    }

    fun flattenContent(content: JsonElement?): String? {
        val array = content?.arr() ?: return null
        val parts = array.mapNotNull { element ->
            when (element.obj()?.string("type")) {
                "text" -> element.obj()?.string("text")
                "file" -> element.obj()?.string("name")?.let { "[file] $it" }
                else -> null
            }
        }
        return parts.joinToString("\n").ifBlank { null }
    }

    private fun JsonElement.plain(): String = when (this) {
        is JsonPrimitive -> contentOrNull.orEmpty()
        is JsonArray -> joinToString(", ", "[", "]") { it.plain() }
        is JsonObject -> toString()
    }

    private fun JsonElement.obj(): JsonObject? = (this as? JsonObject)?.takeIf { it.isNotEmpty() }
    private fun JsonElement.arr(): JsonArray? = this as? JsonArray
    private fun JsonObject.string(key: String): String? =
        (this[key] as? JsonPrimitive)?.contentOrNull?.takeIf { it.isNotEmpty() }
}
