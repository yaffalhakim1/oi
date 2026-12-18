package dev.oi.android.ui.artifacts

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.oi.android.data.chat.SelectedLine
import dev.oi.android.data.remote.dto.ArtifactCommentDto
import dev.oi.android.ui.components.Glyphs
import dev.oi.android.ui.components.panel
import dev.oi.android.ui.theme.CodeType
import dev.oi.android.ui.theme.extendedColors

/** A general comment box shown at the bottom of every artifact. */
@Composable
internal fun CommentComposer(
    enabled: Boolean,
    inFlight: Boolean,
    onSubmit: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    var body by remember { mutableStateOf("") }

    Column(
        modifier = modifier
            .fillMaxWidth()
            .panel(
                fill = MaterialTheme.extendedColors.cardSurface,
                border = MaterialTheme.extendedColors.cardBorder.copy(alpha = 0.7f),
                shape = MaterialTheme.shapes.medium,
            )
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            text = "Add a comment",
            style = MaterialTheme.typography.titleSmall,
            color = MaterialTheme.colorScheme.onSurface,
        )
        OutlinedTextField(
            value = body,
            onValueChange = { body = it },
            modifier = Modifier.fillMaxWidth(),
            enabled = enabled,
            placeholder = { Text("Comment on this artifact") },
            minLines = 2,
            maxLines = 6,
            textStyle = MaterialTheme.typography.bodyMedium,
        )
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.End,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (inFlight) {
                CircularProgressIndicator(
                    modifier = Modifier
                        .padding(end = 10.dp)
                        .size(16.dp),
                    strokeWidth = 2.dp,
                )
            }
            Button(
                onClick = {
                    onSubmit(body.trim())
                    body = ""
                },
                enabled = enabled && body.isNotBlank(),
            ) {
                Text("Add comment")
            }
        }
    }
}

/** One comment, with its line anchor and quote when it has one. */
@Composable
internal fun CommentRow(
    comment: ArtifactCommentDto,
    onDelete: (() -> Unit)?,
    modifier: Modifier = Modifier,
) {
    val scheme = MaterialTheme.colorScheme

    Column(
        modifier = modifier
            .fillMaxWidth()
            .panel(
                fill = MaterialTheme.extendedColors.cardSurface,
                border = MaterialTheme.extendedColors.cardBorder.copy(alpha = 0.7f),
                shape = MaterialTheme.shapes.medium,
            )
            .padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = comment.author.ifBlank { "User" },
                style = MaterialTheme.typography.labelMedium,
                color = scheme.onSurface,
            )
            if (comment.isLineComment) {
                val start = comment.lineStart.coerceAtLeast(1)
                val end = comment.lineEnd.coerceAtLeast(start)
                Text(
                    text = if (end > start) "Lines $start-$end" else "Line $start",
                    style = CodeType.meta,
                    color = scheme.onSurfaceVariant,
                )
            }
            Spacer(Modifier.weight(1f))
            Text(
                text = if (comment.submitted) "Sent" else "Open",
                style = MaterialTheme.typography.labelSmall,
                color = if (comment.submitted) scheme.onSurfaceVariant else MaterialTheme.extendedColors.brand,
            )
            if (onDelete != null) {
                IconButton(onClick = onDelete, modifier = Modifier.size(30.dp)) {
                    Icon(
                        imageVector = Glyphs.Close,
                        contentDescription = "Delete comment",
                        modifier = Modifier.size(14.dp),
                        tint = scheme.onSurfaceVariant,
                    )
                }
            }
        }

        if (comment.quote.isNotBlank()) {
            Text(
                text = comment.quote,
                style = CodeType.block,
                color = scheme.onSurfaceVariant,
                maxLines = 3,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier
                    .fillMaxWidth()
                    .background(MaterialTheme.extendedColors.codeBackground, MaterialTheme.shapes.small)
                    .padding(8.dp),
            )
        }

        Text(
            text = comment.body,
            style = MaterialTheme.typography.bodyMedium,
            color = scheme.onSurface,
        )
    }
}

/**
 * The line comment flow.
 *
 * With an [initialLine] the sheet is a composer for that line. Without one it
 * first asks the user to pick a line from [lines].
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun LineCommentSheet(
    initialLine: SelectedLine?,
    lines: List<String>,
    onDismiss: () -> Unit,
    onSubmit: (SelectedLine, String) -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var selected by remember(initialLine) { mutableStateOf(initialLine) }

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
        containerColor = MaterialTheme.colorScheme.surface,
    ) {
        val line = selected
        if (line == null) {
            LinePickerContent(
                lines = lines,
                onPick = { selected = it },
            )
        } else {
            LineCommentForm(
                line = line,
                onCancel = onDismiss,
                onSubmit = { body -> onSubmit(line, body) },
            )
        }
    }
}

@Composable
private fun LinePickerContent(
    lines: List<String>,
    onPick: (SelectedLine) -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp),
    ) {
        Text(
            text = "Comment on a line",
            style = MaterialTheme.typography.titleLarge,
            color = MaterialTheme.colorScheme.onSurface,
        )
        Text(
            text = "Tap a line to comment on it.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.padding(top = 4.dp, bottom = 12.dp),
        )
        LazyColumn(
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(max = 460.dp),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            itemsIndexed(lines) { index, line ->
                val number = index + 1
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clickable {
                            onPick(SelectedLine(number, number, line.take(MAX_QUOTE_CHARS)))
                        }
                        .padding(horizontal = 4.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.Top,
                ) {
                    Text(
                        text = number.toString(),
                        style = CodeType.meta,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.width(36.dp),
                    )
                    Text(
                        text = line.ifEmpty { " " },
                        style = CodeType.block,
                        color = MaterialTheme.colorScheme.onSurface,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.weight(1f),
                    )
                }
            }
            item { Spacer(Modifier.height(16.dp)) }
        }
    }
}

@Composable
private fun LineCommentForm(
    line: SelectedLine,
    onCancel: () -> Unit,
    onSubmit: (String) -> Unit,
) {
    var body by remember { mutableStateOf("") }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 20.dp)
            .padding(bottom = 20.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text(
            text = if (line.lineEnd > line.lineStart) {
                "Comment on lines ${line.lineStart}-${line.lineEnd}"
            } else {
                "Comment on line ${line.lineStart}"
            },
            style = MaterialTheme.typography.titleLarge,
            color = MaterialTheme.colorScheme.onSurface,
        )
        Text(
            text = line.quote,
            style = CodeType.block,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            maxLines = 4,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier
                .fillMaxWidth()
                .background(MaterialTheme.extendedColors.codeBackground, MaterialTheme.shapes.small)
                .padding(10.dp),
        )
        OutlinedTextField(
            value = body,
            onValueChange = { body = it },
            modifier = Modifier.fillMaxWidth(),
            placeholder = { Text("What should change?") },
            minLines = 3,
            maxLines = 6,
            textStyle = MaterialTheme.typography.bodyMedium,
        )
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.End,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TextButton(onClick = onCancel) {
                Text("Cancel")
            }
            Button(
                onClick = { onSubmit(body.trim()) },
                enabled = body.isNotBlank(),
            ) {
                Text("Add comment")
            }
        }
    }
}

private const val MAX_QUOTE_CHARS = 1000
