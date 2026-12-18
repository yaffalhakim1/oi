package dev.oi.android.ui.artifacts

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import dev.oi.android.data.chat.ArtifactKinds
import dev.oi.android.data.chat.ArtifactStatus
import dev.oi.android.data.remote.dto.ArtifactDto
import dev.oi.android.ui.components.Glyphs
import dev.oi.android.ui.components.StatusPill
import dev.oi.android.ui.components.panel
import dev.oi.android.ui.theme.CodeType
import dev.oi.android.ui.theme.extendedColors

@Composable
internal fun ArtifactHeader(artifact: ArtifactDto) {
    val scheme = MaterialTheme.colorScheme
    val summary = artifact.version?.summary.orEmpty()
    val size = artifact.version?.size ?: 0L

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .panel(
                fill = MaterialTheme.extendedColors.cardSurface,
                border = MaterialTheme.extendedColors.cardBorder.copy(alpha = 0.7f),
                shape = MaterialTheme.shapes.medium,
            )
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = ArtifactKinds.label(artifact.kind).uppercase(),
                style = MaterialTheme.typography.labelSmall,
                color = scheme.onSurfaceVariant,
            )
            StatusPill(
                text = ArtifactStatus.label(artifact.status),
                color = artifactStatusColor(artifact.status),
            )
            Spacer(Modifier.weight(1f))
            Text(
                text = "v${artifact.versionNumber}",
                style = CodeType.meta,
                color = scheme.onSurfaceVariant,
            )
        }
        if (summary.isNotBlank()) {
            Text(
                text = summary,
                style = MaterialTheme.typography.bodyMedium,
                color = scheme.onSurface,
            )
        }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(
                text = commentCountLabel(artifact.comments),
                style = MaterialTheme.typography.bodySmall,
                color = scheme.onSurfaceVariant,
            )
            if (artifact.unsubmittedComments > 0) {
                Text(
                    text = "${artifact.unsubmittedComments} open",
                    style = MaterialTheme.typography.bodySmall,
                    color = scheme.tertiary,
                )
            }
            if (size > 0) {
                Text(
                    text = formatSize(size),
                    style = CodeType.meta,
                    color = scheme.onSurfaceVariant,
                )
            }
        }
    }
}

@Composable
internal fun CommentsHeader(artifact: ArtifactDto) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            text = "Comments",
            style = MaterialTheme.typography.titleSmall,
            color = MaterialTheme.colorScheme.onSurface,
        )
        Text(
            text = artifact.comments.toString(),
            style = MaterialTheme.typography.labelSmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        if (artifact.unsubmittedComments > 0) {
            Text(
                text = "${artifact.unsubmittedComments} open",
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.tertiary,
            )
        }
    }
}

@Composable
internal fun ArtifactErrorRow(message: String, onDismiss: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(scheme.errorContainer, MaterialTheme.shapes.medium)
            .padding(start = 12.dp, end = 4.dp, top = 6.dp, bottom = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(
            imageVector = Glyphs.Alert,
            contentDescription = null,
            modifier = Modifier.size(16.dp),
            tint = scheme.onErrorContainer,
        )
        Text(
            text = message,
            style = MaterialTheme.typography.bodySmall,
            color = scheme.onErrorContainer,
            modifier = Modifier.weight(1f),
        )
        IconButton(onClick = onDismiss) {
            Icon(
                imageVector = Glyphs.Close,
                contentDescription = "Dismiss",
                modifier = Modifier.size(16.dp),
                tint = scheme.onErrorContainer,
            )
        }
    }
}

@Composable
internal fun ReviewActions(
    inFlight: Boolean,
    onApprove: () -> Unit,
    onRequestChanges: (String?) -> Unit,
) {
    var note by remember { mutableStateOf("") }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .panel(
                fill = MaterialTheme.extendedColors.cardSurface,
                border = MaterialTheme.extendedColors.cardBorder.copy(alpha = 0.7f),
                shape = MaterialTheme.shapes.medium,
            )
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Text(
            text = "Review",
            style = MaterialTheme.typography.titleSmall,
            color = MaterialTheme.colorScheme.onSurface,
        )
        OutlinedTextField(
            value = note,
            onValueChange = { note = it },
            modifier = Modifier.fillMaxWidth(),
            enabled = !inFlight,
            label = { Text("Note for request changes (optional)") },
            minLines = 2,
            maxLines = 5,
            textStyle = MaterialTheme.typography.bodyMedium,
        )
        if (inFlight) {
            SendingReviewRow()
        }
        Button(
            onClick = onApprove,
            enabled = !inFlight,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Text("Approve and continue")
        }
        OutlinedButton(
            onClick = { onRequestChanges(note.trim().takeIf { it.isNotEmpty() }) },
            enabled = !inFlight,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Text("Request changes")
        }
    }
}

@Composable
private fun SendingReviewRow() {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
        Text(
            text = "Sending review…",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@Composable
internal fun artifactStatusColor(status: String) = when (status) {
    ArtifactStatus.PendingReview -> MaterialTheme.colorScheme.tertiary
    ArtifactStatus.Approved -> MaterialTheme.extendedColors.success
    ArtifactStatus.Rejected -> MaterialTheme.colorScheme.error
    else -> MaterialTheme.colorScheme.onSurfaceVariant
}

internal fun commentCountLabel(count: Int): String =
    "$count ${if (count == 1) "comment" else "comments"}"

internal fun formatSize(bytes: Long): String = when {
    bytes < 1024 -> "$bytes B"
    bytes < 1024 * 1024 -> "%.1f KB".format(bytes / 1024.0)
    else -> "%.1f MB".format(bytes / (1024.0 * 1024.0))
}
