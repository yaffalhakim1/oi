package dev.oi.android.ui.artifacts

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.oi.android.data.chat.ArtifactKinds
import dev.oi.android.data.chat.ArtifactStatus
import dev.oi.android.data.chat.ChatEntry
import dev.oi.android.ui.components.StatusPill
import dev.oi.android.ui.components.panel
import dev.oi.android.ui.theme.CodeType

/** Artifact card in the conversation timeline. Tapping opens the artifact detail. */
@Composable
internal fun ArtifactChatCard(
    entry: ChatEntry.Artifact,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val scheme = MaterialTheme.colorScheme
    val review = entry.status == ArtifactStatus.PendingReview

    Column(
        modifier = modifier
            .fillMaxWidth()
            .panel(
                fill = scheme.surfaceContainerHigh,
                border = scheme.outlineVariant.copy(alpha = 0.35f),
                shape = MaterialTheme.shapes.large,
            )
            .clickable(onClick = onClick)
            .padding(horizontal = 14.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = ArtifactKinds.label(entry.kind).uppercase(),
                style = MaterialTheme.typography.labelSmall,
                color = scheme.onSurfaceVariant,
            )
            StatusPill(
                text = ArtifactStatus.label(entry.status),
                color = statusColor(entry.status),
            )
            Spacer(Modifier.weight(1f))
            Text(
                text = "v${entry.version}",
                style = CodeType.meta,
                color = scheme.onSurfaceVariant,
            )
        }

        Text(
            text = entry.title.ifBlank { "Untitled artifact" },
            style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.Medium),
            color = scheme.onSurface,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )

        if (entry.summary.isNotBlank()) {
            Text(
                text = entry.summary,
                style = MaterialTheme.typography.bodySmall,
                color = scheme.onSurfaceVariant,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.End,
        ) {
            Text(
                text = if (review) "Review" else "Open",
                style = MaterialTheme.typography.labelLarge,
                color = scheme.primary,
            )
        }
    }
}
