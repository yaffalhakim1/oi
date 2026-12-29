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
 * forwarding frames, and the network can still be waking up when the app
 * returns. This loop is the safety net. It polls at once on start, retries on a
 * short backoff after a failure until one succeeds, and returns to the idle
 * interval after that. The interval is short while a turn runs.
 */
class ChatPoller(
    /** Runs one poll. True means a poll applied and the state is in sync. */
    private val poll: suspend () -> Boolean,
    private val intervalMs: (running: Boolean) -> Long = { running ->
        if (running) RUNNING_INTERVAL_MS else IDLE_INTERVAL_MS
    },
    private val retryMs: (failures: Int) -> Long = { failures ->
        minOf(IDLE_INTERVAL_MS, RETRY_BASE_MS shl (failures - 1).coerceIn(0, 4))
    },
    private val isOnline: () -> Boolean = { true },
    private val awaitOnline: suspend () -> Unit = {},
) {

    private var job: Job? = null
    private var wake: Channel<Unit>? = null

    /** Starts polling. The first poll runs at once; [running] is read per wait. */
    fun start(scope: CoroutineScope, running: () -> Boolean = { false }) {
        if (job?.isActive == true) return
        val channel = Channel<Unit>(Channel.CONFLATED)
        wake = channel
        job = scope.launch {
            var failures = 0
            while (isActive) {
                if (!isOnline()) {
                    // No network: wait for one instead of burning retries.
                    awaitOnline()
                    failures = 0
                    if (!isActive) break
                }
                val ok = try {
                    poll()
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    false
                }
                failures = if (ok) 0 else failures + 1
                val wait = if (failures == 0) intervalMs(running()) else retryMs(failures)
                withTimeoutOrNull(wait) { channel.receive() }
            }
        }
    }

    /** Runs the next poll now instead of waiting. */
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

        /** First wait after a failed poll; doubles up to the idle interval. */
        const val RETRY_BASE_MS = 1_000L
    }
}
