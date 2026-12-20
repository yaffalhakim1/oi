package dev.oi.android.ui.chat

import dev.oi.android.data.chat.AppliedMention
import dev.oi.android.data.chat.MentionSpan
import dev.oi.android.data.chat.MentionTrigger
import dev.oi.android.data.chat.MentionedFile
import dev.oi.android.data.chat.MentionedSkill
import dev.oi.android.data.chat.Mentions
import dev.oi.android.data.remote.OpenCodeApi
import dev.oi.android.data.remote.dto.PromptFileDto
import dev.oi.android.data.remote.dto.PromptMentionDto
import dev.oi.android.data.remote.dto.PromptSkillDto

/**
 * Turns what the user wrote into a request.
 *
 * The composer holds the user's own work, so this owns the rule that it is
 * never lost: an attachment that cannot be read stops the send before the
 * request goes out, rather than quietly going without it.
 */
class ChatPromptSender(
    private val sessionID: String,
    private val api: OpenCodeApi,
    private val attachments: ChatAttachmentReader,
) {

    /**
     * Reads the attachments into the form the endpoint wants.
     *
     * The endpoint takes a single `uri` per file and rejects the
     * `data`/`mime`/`source` shape that stored messages use, so the bytes are
     * inlined as a `data:` URI.
     */
    suspend fun readAttachments(pending: List<PendingAttachment>): AttachmentRead {
        val files = mutableListOf<PromptFileDto>()
        for (attachment in pending) {
            val encoded = attachments.read(attachment)
            if (encoded.isFailure) {
                return AttachmentRead.Failed(attachment, encoded.exceptionOrNull())
            }
            files += encoded.getOrThrow()
        }
        return AttachmentRead.Ready(files)
    }

    /**
     * Sends the prompt.
     *
     * [delivery] decides what happens while a turn is already running:
     * `queue` holds the prompt until the turn finishes, `steer` runs it at the
     * next step boundary so a correction reaches the turn in flight. Null lets
     * the server decide, which is what an idle session wants.
     */
    suspend fun send(
        text: String,
        files: List<PromptFileDto>,
        skills: List<PromptSkillDto>,
        delivery: String?,
        id: String? = null,
    ) {
        api.sendPrompt(
            sessionID = sessionID,
            text = text,
            files = files,
            skills = skills,
            delivery = delivery,
            id = id,
        )
    }
}

/** The attachments, read — or the one that could not be. */
sealed interface AttachmentRead {
    data class Ready(val files: List<PromptFileDto>) : AttachmentRead
    data class Failed(val attachment: PendingAttachment, val error: Throwable?) : AttachmentRead
}

/**
 * The prompt attachment for a file the user mentioned.
 *
 * The file is on the server, so the server reads it itself: the URI points at
 * the server's own filesystem and nothing is transferred.
 */
fun mentionedFile(file: MentionedFile): PromptFileDto = PromptFileDto(
    uri = Mentions.fileUrl(file.path),
    name = file.relativePath.substringAfterLast('/'),
    mention = file.span.toDto(),
)

/** The prompt attachment for a skill the user mentioned. */
fun mentionedSkill(skill: MentionedSkill): PromptSkillDto = PromptSkillDto(
    id = skill.id,
    mention = skill.span.toDto(),
)

private fun MentionSpan.toDto(): PromptMentionDto =
    PromptMentionDto(start = start, end = end, text = text)
