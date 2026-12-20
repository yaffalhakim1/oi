package dev.oi.android.data.chat

import dev.oi.android.data.files.FileReference
import dev.oi.android.data.files.fileTypeLabel

/** One file sent with a user message, shown as a chip above the bubble. */
data class AttachedFile(
    val name: String,
    /** Server path when the metadata carries one; null for an inline attachment. */
    val path: String? = null,
    val mime: String? = null,
    val bytes: Long? = null,
    /** The viewer reference; null when the file cannot be read from the server. */
    val reference: FileReference? = null,
) {
    val typeLabel: String get() = reference?.typeLabel ?: fileTypeLabel(name, mime)
}

/** Token usage recorded on an assistant message. */
data class TokenUsage(val input: Long = 0, val output: Long = 0) {
    val total: Long get() = input + output
}

/** One rendered row of a session timeline. */
sealed interface ChatEntry {
    val id: String

    data class User(
        override val id: String,
        val text: String,
        val createdAt: Long,
        /** True for a local row shown before the server accepted the prompt. */
        val pending: Boolean = false,
        /** Files sent with this message, from server metadata or `@path` text. */
        val files: List<AttachedFile> = emptyList(),
    ) : ChatEntry

    data class Assistant(
        override val id: String,
        val blocks: List<AssistantBlock>,
        val createdAt: Long,
        val isStreaming: Boolean,
        val modelLabel: String? = null,
        val errorText: String? = null,
        val usage: TokenUsage? = null,
    ) : ChatEntry

    /** System, skill, shell and compaction messages collapse into a single quiet row. */
    data class Notice(
        override val id: String,
        val text: String,
        val kind: NoticeKind,
        val createdAt: Long,
    ) : ChatEntry

    /** One card per artifact in the conversation timeline. */
    data class Artifact(
        override val id: String,
        val artifactId: String,
        val kind: String,
        val title: String,
        val version: Int,
        val status: String,
        val summary: String,
        val createdAt: Long = 0,
    ) : ChatEntry
}

enum class NoticeKind { System, Skill, Shell, Compaction }

/** Prefix of an optimistic user row that no server message owns yet. */
const val LOCAL_USER_PREFIX = "local-"

sealed interface AssistantBlock {
    data class Text(
        val text: String,
        val ordinal: Int = 0,
        val streaming: Boolean = false,
    ) : AssistantBlock

    data class Reasoning(
        val text: String,
        val ordinal: Int = 0,
        val streaming: Boolean = false,
        val expanded: Boolean = false,
        /** Owning message: a run spans several, so ordinal alone is ambiguous. */
        val messageID: String = "",
    ) : AssistantBlock

    data class Tool(
        val callId: String,
        val name: String,
        val status: ToolStatus,
        val input: String? = null,
        val output: String? = null,
        val error: String? = null,
        /**
         * The arguments, kept structured when they are a question.
         *
         * `input` is flattened for display, which loses the options and the
         * header. A question has to be answered, not read as JSON, so it keeps
         * its own form.
         */
        val question: QuestionPrompt? = null,
    ) : AssistantBlock
}

enum class ToolStatus { Streaming, Running, Completed, Failed }
