package dev.oi.android.data.chat

/**
 * One child agent of the open session.
 *
 * The child list is the server's view of the spawn tree; finished children
 * are omitted here because their report is already in the transcript.
 */
data class Subagent(
    val id: String,
    val agent: String,
    val title: String,
    val state: String,
) {
    val active: Boolean get() = state == StateQueued || state == StateRunning

    val label: String get() = agent.ifBlank { "sub-agent" }

    val statusLabel: String
        get() = when (state) {
            StateRunning -> "running"
            StateQueued -> "queued"
            else -> "done"
        }

    companion object {
        const val StateQueued = "queued"
        const val StateRunning = "running"
    }
}

/** The children that still need a chip: queued or running. */
fun List<Subagent>.activeSubagents(): List<Subagent> = filter { it.active }
