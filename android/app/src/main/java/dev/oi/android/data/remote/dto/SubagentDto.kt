package dev.oi.android.data.remote.dto

/** One child session returned by `GET /v1/sessions/{id}/children`. */
data class SubagentDto(
    val id: String = "",
    val agent: String = "",
    val title: String = "",
    val state: String = "done",
)
