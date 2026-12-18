package dev.oi.android.ui.artifacts

import androidx.activity.compose.BackHandler
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.oi.android.data.chat.ArtifactsState

/**
 * Hosts the artifact list and the open artifact detail.
 *
 * The list and the pending count come from the chat state. The detail state
 * lives here, and refreshes whenever an artifact event bumps [artifacts]'
 * revision.
 */
@Composable
internal fun ArtifactsScreen(
    viewModel: ArtifactsViewModel,
    artifacts: ArtifactsState,
    onRefreshArtifacts: () -> Unit,
    onReviewed: () -> Unit,
    onBack: () -> Unit,
) {
    val detail by viewModel.state.collectAsStateWithLifecycle()

    LaunchedEffect(artifacts.revision) {
        if (detail.artifactID != null) viewModel.refresh()
    }

    BackHandler {
        if (detail.artifactID != null) viewModel.close() else onBack()
    }

    if (detail.artifactID != null) {
        ArtifactDetailScreen(
            state = detail,
            onBack = viewModel::close,
            onRefresh = viewModel::refresh,
            onAddComment = viewModel::addComment,
            onDeleteComment = viewModel::deleteComment,
            onReview = { decision, note -> viewModel.review(decision, note, onReviewed) },
            onDismissError = viewModel::dismissError,
        )
    } else {
        ArtifactListScreen(
            artifacts = artifacts.items,
            pendingReviewCount = artifacts.pendingReviewCount,
            loading = artifacts.loading,
            error = artifacts.error,
            onOpen = viewModel::open,
            onRefresh = onRefreshArtifacts,
            onBack = onBack,
        )
    }
}
