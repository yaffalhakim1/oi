package dev.oi.android.ui.components

import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import dev.oi.android.data.chat.AssistantBlock
import dev.oi.android.data.chat.turnCopyText
import dev.oi.android.data.chat.ChatEntry
import dev.oi.android.data.chat.NoticeKind
import dev.oi.android.data.files.FileReference
import dev.oi.android.data.remote.dto.FormDto
import dev.oi.android.ui.markdown.MarkdownText
import dev.oi.android.ui.theme.extendedColors
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull

/**
 * A user turn. Right-aligned and tonally filled so the conversation's authorship
 * is readable at a glance without avatars competing for attention.
 *
 * The text goes through the same markdown renderer as a reply, because the
 * server stores a message exactly as it was sent: a picture the user attached
 * comes back as an inline `data:` image in the text, and a message that was
 * rendered as one flat string showed nothing but the literal word "image".
 */
@Composable
fun UserMessage(
    entry: ChatEntry.User,
    modifier: Modifier = Modifier,
    onOpenFile: (FileReference) -> Unit = {},
) {
    Column(
        modifier = modifier.fillMaxWidth(),
        horizontalAlignment = Alignment.End,
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        if (entry.files.isNotEmpty()) {
            Column(
                horizontalAlignment = Alignment.End,
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                entry.files.forEach { file ->
                    val reference = file.reference
                    FileChip(
                        name = file.name,
                        typeLabel = file.typeLabel,
                        onClick = reference?.let { ref -> { onOpenFile(ref) } },
                    )
                }
            }
        }
        Box(
            modifier = Modifier
                .widthIn(max = 320.dp)
                // One corner squared: 16dp everywhere is a card, and the tight
                // top-right is what makes it read as something spoken by the
                // person on this side of the conversation.
                .background(
                    MaterialTheme.extendedColors.userBubble,
                    RoundedCornerShape(
                        topStart = 16.dp,
                        topEnd = 4.dp,
                        bottomEnd = 16.dp,
                        bottomStart = 16.dp,
                    ),
                )
                .padding(horizontal = 16.dp, vertical = 12.dp),
        ) {
            MarkdownText(
                markdown = entry.text,
                style = MaterialTheme.typography.bodyLarge,
                color = MaterialTheme.extendedColors.userBubbleText,
                onOpenFile = onOpenFile,
            )
        }
        if (entry.pending) {
            Text(
                text = "Sending…",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(end = 4.dp),
            )
        }
    }
}

/**
 * An assistant turn.
 *
 * A turn arrives as several messages, one per step, and this renders them as a
 * single card: consecutive reasoning and tool blocks become rows separated by a
 * hairline, with prose between them. A run of ten tool calls used to be ten
 * bordered panels filling the screen; as one card it reads as the activity log
 * it actually is, and the prose stays the thing you read.
 */
@Composable
fun AssistantMessage(
    entries: List<ChatEntry.Assistant>,
    onToggleReasoning: (messageID: String, ordinal: Int) -> Unit,
    modifier: Modifier = Modifier,
    /** Whether a question from this turn can still be answered, and how. */
    questionAnswer: QuestionAnswering? = null,
    /** Whether the token count line is shown under the turn. */
    showUsage: Boolean = true,
    onOpenFile: (FileReference) -> Unit = {},
) {
    // One card for the whole run: rows carry the dividers.
    val rows = remember(entries) { entries.flatMap { it.blocks } }
    val anyStreaming = entries.any { it.isStreaming }

    Column(
        modifier = modifier.fillMaxWidth(),
        // 12dp between a card and the prose around it. At 2dp the card looked
        // glued to the paragraph; at 8dp it was still tight against a card that
        // follows prose. Dividers live *inside* the activity card only.
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (rows.isEmpty() && anyStreaming) {
            ThinkingRow()
        }

        val groups = remember(rows) { groupBlocks(rows) }
        groups.forEach { group ->
            when (group) {
                is BlockGroup.Text -> TextBlock(group.block, onOpenFile)
                is BlockGroup.Activity -> ActivityCard(
                    blocks = group.blocks,
                    onToggleReasoning = onToggleReasoning,
                    onOpenFile = onOpenFile,
                )
                is BlockGroup.Question -> {
                    val prompt = group.block.question ?: return@forEach
                    QuestionPromptCard(
                        tool = group.block,
                        prompt = prompt,
                        answerable = questionAnswer?.canAnswer(group.block) == true,
                        onAnswer = { answer -> questionAnswer?.answer(group.block, answer) },
                        onDismiss = questionAnswer?.takeIf { it.canDismiss(group.block) }?.let {
                            { -> it.dismiss(group.block) }
                        },
                    )
                }
            }
        }

        entries.forEach { entry ->
            entry.errorText?.let { message -> ErrorRow(message) }
        }
        UsageLine(entries, visible = showUsage)
        val copyText = remember(entries) { turnCopyText(entries) }
        if (copyText.isNotBlank()) {
            Row(modifier = Modifier.fillMaxWidth()) {
                CopyAction(text = copyText)
            }
        }
    }
}

/** Token usage of the finished steps in one assistant run. */
@Composable
private fun UsageLine(entries: List<ChatEntry.Assistant>, visible: Boolean) {
    if (!visible) return
    val total = entries.mapNotNull { it.usage }.sumOf { it.total }
    if (total <= 0L) return
    val input = entries.mapNotNull { it.usage }.sumOf { it.input }
    val output = entries.mapNotNull { it.usage }.sumOf { it.output }
    Text(
        text = "$input in · $output out",
        style = MaterialTheme.typography.labelSmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.7f),
        modifier = Modifier.padding(start = 2.dp, top = 2.dp),
    )
}

/**
 * A step that stopped.
 *
 * The disc is filled and the label is the loudest text in the transcript on
 * purpose: everything else in this column is work that finished, and the one
 * thing a reader must not scroll past is the thing that did not.
 */
@Composable
private fun ErrorRow(message: String) {
    val scheme = MaterialTheme.colorScheme

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .panel(
                fill = scheme.errorContainer,
                border = scheme.error.copy(alpha = 0.25f),
                shape = MaterialTheme.shapes.medium,
            )
            .padding(horizontal = 14.dp, vertical = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Box(
            modifier = Modifier
                .size(24.dp)
                .background(scheme.error, CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = Glyphs.Alert,
                contentDescription = null,
                modifier = Modifier.size(14.dp),
                tint = scheme.onError,
            )
        }
        Text(
            text = message,
            style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.Medium),
            color = scheme.onErrorContainer,
        )
    }
}

/**
 * How a question drawn from a tool call is answered.
 *
 * The card renders from the tool arguments, but the server only accepts an
 * answer through a form. This is the join between the two: it decides whether a
 * form is pending for this question and submits the choice to it.
 */
interface QuestionAnswering {
    /** Whether this question still has a pending form to answer. */
    fun canAnswer(tool: AssistantBlock.Tool): Boolean

    /** Submits the chosen option labels. */
    fun answer(tool: AssistantBlock.Tool, labels: List<String>)

    /** Whether the question can be dismissed instead of answered. */
    fun canDismiss(tool: AssistantBlock.Tool): Boolean = false

    /** Dismisses the question, with optional feedback for the model. */
    fun dismiss(tool: AssistantBlock.Tool, message: String? = null) {}
}

/**
 * Whether this pending form is already on screen as a question card.
 *
 * A `question` tool draws itself from its own arguments, and its form is the
 * thing that accepts the answer. The form is deliberately *not* drawn as a
 * second card: that would show the same question twice, once read-only and once
 * as a form, which is how a user ends up answering the copy that does not
 * matter.
 *
 * A form the agent raised for anything else — a permission prompt, an
 * interactive auth challenge — has no tool call behind it and still needs the
 * generic card.
 */
internal fun FormDto.isQuestionCard(): Boolean =
    metadata?.get("tool")?.let { it is JsonPrimitive && it.contentOrNull == "question" } == true

/** One renderable run: prose, a card of activity rows, or a question. */
private sealed interface BlockGroup {
    data class Text(val block: AssistantBlock.Text) : BlockGroup
    data class Activity(val blocks: List<AssistantBlock>) : BlockGroup

    /** A question gets its own card, out of the activity stack. */
    data class Question(val block: AssistantBlock.Tool) : BlockGroup
}

/**
 * Folds the block list into prose and activity runs.
 *
 * A `question` block breaks the run: it is interactive and gets its own card, so
 * folding it into an activity stack would bury the thing that needs an answer.
 * That is what made a question render as a collapsed tool row whose body was the
 * raw arguments.
 */
private fun groupBlocks(blocks: List<AssistantBlock>): List<BlockGroup> {
    val groups = mutableListOf<BlockGroup>()
    val activity = mutableListOf<AssistantBlock>()

    fun flush() {
        if (activity.isNotEmpty()) {
            groups += BlockGroup.Activity(activity.toList())
            activity.clear()
        }
    }

    blocks.forEach { block ->
        when (block) {
            is AssistantBlock.Text -> {
                flush()
                groups += BlockGroup.Text(block)
            }

            is AssistantBlock.Tool -> if (block.question != null) {
                flush()
                groups += BlockGroup.Question(block)
            } else {
                activity += block
            }

            is AssistantBlock.Reasoning -> activity += block
        }
    }
    flush()
    return groups
}

@Composable
private fun TextBlock(block: AssistantBlock.Text, onOpenFile: (FileReference) -> Unit) {
    MarkdownText(
        markdown = block.text,
        modifier = Modifier.padding(vertical = 2.dp),
        streaming = block.streaming,
        onOpenFile = onOpenFile,
    )
}

/**
 * The activity rows of a run.
 *
 * One card per row, not one card for the run. A hairline inside a single panel
 * made six steps read as a table of contents, and it left the row still running
 * looking exactly like the five that had already finished — the one distinction
 * this list exists to carry.
 */
@Composable
private fun ActivityCard(
    blocks: List<AssistantBlock>,
    onToggleReasoning: (String, Int) -> Unit,
    onOpenFile: (FileReference) -> Unit,
) {
    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        blocks.forEach { block ->
            when (block) {
                is AssistantBlock.Reasoning -> ActivityRowCard {
                    ReasoningRow(block, onToggleReasoning, onOpenFile)
                }

                is AssistantBlock.Tool -> ActivityRowCard { ToolRow(block) }
                is AssistantBlock.Text -> Unit
            }
        }
    }
}

/**
 * The surface one activity row sits on.
 *
 * Horizontal padding only: the row's own vertical padding sets its height, so the
 * card adds a frame rather than air, and a run of steps stays a compact log.
 */
@Composable
private fun ActivityRowCard(content: @Composable () -> Unit) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .panel(
                fill = MaterialTheme.extendedColors.cardSurface,
                border = MaterialTheme.extendedColors.cardBorder.copy(alpha = 0.7f),
                shape = MaterialTheme.shapes.medium,
            )
            .padding(horizontal = 14.dp, vertical = 2.dp),
    ) {
        content()
    }
}

@Composable
private fun ReasoningRow(
    block: AssistantBlock.Reasoning,
    onToggle: (String, Int) -> Unit,
    onOpenFile: (FileReference) -> Unit,
) {
    val label = if (block.streaming) "Thinking…" else "Thought process"
    DisclosureRow(
        title = label,
        expanded = block.expanded,
        onToggle = { onToggle(block.messageID, block.ordinal) },
        leading = {
            Icon(
                imageVector = Glyphs.Sparkle,
                contentDescription = null,
                modifier = Modifier.size(16.dp),
                tint = MaterialTheme.colorScheme.tertiary,
            )
        },
    ) {
        MarkdownText(
            markdown = block.text,
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            streaming = block.streaming,
            onOpenFile = onOpenFile,
        )
    }
}

@Composable
private fun ThinkingRow() {
    Row(
        modifier = Modifier.padding(vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        val dot = MaterialTheme.colorScheme.primary
        repeat(3) { index ->
            val alpha by animateColorAsState(
                targetValue = if (index == 0) dot else dot.copy(alpha = 0.35f),
                label = "thinking-dot-$index",
            )
            Box(
                modifier = Modifier
                    .size(6.dp)
                    .background(alpha, CircleShape),
            )
        }
        Text(
            text = "Working",
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/** System documents, shell commands and compaction, each in its own shape. */
@Composable
fun NoticeMessage(
    entry: ChatEntry.Notice,
    modifier: Modifier = Modifier,
) {
    when (entry.kind) {
        // A system message is a document the server injected — a tool catalog, a
        // rule set. It gets its own row, collapsed and labelled by its own
        // heading, rather than a centred wall of small text.
        NoticeKind.System -> SystemNotice(text = entry.text, modifier = modifier)

        NoticeKind.Shell -> ShellNotice(entry.text, modifier)

        NoticeKind.Skill -> QuietNotice(
            label = "Skill",
            text = entry.text,
            tint = MaterialTheme.colorScheme.tertiary,
            modifier = modifier,
        )

        NoticeKind.Compaction -> QuietNotice(
            label = "Context",
            text = entry.text,
            tint = MaterialTheme.colorScheme.secondary,
            modifier = modifier,
        )
    }
}

/** A one-line note: a skill that was applied, or a compaction that happened. */
@Composable
private fun QuietNotice(
    label: String,
    text: String,
    tint: Color,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .padding(vertical = 4.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            text = label.uppercase(),
            style = MaterialTheme.typography.labelSmall,
            color = tint,
            textAlign = TextAlign.Center,
        )
        if (text.isNotBlank()) {
            Text(
                text = text,
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = TextAlign.Center,
                modifier = Modifier.padding(horizontal = 24.dp),
            )
        }
    }
}

/** The output of a shell call, as a code surface under a quiet label. */
@Composable
private fun ShellNotice(text: String, modifier: Modifier = Modifier) {
    Column(
        modifier = modifier
            .fillMaxWidth()
            .padding(vertical = 4.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(
            text = "SHELL",
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.secondary,
            textAlign = TextAlign.Center,
        )
        CodeBlock(text = text, label = null)
    }
}
