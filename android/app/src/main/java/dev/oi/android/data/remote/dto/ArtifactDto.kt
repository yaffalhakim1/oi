package dev.oi.android.data.remote.dto

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement

/**
 * One artifact on the server.
 *
 * The API uses snake_case field names. The nested [version] is the current
 * version's metadata, which carries the media type and summary the renderer
 * needs before it asks for the bytes.
 */
@Serializable
data class ArtifactDto(
    val id: String = "",
    @SerialName("session_id") val sessionID: String = "",
    @SerialName("root_session_id") val rootSessionID: String = "",
    val kind: String = "",
    val title: String = "",
    val status: String = "",
    @SerialName("current_version") val currentVersion: Int = 0,
    @SerialName("created_ns") val createdNs: Long = 0,
    @SerialName("updated_ns") val updatedNs: Long = 0,
    val version: ArtifactVersionDto? = null,
    val comments: Int = 0,
    @SerialName("unsubmitted_comments") val unsubmittedComments: Int = 0,
) {
    val versionNumber: Int get() = version?.version?.takeIf { it > 0 } ?: currentVersion
}

@Serializable
data class ArtifactVersionDto(
    @SerialName("artifact_id") val artifactID: String = "",
    val version: Int = 0,
    @SerialName("media_type") val mediaType: String = "",
    val size: Long = 0,
    val summary: String = "",
    @SerialName("created_ns") val createdNs: Long = 0,
    @SerialName("created_by") val createdBy: String = "",
)

@Serializable
data class ArtifactCommentDto(
    val id: String = "",
    @SerialName("artifact_id") val artifactID: String = "",
    val version: Int = 0,
    @SerialName("line_start") val lineStart: Int = 0,
    @SerialName("line_end") val lineEnd: Int = 0,
    val quote: String = "",
    val body: String = "",
    val author: String = "",
    @SerialName("created_ns") val createdNs: Long = 0,
    val submitted: Boolean = false,
) {
    val isLineComment: Boolean get() = lineStart > 0 || lineEnd > 0
}

@Serializable
data class ArtifactReviewDto(
    val id: String = "",
    @SerialName("artifact_id") val artifactID: String = "",
    val version: Int = 0,
    val decision: String = "",
    val note: String = "",
    val author: String = "",
    @SerialName("created_ns") val createdNs: Long = 0,
    @SerialName("prompt_event_id") val promptEventID: String = "",
)

@Serializable
data class ArtifactPage(
    val artifacts: List<ArtifactDto> = emptyList(),
    @SerialName("next_before") val nextBefore: String? = null,
)

@Serializable
data class ArtifactVersionPage(
    val versions: List<ArtifactVersionDto> = emptyList(),
    @SerialName("next_before") val nextBefore: Int? = null,
)

@Serializable
data class ArtifactCommentPage(
    val comments: List<ArtifactCommentDto> = emptyList(),
    @SerialName("next_after") val nextAfter: String? = null,
)

@Serializable
data class ArtifactReviewResponse(
    val artifact: ArtifactDto = ArtifactDto(),
    val review: ArtifactReviewDto = ArtifactReviewDto(),
    val prompt: JsonElement? = null,
)

/** The metadata carried by an `artifact.updated` frame or an artifact notice. */
@Serializable
data class ArtifactUpdateDto(
    val action: String = "",
    @SerialName("artifact_id") val artifactID: String = "",
    val version: Int = 0,
    val status: String = "",
    val kind: String = "",
    val title: String = "",
    val summary: String = "",
    @SerialName("session_id") val sessionID: String = "",
)
