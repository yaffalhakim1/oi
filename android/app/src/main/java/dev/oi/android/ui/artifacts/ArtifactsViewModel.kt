package dev.oi.android.ui.artifacts

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import dev.oi.android.data.chat.ArtifactContent
import dev.oi.android.data.chat.ArtifactContentDecoder
import dev.oi.android.data.chat.ArtifactDetailState
import dev.oi.android.data.remote.ArtifactsApi
import dev.oi.android.data.remote.dto.ArtifactDto
import dev.oi.android.data.remote.dto.ArtifactVersionDto
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/**
 * Owns one open artifact: metadata, content, comments, and review actions.
 *
 * The artifact list and the pending review count stay in [ChatViewModel] so the
 * chat top bar can show them without opening this screen.
 */
class ArtifactsViewModel(
    private val api: ArtifactsApi,
) : ViewModel() {

    private val _state = MutableStateFlow(ArtifactDetailState(loading = false))
    val state: StateFlow<ArtifactDetailState> = _state.asStateFlow()

    fun open(id: String) {
        _state.value = ArtifactDetailState(artifactID = id, loading = true)
        viewModelScope.launch { load(id) }
    }

    fun close() {
        _state.value = ArtifactDetailState(loading = false)
    }

    fun refresh() {
        val id = _state.value.artifactID ?: return
        viewModelScope.launch {
            load(id)
        }
    }

    fun dismissError() {
        _state.update { it.copy(error = null) }
    }

    fun addComment(
        body: String,
        lineStart: Int? = null,
        lineEnd: Int? = null,
        quote: String? = null,
    ) {
        val current = _state.value
        val artifact = current.artifact ?: return
        val text = body.trim()
        if (text.isEmpty() || current.commentInFlight) return

        _state.update { it.copy(commentInFlight = true, error = null) }
        viewModelScope.launch {
            try {
                api.addComment(
                    artifactID = artifact.id,
                    version = artifact.versionNumber,
                    body = text,
                    lineStart = lineStart,
                    lineEnd = lineEnd,
                    quote = quote?.take(MAX_QUOTE_CHARS),
                )
                reloadAfterMutation(artifact.id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _state.update { it.copy(error = e.message ?: "Could not add the comment.") }
            } finally {
                if (_state.value.artifactID == artifact.id) {
                    _state.update { it.copy(commentInFlight = false) }
                }
            }
        }
    }

    fun deleteComment(commentID: String) {
        val current = _state.value
        val artifact = current.artifact ?: return
        if (current.commentInFlight) return

        _state.update { it.copy(commentInFlight = true, error = null) }
        viewModelScope.launch {
            try {
                api.deleteComment(artifact.id, commentID)
                reloadAfterMutation(artifact.id)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _state.update { it.copy(error = e.message ?: "Could not delete the comment.") }
            } finally {
                if (_state.value.artifactID == artifact.id) {
                    _state.update { it.copy(commentInFlight = false) }
                }
            }
        }
    }

    fun review(decision: String, note: String?, onReviewed: () -> Unit) {
        val current = _state.value
        val artifact = current.artifact ?: return
        if (current.reviewInFlight) return

        _state.update { it.copy(reviewInFlight = true, error = null) }
        viewModelScope.launch {
            var succeeded = false
            try {
                api.review(
                    artifactID = artifact.id,
                    version = artifact.versionNumber,
                    decision = decision,
                    note = note?.trim()?.takeIf { it.isNotEmpty() },
                    resume = true,
                    delivery = "queue",
                )
                reloadAfterMutation(artifact.id)
                succeeded = true
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                _state.update { it.copy(error = e.message ?: "Could not send the review.") }
            } finally {
                if (_state.value.artifactID == artifact.id) {
                    _state.update { it.copy(reviewInFlight = false) }
                }
            }
            if (succeeded) onReviewed()
        }
    }

    private suspend fun load(id: String) {
        try {
            val artifact = api.get(id)
            val version = artifact.versionNumber
            val versions = fetchVersions(id)
            val comments = api.comments(id, version = version, limit = ArtifactsApi.MAX_LIMIT).comments
            var contentError: String? = null
            val content = try {
                fetchContent(artifact)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                contentError = e.message ?: "Could not load the content."
                null
            }
            if (_state.value.artifactID != id) return
            _state.update {
                it.copy(
                    artifact = artifact,
                    versions = versions,
                    comments = comments,
                    content = content,
                    loading = false,
                    error = contentError,
                )
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (_state.value.artifactID != id) return
            _state.update {
                it.copy(loading = false, error = e.message ?: "Could not load the artifact.")
            }
        }
    }

    private suspend fun reloadAfterMutation(id: String) {
        try {
            val artifact = api.get(id)
            val comments = api.comments(id, version = artifact.versionNumber, limit = ArtifactsApi.MAX_LIMIT).comments
            val previous = _state.value
            val content = if (previous.artifact?.versionNumber != artifact.versionNumber || previous.content == null) {
                fetchContent(artifact)
            } else {
                previous.content
            }
            if (_state.value.artifactID != id) return
            _state.update {
                it.copy(
                    artifact = artifact,
                    comments = comments,
                    content = content,
                    loading = false,
                    error = null,
                )
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            _state.update { it.copy(error = e.message ?: "Could not refresh the artifact.") }
        }
    }

    private suspend fun fetchVersions(id: String): List<ArtifactVersionDto> =
        try {
            api.versions(id, limit = ARTIFACT_VERSION_PAGE).versions
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            emptyList()
        }

    private suspend fun fetchContent(artifact: ArtifactDto): ArtifactContent {
        val bytes = api.content(artifact.id, artifact.versionNumber)
        return ArtifactContentDecoder.decode(bytes, artifact.version?.mediaType.orEmpty(), artifact.kind)
    }

    private companion object {
        const val MAX_QUOTE_CHARS = 1000
        const val ARTIFACT_VERSION_PAGE = 20
    }
}
