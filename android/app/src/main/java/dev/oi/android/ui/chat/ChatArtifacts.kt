package dev.oi.android.ui.chat

import dev.oi.android.data.chat.ArtifactListSnapshot
import dev.oi.android.data.chat.ArtifactStatus
import dev.oi.android.data.remote.ArtifactsApi

/**
 * Loads the active session's artifacts for the chat top bar.
 *
 * The list endpoint is paginated. When the first page is full, the pending
 * count is fetched separately so an old pending artifact is never missed.
 */
class ChatArtifacts(
    private val sessionID: String,
    private val api: ArtifactsApi,
) {

    suspend fun load(): ArtifactListSnapshot {
        val limit = ArtifactsApi.MAX_LIMIT
        val page = api.list(sessionID = sessionID, limit = limit)
        val pending = if (page.artifacts.size < limit) {
            page.artifacts.count { it.status == ArtifactStatus.PendingReview }
        } else {
            api.list(sessionID = sessionID, status = ArtifactStatus.PendingReview, limit = limit)
                .artifacts.size
        }
        return ArtifactListSnapshot(items = page.artifacts, pendingReviewCount = pending)
    }
}
