package dev.oi.android.ui.artifacts

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.oi.android.data.chat.ArtifactKinds
import dev.oi.android.data.chat.ArtifactStatus
import dev.oi.android.data.remote.dto.ArtifactDto
import dev.oi.android.ui.components.Glyphs
import dev.oi.android.ui.components.StateMessage
import dev.oi.android.ui.components.StatusPill
import dev.oi.android.ui.components.panel
import dev.oi.android.ui.theme.CodeType
import dev.oi.android.ui.theme.extendedColors

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ArtifactListScreen(
    artifacts: List<ArtifactDto>,
    pendingReviewCount: Int,
    loading: Boolean,
    error: String?,
    onOpen: (String) -> Unit,
    onRefresh: () -> Unit,
    onBack: () -> Unit,
) {
    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Glyphs.Back, contentDescription = "Back to chat")
                    }
                },
                title = {
                    Column {
                        Text("Artifacts", style = MaterialTheme.typography.titleMedium)
                        if (pendingReviewCount > 0) {
                            Text(
                                text = "$pendingReviewCount pending review",
                                style = MaterialTheme.typography.labelSmall,
                                color = MaterialTheme.colorScheme.tertiary,
                            )
                        }
                    }
                },
                actions = {
                    IconButton(onClick = onRefresh) {
                        Icon(Glyphs.Refresh, contentDescription = "Refresh artifacts")
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(
                    containerColor = MaterialTheme.colorScheme.background,
                ),
            )
        },
    ) { innerPadding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
        ) {
            when {
                loading && artifacts.isEmpty() -> Box(
                    modifier = Modifier.fillMaxSize(),
                    contentAlignment = Alignment.Center,
                ) { CircularProgressIndicator() }

                error != null && artifacts.isEmpty() -> StateMessage(
                    title = "Cannot load artifacts",
                    body = error,
                    glyph = Glyphs.Alert,
                    actionLabel = "Try again",
                    onAction = onRefresh,
                )

                artifacts.isEmpty() -> StateMessage(
                    title = "No artifacts yet",
                    body = "Plans, diffs, diagrams and other artifacts from this session appear here.",
                    glyph = Glyphs.Document,
                )

                else -> LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    items(artifacts, key = { it.id }) { artifact ->
                        ArtifactRow(artifact = artifact, onClick = { onOpen(artifact.id) })
                    }
                }
            }
        }
    }
}

@Composable
private fun ArtifactRow(artifact: ArtifactDto, onClick: () -> Unit) {
    val scheme = MaterialTheme.colorScheme
    val summary = artifact.version?.summary.orEmpty()

    Column(
        modifier = Modifier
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
                text = ArtifactKinds.label(artifact.kind).uppercase(),
                style = MaterialTheme.typography.labelSmall,
                color = scheme.onSurfaceVariant,
            )
            StatusPill(
                text = ArtifactStatus.label(artifact.status),
                color = statusColor(artifact.status),
            )
            Spacer(Modifier.weight(1f))
            Text(
                text = "v${artifact.versionNumber}",
                style = CodeType.meta,
                color = scheme.onSurfaceVariant,
            )
        }

        Text(
            text = artifact.title.ifBlank { "Untitled artifact" },
            style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.Medium),
            color = scheme.onSurface,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )

        if (summary.isNotBlank()) {
            Text(
                text = summary,
                style = MaterialTheme.typography.bodySmall,
                color = scheme.onSurfaceVariant,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
        }

        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                text = "${artifact.comments} ${if (artifact.comments == 1) "comment" else "comments"}",
                style = MaterialTheme.typography.bodySmall,
                color = scheme.onSurfaceVariant,
            )
            if (artifact.unsubmittedComments > 0) {
                Text(
                    text = "${artifact.unsubmittedComments} open",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.tertiary,
                )
            }
        }
    }
}

@Composable
internal fun statusColor(status: String) = when (status) {
    ArtifactStatus.PendingReview -> MaterialTheme.colorScheme.tertiary
    ArtifactStatus.Approved -> MaterialTheme.extendedColors.success
    ArtifactStatus.Rejected -> MaterialTheme.colorScheme.error
    else -> MaterialTheme.colorScheme.onSurfaceVariant
}
