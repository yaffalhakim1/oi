package dev.oi.android.ui.chat

import dev.oi.android.data.chat.CommandInvocation
import dev.oi.android.data.chat.ChatEntry
import dev.oi.android.data.chat.ChatOutbox
import dev.oi.android.data.chat.Commands
import dev.oi.android.data.chat.OutboxItem
import dev.oi.android.data.chat.OutboxStatus
import dev.oi.android.data.chat.DELIVERY_QUEUE
import dev.oi.android.data.chat.LOCAL_USER_PREFIX
import dev.oi.android.data.remote.OpenCodeApi
import dev.oi.android.data.remote.dto.PromptFileDto
import dev.oi.android.data.remote.dto.PromptSkillDto
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/**
 * Sends a prompt with an optimistic user row.
 *
 * The row appears and the composer clears on the tap. The network work then
 * runs in the background; a failure removes the row, restores the user's draft
 * and attachments, and reports the error.
 */
class ChatSendCoordinator(
    private val sessionID: String,
    private val api: OpenCodeApi,
    private val sender: ChatPromptSender,
    private val attachments: ChatAttachmentReader,
    private val mentions: ChatMentions,
    private val scope: CoroutineScope,
    private val state: MutableStateFlow<ChatUiState>,
    private val onRefreshInbox: () -> Unit,
    private val onNudge: () -> Unit,
    private val onRefresh: () -> Unit,
    private val outbox: ChatOutbox,
    private val onOutboxChanged: () -> Unit = {},
) {
    private var nextPending = 0L

    fun send() {
        val current = state.value
        val text = current.composer.draft.trim()
        val hasAttachments = current.composer.attachments.isNotEmpty() ||
            current.mention.attachedFiles.isNotEmpty()
        if (text.isEmpty() && !hasAttachments) return

        // Delivery only matters while a turn is running: an idle session takes
        // the prompt immediately, and asking it to steer or queue would be a
        // promise the server has nothing to act on.
        val running = current.timeline.isRunning
        val delivery = if (running) current.composer.delivery else null
        val item = outbox.enqueue(text = text, delivery = delivery)
        onOutboxChanged()
        val pendingID = "$LOCAL_USER_PREFIX${++nextPending}"
        val pending = ChatEntry.User(
            id = pendingID,
            text = text.ifBlank { "Files attached" },
            createdAt = System.currentTimeMillis(),
            pending = true,
            files = current.optimisticFiles(),
        )
        state.update { it.withOptimisticSend(pending) }
        scope.launch { dispatch(current, item.id, pendingID, text, running, delivery) }
    }

    /** Retries a failed send with the same client id, so the server dedupes it. */
    fun retry(outboxID: String) {
        val item = outbox.retry(outboxID) ?: return
        onOutboxChanged()
        scope.launch { deliverOutbox(item) }
    }

    /** Replaces the text of a failed send and tries it again. */
    fun edit(outboxID: String, text: String) {
        val item = outbox.edit(outboxID, text) ?: return
        onOutboxChanged()
        scope.launch { deliverOutbox(item) }
    }

    fun delete(outboxID: String) {
        if (outbox.delete(outboxID)) onOutboxChanged()
    }

    private suspend fun deliverOutbox(item: OutboxItem) {
        val running = state.value.timeline.isRunning
        val delivery = item.delivery ?: if (running) state.value.composer.delivery else null
        try {
            sender.send(item.text, item.files, item.skills, delivery, id = item.id)
            outbox.markSent(item.id)
            onOutboxChanged()
            onRefreshInbox()
            onNudge()
            onRefresh()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val message = e.message ?: "Could not send the prompt."
            outbox.markFailed(item.id, message)
            onOutboxChanged()
            state.update { it.copy(error = message) }
        }
    }

    private suspend fun dispatch(
        current: ChatUiState,
        outboxID: String,
        pendingID: String,
        text: String,
        wasRunning: Boolean,
        delivery: String?,
    ) {
        // A line that starts with a registered command is the command, not a
        // prompt that happens to contain a slash. It has to be decided before
        // the prompt is sent, because the command endpoint expands templates.
        val invocation = Commands.invocation(text, mentions.catalog())
        if (invocation != null) {
            runCommand(current, pendingID, text, invocation, wasRunning)
            return
        }

        val read = sender.readAttachments(current.composer.attachments)
        val picked = when (read) {
            is AttachmentRead.Ready -> read.files
            is AttachmentRead.Failed -> {
                val message = attachments.failureMessage(read.attachment, read.error)
                outbox.markFailed(outboxID, message)
                onOutboxChanged()
                fail(
                    pendingID = pendingID,
                    current = current,
                    text = text,
                    delivery = delivery,
                    message = message,
                )
                return
            }
        }
        val files: List<PromptFileDto> = picked + current.mention.attachedFiles.map(::mentionedFile)
        val skills: List<PromptSkillDto> = current.mention.attachedSkills.map(::mentionedSkill)
        outbox.updatePayload(outboxID, files, skills)
        outbox.markSending(outboxID)
        onOutboxChanged()

        try {
            sender.send(text, files, skills, delivery, id = outboxID)
            outbox.markSent(outboxID)
            onOutboxChanged()
            // A queued or steered prompt becomes an inbox row, so the local
            // bubble gives way to the server-owned row instead of duplicating it.
            if (delivery != null) state.update { it.withoutPendingSend(pendingID) }
            onRefreshInbox()
            onNudge()
            onRefresh()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val message = e.message ?: "Could not send the prompt."
            outbox.markFailed(outboxID, message)
            onOutboxChanged()
            fail(
                pendingID = pendingID,
                current = current,
                text = text,
                delivery = delivery,
                message = message,
            )
        }
    }

    /**
     * Runs a command through the command endpoint, or queues it while a turn
     * is running. The command endpoint takes no delivery field, so queueing
     * uses the prompt endpoint and lets the server expand it at turn end.
     */
    private suspend fun runCommand(
        current: ChatUiState,
        pendingID: String,
        text: String,
        invocation: CommandInvocation,
        wasRunning: Boolean,
    ) {
        val delivery = if (wasRunning) DELIVERY_QUEUE else null
        try {
            if (wasRunning) {
                sender.send(text, emptyList(), emptyList(), DELIVERY_QUEUE)
                onRefreshInbox()
            } else {
                api.runCommand(sessionID, invocation.name, invocation.arguments)
            }
            state.update { it.withoutPendingSend(pendingID) }
            onNudge()
            onRefresh()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            fail(
                pendingID = pendingID,
                current = current,
                text = text,
                delivery = delivery,
                message = e.message ?: "Could not run /${invocation.name}.",
            )
        }
    }

    private fun fail(
        pendingID: String,
        current: ChatUiState,
        text: String,
        delivery: String?,
        message: String,
    ) {
        state.update {
            it.restoreAfterFailedSend(
                text = text,
                attachments = current.composer.attachments,
                mentions = current.mention,
                delivery = delivery,
                message = message,
                pendingId = pendingID,
            )
        }
    }
}
