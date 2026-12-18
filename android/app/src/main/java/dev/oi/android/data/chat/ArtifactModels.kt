package dev.oi.android.data.chat

import dev.oi.android.data.remote.dto.ArtifactCommentDto
import dev.oi.android.data.remote.dto.ArtifactDto
import dev.oi.android.data.remote.dto.ArtifactVersionDto

/** Status values the server returns on an artifact. */
object ArtifactStatus {
    const val Draft = "draft"
    const val PendingReview = "pending_review"
    const val Approved = "approved"
    const val Rejected = "rejected"

    fun label(status: String): String = when (status) {
        PendingReview -> "Pending review"
        Approved -> "Approved"
        Rejected -> "Changes requested"
        Draft -> "Draft"
        else -> status.replace('_', ' ').ifBlank { "Unknown" }
    }
}

/** Artifact kinds, and the few renderer rules that depend on them. */
object ArtifactKinds {
    const val Plan = "plan"
    const val Walkthrough = "walkthrough"
    const val Diff = "diff"
    const val Diagram = "diagram"
    const val Image = "image"
    const val Html = "html"
    const val Text = "text"

    fun label(kind: String): String = when (kind) {
        Plan -> "Plan"
        Walkthrough -> "Walkthrough"
        Diff -> "Diff"
        Diagram -> "Diagram"
        Image -> "Image"
        Html -> "HTML"
        Text -> "Text"
        else -> kind.replace('_', ' ').ifBlank { "Artifact" }
    }

    fun usesMarkdown(kind: String): Boolean =
        kind == Plan || kind == Walkthrough || kind == Text

    fun supportsLineComments(kind: String): Boolean =
        kind == Plan || kind == Walkthrough || kind == Text || kind == Diff
}

object ArtifactDecision {
    const val Approve = "approve"
    const val Reject = "reject"
}

/** One artifact list load: the page plus the exact pending review count. */
data class ArtifactListSnapshot(
    val items: List<ArtifactDto>,
    val pendingReviewCount: Int,
)

/**
 * The artifacts state the chat screen carries.
 *
 * [revision] bumps on every artifact event. The artifacts screen watches it to
 * refresh the list and any open detail without owning a second stream.
 */
data class ArtifactsState(
    val items: List<ArtifactDto> = emptyList(),
    val pendingReviewCount: Int = 0,
    val loading: Boolean = false,
    val error: String? = null,
    val revision: Long = 0,
)

/** A line the user picked for a line comment. Lines are 1-based. */
data class SelectedLine(
    val lineStart: Int,
    val lineEnd: Int,
    val quote: String,
)

/** Decoded artifact bytes, ready for the renderer. */
sealed interface ArtifactContent {
    data class Text(val text: String) : ArtifactContent

    class Image(val bytes: ByteArray) : ArtifactContent {
        override fun equals(other: Any?): Boolean =
            this === other || (other is Image && bytes.contentEquals(other.bytes))

        override fun hashCode(): Int = bytes.contentHashCode()
    }

    class Svg(val bytes: ByteArray) : ArtifactContent {
        override fun equals(other: Any?): Boolean =
            this === other || (other is Svg && bytes.contentEquals(other.bytes))

        override fun hashCode(): Int = bytes.contentHashCode()
    }
}

/** Applies the stored media type after the content endpoint returns raw bytes. */
object ArtifactContentDecoder {

    fun decode(bytes: ByteArray, mediaType: String, kind: String): ArtifactContent {
        val type = mediaType.lowercase()
        if (kind == ArtifactKinds.Image || type.startsWith("image/")) {
            return if (type == "image/svg+xml" || looksLikeSvg(bytes)) {
                ArtifactContent.Svg(bytes)
            } else {
                ArtifactContent.Image(bytes)
            }
        }
        return ArtifactContent.Text(String(bytes, Charsets.UTF_8))
    }

    private fun looksLikeSvg(bytes: ByteArray): Boolean {
        val head = String(bytes.copyOfRange(0, minOf(bytes.size, 512)), Charsets.UTF_8)
            .trimStart()
            .lowercase()
        return head.startsWith("<svg") || (head.startsWith("<?xml") && head.contains("<svg"))
    }
}

/** Everything the artifact detail screen needs to render one artifact. */
data class ArtifactDetailState(
    val artifactID: String? = null,
    val artifact: ArtifactDto? = null,
    val versions: List<ArtifactVersionDto> = emptyList(),
    val comments: List<ArtifactCommentDto> = emptyList(),
    val content: ArtifactContent? = null,
    val loading: Boolean = true,
    val error: String? = null,
    val reviewInFlight: Boolean = false,
    val commentInFlight: Boolean = false,
)
