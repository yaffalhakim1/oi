package dev.oi.android.ui.chat

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Reconciles the chat from the server while the screen is open.
 *
 * The SSE feed is the fast path, but a tunnel can keep TCP open after it stops
 * forwarding frames. The app would then show a running turn forever, because
 * no event ever arrives to end it. This loop is the safety net: it polls the
 * newest messages and the busy flag, so the turn settles even when the stream
 * is silent.
 *
 * The interval is short while a turn runs and long while the chat is idle.
 * Both the fetch and the interval are injectable so the scheduling can be
 * tested without a server.
 */
class ChatPoller(
    private val fetch: suspend (ChatTimelineState) -> ChatTimelineState?,
    private val intervalMs: (running: Boolean) -> Long = { running ->
        if (running) RUNNING_INTERVAL_MS else IDLE_INTERVAL_MS
    },
) {

    private var job: Job? = null
    private var wake: Channel<Unit>? = null

    fun start(
        scope: CoroutineScope,
        current: () -> ChatTimelineState,
        onTimeline: (ChatTimelineState) -> Unit,
    ) {
        if (job?.isActive == true) return
        val channel = Channel<Unit>(Channel.CONFLATED)
        wake = channel
        job = scope.launch {
            while (isActive) {
                withTimeoutOrNull(intervalMs(current().isRunning)) {
                    channel.receive()
                }
                if (!isActive) break
                val latest = try {
                    fetch(current())
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    null
                }
                if (latest != null) onTimeline(latest)
            }
        }
    }

    /** Runs the next poll now instead of waiting for the idle interval. */
    fun nudge() {
        wake?.trySend(Unit)
    }

    fun stop() {
        job?.cancel()
        job = null
        wake?.close()
        wake = null
    }

    companion object {
        /** While a turn runs the reply should appear without a visible delay. */
        const val RUNNING_INTERVAL_MS = 2_000L

        /** Idle polling catches turns started from another client. */
        const val IDLE_INTERVAL_MS = 10_000L
    }
}
