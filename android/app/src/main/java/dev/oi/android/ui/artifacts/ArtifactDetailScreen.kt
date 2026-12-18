package dev.oi.android.ui.artifacts

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.oi.android.data.chat.ArtifactContent
import dev.oi.android.data.chat.ArtifactDecision
import dev.oi.android.data.chat.ArtifactDetailState
import dev.oi.android.data.chat.ArtifactKinds
import dev.oi.android.data.chat.ArtifactStatus
import dev.oi.android.data.chat.SelectedLine
import dev.oi.android.data.remote.dto.ArtifactDto
import dev.oi.android.ui.components.Glyphs
import dev.oi.android.ui.components.StateMessage

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ArtifactDetailScreen(
    state: ArtifactDetailState,
    onBack: () -> Unit,
    onRefresh: () -> Unit,
    onAddComment: (body: String, lineStart: Int?, lineEnd: Int?, quote: String?) -> Unit,
    onDeleteComment: (String) -> Unit,
    onReview: (decision: String, note: String?) -> Unit,
    onDismissError: () -> Unit,
) {
    val artifact = state.artifact
    var pendingLine by remember { mutableStateOf<SelectedLine?>(null) }
    var pickLine by remember { mutableStateOf(false) }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Glyphs.Back, contentDescription = "Back to artifacts")
                    }
                },
                title = {
                    Text(
                        text = artifact?.title?.ifBlank { "Artifact" } ?: "Artifact",
                        style = MaterialTheme.typography.titleMedium,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                },
                actions = {
                    IconButton(onClick = onRefresh) {
                        Icon(Glyphs.Refresh, contentDescription = "Refresh artifact")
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
                artifact == null && state.loading -> Box(
                    modifier = Modifier.fillMaxSize(),
                    contentAlignment = Alignment.Center,
                ) { CircularProgressIndicator() }

                artifact == null -> StateMessage(
                    title = "Cannot load artifact",
                    body = state.error,
                    glyph = Glyphs.Alert,
                    actionLabel = "Try again",
                    onAction = onRefresh,
                )

                else -> ArtifactDetailList(
                    artifact = artifact,
                    state = state,
                    onDismissError = onDismissError,
                    onAddComment = onAddComment,
                    onDeleteComment = onDeleteComment,
                    onReview = onReview,
                    onLineTapped = { pendingLine = it },
                    onPickLine = { pickLine = true },
                )
            }
        }
    }

    if (pickLine) {
        val lines = (state.content as? ArtifactContent.Text)?.text?.lines().orEmpty()
        LineCommentSheet(
            initialLine = null,
            lines = lines,
            onDismiss = { pickLine = false },
            onSubmit = { line, body ->
                onAddComment(body, line.lineStart, line.lineEnd, line.quote)
                pickLine = false
            },
        )
    }
    pendingLine?.let { line ->
        LineCommentSheet(
            initialLine = line,
            lines = emptyList(),
            onDismiss = { pendingLine = null },
            onSubmit = { picked, body ->
                onAddComment(body, picked.lineStart, picked.lineEnd, picked.quote)
                pendingLine = null
            },
        )
    }
}

@Composable
private fun ArtifactDetailList(
    artifact: ArtifactDto,
    state: ArtifactDetailState,
    onDismissError: () -> Unit,
    onAddComment: (String, Int?, Int?, String?) -> Unit,
    onDeleteComment: (String) -> Unit,
    onReview: (String, String?) -> Unit,
    onLineTapped: (SelectedLine) -> Unit,
    onPickLine: () -> Unit,
) {
    val content = state.content
    val diffLines = remember(content, artifact.kind) {
        if (artifact.kind == ArtifactKinds.Diff && content is ArtifactContent.Text) {
            content.text.lines()
        } else {
            emptyList()
        }
    }

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        item(key = "header") { ArtifactHeader(artifact) }
        state.error?.let { message ->
            item(key = "error") { ArtifactErrorRow(message = message, onDismiss = onDismissError) }
        }
        artifactContent(artifact, content, state.loading, diffLines, onLineTapped, onPickLine)
        artifactComments(artifact, state, onDeleteComment, onAddComment)
        artifactReview(artifact, state.reviewInFlight, onReview)
    }
}

private fun LazyListScope.artifactContent(
    artifact: ArtifactDto,
    content: ArtifactContent?,
    loading: Boolean,
    diffLines: List<String>,
    onLineTapped: (SelectedLine) -> Unit,
    onPickLine: () -> Unit,
) {
    when {
        content == null && loading -> item(key = "content-loading") { ContentLoadingRow() }

        artifact.kind == ArtifactKinds.Diff && diffLines.isNotEmpty() -> {
            itemsIndexed(diffLines, key = { index, _ -> "diff-$index" }) { index, line ->
                DiffLineRow(
                    lineNumber = index + 1,
                    text = line,
                    onClick = {
                        onLineTapped(SelectedLine(index + 1, index + 1, line.take(MAX_QUOTE_CHARS)))
                    },
                )
            }
        }

        content != null -> item(key = "content") {
            ArtifactContentView(kind = artifact.kind, content = content)
        }
    }
    if (content is ArtifactContent.Text && ArtifactKinds.supportsLineComments(artifact.kind) &&
        artifact.kind != ArtifactKinds.Diff
    ) {
        item(key = "line-comment") {
            TextButton(onClick = onPickLine) { Text("Comment on a line") }
        }
    }
}

private fun LazyListScope.artifactComments(
    artifact: ArtifactDto,
    state: ArtifactDetailState,
    onDeleteComment: (String) -> Unit,
    onAddComment: (String, Int?, Int?, String?) -> Unit,
) {
    item(key = "comments-header") { CommentsHeader(artifact) }
    if (state.comments.isEmpty()) {
        item(key = "no-comments") {
            Text(
                text = "No comments yet.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
    items(state.comments, key = { it.id }) { comment ->
        CommentRow(
            comment = comment,
            onDelete = if (comment.submitted) null else ({ onDeleteComment(comment.id) }),
        )
    }
    item(key = "composer") {
        CommentComposer(
            enabled = !state.commentInFlight,
            inFlight = state.commentInFlight,
            onSubmit = { body -> onAddComment(body, null, null, null) },
        )
    }
}

private fun LazyListScope.artifactReview(
    artifact: ArtifactDto,
    inFlight: Boolean,
    onReview: (String, String?) -> Unit,
) {
    if (artifact.status == ArtifactStatus.PendingReview) {
        item(key = "review") {
            ReviewActions(
                inFlight = inFlight,
                onApprove = { onReview(ArtifactDecision.Approve, null) },
                onRequestChanges = { note -> onReview(ArtifactDecision.Reject, note) },
            )
        }
    }
}

@Composable
private fun ContentLoadingRow() {
    Row(
        modifier = Modifier.padding(vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
        Text(
            text = "Loading content…",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

private const val MAX_QUOTE_CHARS = 1000
