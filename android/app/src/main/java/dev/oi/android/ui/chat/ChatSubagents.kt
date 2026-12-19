package dev.oi.android.ui.chat

import dev.oi.android.data.chat.Subagent
import dev.oi.android.data.chat.activeSubagents
import dev.oi.android.data.remote.OpenCodeApi

/** Loads the open session's active child agents from the server. */
class ChatSubagents(
    private val sessionID: String,
    private val api: OpenCodeApi,
) {
    suspend fun load(): List<Subagent> =
        api.children(sessionID)
            .map { child ->
                Subagent(
                    id = child.id,
                    agent = child.agent,
                    title = child.title,
                    state = child.state,
                )
            }
            .activeSubagents()
}
