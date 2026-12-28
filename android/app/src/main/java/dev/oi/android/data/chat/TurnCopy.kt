package dev.oi.android.data.chat

/**
 * The text the copy button under a turn puts on the clipboard.
 *
 * Only prose is copied. Reasoning, tool inputs and tool output stay out: the
 * reader copies the answer, not the activity log around it.
 */
fun turnCopyText(entries: List<ChatEntry.Assistant>): String =
    entries
        .flatMap { entry -> entry.blocks.filterIsInstance<AssistantBlock.Text>() }
        .map { it.text.trim() }
        .filter { it.isNotEmpty() }
        .joinToString("\n\n")
