package dev.oi.android.ui.components

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.oi.android.data.chat.DELIVERY_QUEUE
import dev.oi.android.data.chat.DELIVERY_STEER
import dev.oi.android.data.chat.MentionedFile
import dev.oi.android.data.files.FileReference
import dev.oi.android.ui.chat.ChatSelection
import dev.oi.android.ui.chat.MentionList
import dev.oi.android.ui.chat.MentionState
import dev.oi.android.ui.chat.MentionSuggestion
import dev.oi.android.ui.chat.PendingAttachment
import dev.oi.android.ui.theme.extendedColors

/**
 * The prompt field.
 *
 * `adjustResize` on the activity plus `imePadding` at the scaffold level keeps
 * this above the keyboard. Enter sends and Shift+Enter is not available on a
 * phone keyboard, so the field stays multiline with an explicit send button
 * instead of relying on the IME action alone.
 */
@Composable
fun ChatComposer(
    value: String,
    caret: Int,
    onValueChange: (String, Int) -> Unit,
    onSend: () -> Unit,
    onStop: () -> Unit,
    isRunning: Boolean,
    enabled: Boolean,
    selection: ChatSelection,
    selectionLabel: String,
    attachments: List<PendingAttachment>,
    onAttach: () -> Unit,
    onDetach: (PendingAttachment) -> Unit,
    onOpenSelector: () -> Unit,
    mention: MentionState,
    onPickMention: (MentionSuggestion) -> Unit,
    modifier: Modifier = Modifier,
    placeholder: String = "Ask oi…",
    /** How the next prompt is delivered while a turn is running. */
    delivery: String = DELIVERY_QUEUE,
    onDeliveryChange: (String) -> Unit = {},
    onRemoveMention: (MentionedFile) -> Unit = {},
    onOpenMention: (MentionedFile) -> Unit = {},
) {
    val canSend = enabled && (
        value.isNotBlank() ||
            attachments.isNotEmpty() ||
            mention.attachedFiles.isNotEmpty()
        )

    // The caret has to be known, because a mention is placed where it was
    // typed and the server is told which characters of the prompt it covers.
    var field by remember {
        mutableStateOf(TextFieldValue(value, TextRange(caret.coerceIn(0, value.length))))
    }
    LaunchedEffect(value, caret) {
        // The parent changes the text when a mention is chosen, and the caret
        // has to follow it. While the user is typing the two agree, so this
        // does not fight them.
        if (value != field.text || caret != field.selection.end) {
            field = TextFieldValue(value, TextRange(caret.coerceIn(0, value.length)))
        }
    }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .background(MaterialTheme.colorScheme.surface)
            .padding(horizontal = 14.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        // While a turn is running the prompt has somewhere to go. Saying which
        // is a decision the user should make, not one to infer from a count.
        if (isRunning) {
            DeliveryChoice(delivery = delivery, onDeliveryChange = onDeliveryChange)
        }

        if (attachments.isNotEmpty()) {
            AttachmentStrip(attachments = attachments, onDetach = onDetach)
        }

        if (mention.attachedFiles.isNotEmpty()) {
            MentionFileStrip(
                files = mention.attachedFiles,
                onOpen = onOpenMention,
                onRemove = onRemoveMention,
            )
        }

        if (!mention.isClosed) {
            MentionList(
                state = mention,
                onPick = onPickMention,
            )
        }

        Row(
            verticalAlignment = Alignment.Bottom,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Column(modifier = Modifier.weight(1f)) {
                OutlinedTextField(
                    value = field,
                    onValueChange = { updated ->
                        field = updated
                        onValueChange(updated.text, updated.selection.end)
                    },
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(min = 48.dp, max = 160.dp),
                    enabled = enabled,
                    placeholder = {
                        Text(
                            text = placeholder,
                            style = MaterialTheme.typography.bodyLarge,
                            color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.6f),
                        )
                    },
                    textStyle = MaterialTheme.typography.bodyLarge,
                    shape = MaterialTheme.shapes.extraLarge,
                    maxLines = 6,
                    keyboardOptions = KeyboardOptions(imeAction = ImeAction.Default),
                    keyboardActions = KeyboardActions(),
                    // Grey until it has the caret, then the page's own surface:
                    // the field says which of the two things on this bar is
                    // taking input, without a second outline to notice.
                    colors = OutlinedTextFieldDefaults.colors(
                        focusedBorderColor = MaterialTheme.colorScheme.outline,
                        unfocusedBorderColor = MaterialTheme.colorScheme.outlineVariant,
                        focusedContainerColor = MaterialTheme.colorScheme.surface,
                        unfocusedContainerColor = MaterialTheme.colorScheme.surfaceContainerLow,
                        cursorColor = MaterialTheme.extendedColors.brand,
                    ),
                )
            }

            Box(contentAlignment = Alignment.Center) {
                AnimatedContent(
                    targetState = isRunning,
                    transitionSpec = {
                        (fadeIn() + scaleIn(initialScale = 0.8f)) togetherWith
                            (fadeOut() + scaleOut(targetScale = 0.8f))
                    },
                    label = "send-stop",
                ) { running ->
                    if (running) {
                        // Send stays available while the agent works: the prompt is
                        // queued, and Stop is the separate action.
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            FilledIconButton(
                                onClick = onSend,
                                enabled = canSend,
                                modifier = Modifier.size(44.dp),
                                shape = CircleShape,
                                colors = IconButtonDefaults.filledIconButtonColors(
                                    containerColor = MaterialTheme.colorScheme.primary,
                                    contentColor = MaterialTheme.colorScheme.onPrimary,
                                    disabledContainerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
                                    disabledContentColor = MaterialTheme.colorScheme.onSurfaceVariant,
                                ),
                            ) {
                                Icon(
                                    imageVector = Glyphs.Send,
                                    contentDescription = "Queue prompt",
                                    modifier = Modifier.size(20.dp),
                                )
                            }
                            FilledIconButton(
                                onClick = onStop,
                                modifier = Modifier.size(44.dp),
                                shape = CircleShape,
                                colors = IconButtonDefaults.filledIconButtonColors(
                                    containerColor = MaterialTheme.colorScheme.errorContainer,
                                    contentColor = MaterialTheme.colorScheme.onErrorContainer,
                                ),
                            ) {
                                Icon(
                                    imageVector = Glyphs.Stop,
                                    contentDescription = "Stop the agent",
                                    modifier = Modifier.size(20.dp),
                                )
                            }
                        }
                    } else {
                        FilledIconButton(
                            onClick = onSend,
                            enabled = canSend,
                            modifier = Modifier.size(44.dp),
                            shape = CircleShape,
                            colors = IconButtonDefaults.filledIconButtonColors(
                                containerColor = MaterialTheme.colorScheme.primary,
                                contentColor = MaterialTheme.colorScheme.onPrimary,
                                // An empty field is not a disabled app: the button
                                // stays legible so it reads as "send", not as gone.
                                disabledContainerColor = MaterialTheme.colorScheme.surfaceContainerHigh,
                                disabledContentColor = MaterialTheme.colorScheme.onSurfaceVariant,
                            ),
                        ) {
                            Icon(
                                imageVector = Glyphs.Send,
                                contentDescription = "Send prompt",
                                modifier = Modifier.size(20.dp),
                            )
                        }
                    }
                }
            }
        }

        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            // Outlined rather than bare: at 32dp a glyph with no edge reads as
            // part of the field above it instead of a target of its own.
            Box(
                modifier = Modifier
                    .size(32.dp)
                    .border(
                        width = 1.dp,
                        color = MaterialTheme.colorScheme.outlineVariant,
                        shape = CircleShape,
                    )
                    .clickable(enabled = enabled && !isRunning, onClick = onAttach),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    imageVector = Glyphs.Add,
                    contentDescription = "Attach a file",
                    modifier = Modifier.size(16.dp),
                    tint = if (enabled && !isRunning) {
                        MaterialTheme.colorScheme.onSurfaceVariant
                    } else {
                        MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.4f)
                    },
                )
            }

            // One control rather than three chips: agent, model and effort are a
            // single decision about "who answers this", and the sheet shows all
            // three together so the trade-offs are visible at once.
            Row(
                modifier = Modifier
                    .weight(1f)
                    .panel(
                        fill = MaterialTheme.extendedColors.cardSurface,
                        border = MaterialTheme.colorScheme.outlineVariant,
                        shape = MaterialTheme.shapes.extraLarge,
                    )
                    .clickable(enabled = enabled && !isRunning, onClick = onOpenSelector)
                    .padding(horizontal = 14.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(
                    imageVector = Glyphs.Tune,
                    contentDescription = null,
                    modifier = Modifier.size(14.dp),
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Text(
                    text = selectionLabel,
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            if (selection.variant != null) {
                Text(
                    text = selection.variant.replaceFirstChar(Char::uppercaseChar),
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.7f),
                )
            }
        }
    }
}

/**
 * Queue or steer, while a turn is running.
 *
 * Queue holds the prompt until the turn finishes. Steer runs it at the next
 * step boundary, which is how a correction reaches a turn already in flight
 * instead of waiting behind it.
 */
@Composable
private fun DeliveryChoice(delivery: String, onDeliveryChange: (String) -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = "Send",
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.7f),
        )
        FilterChip(
            selected = delivery == DELIVERY_QUEUE,
            onClick = { onDeliveryChange(DELIVERY_QUEUE) },
            label = { Text("Queue", style = MaterialTheme.typography.labelSmall) },
        )
        FilterChip(
            selected = delivery == DELIVERY_STEER,
            onClick = { onDeliveryChange(DELIVERY_STEER) },
            label = { Text("Steer", style = MaterialTheme.typography.labelSmall) },
        )
        Text(
            text = if (delivery == DELIVERY_STEER) "reaches this turn" else "waits for this turn",
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.7f),
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
    }
}

/** A horizontal strip of queued files, each dismissible. */
@Composable
private fun AttachmentStrip(
    attachments: List<PendingAttachment>,
    onDetach: (PendingAttachment) -> Unit,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        attachments.forEach { attachment ->
            Row(
                modifier = Modifier
                    .widthIn(max = 180.dp)
                    .background(
                        MaterialTheme.extendedColors.cardSurface,
                        RoundedCornerShape(10.dp),
                    )
                    .padding(start = 10.dp, end = 4.dp, top = 4.dp, bottom = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Icon(
                    imageVector = Glyphs.Paperclip,
                    contentDescription = null,
                    modifier = Modifier.size(13.dp),
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Text(
                    text = attachment.name,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f, fill = false),
                )
                IconButton(
                    onClick = { onDetach(attachment) },
                    modifier = Modifier.size(22.dp),
                ) {
                    Icon(
                        imageVector = Glyphs.Close,
                        contentDescription = "Remove ${attachment.name}",
                        modifier = Modifier.size(12.dp),
                        tint = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
    }
}

/**
 * Chips for the `@` files in the draft.
 *
 * Tapping one opens the file viewer, and the close button takes the mention
 * out of the prompt.
 */
@Composable
private fun MentionFileStrip(
    files: List<MentionedFile>,
    onOpen: (MentionedFile) -> Unit,
    onRemove: (MentionedFile) -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        files.forEach { file ->
            val reference = remember(file.relativePath) { FileReference(path = file.relativePath) }
            FileChip(
                name = reference.name,
                typeLabel = reference.typeLabel,
                onClick = { onOpen(file) },
                onRemove = { onRemove(file) },
            )
        }
    }
}
