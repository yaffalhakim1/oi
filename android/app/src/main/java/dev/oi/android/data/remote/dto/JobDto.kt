package dev.oi.android.data.remote.dto

import kotlinx.serialization.Serializable

/** One background job the session still runs. */
@Serializable
data class JobDto(
    val id: String = "",
    val kind: String = "",
    val status: String = "",
    val summary: String = "",
    val startedNs: Long = 0,
)