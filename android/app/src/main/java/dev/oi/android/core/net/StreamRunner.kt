package dev.oi.android.core.net

import dev.oi.android.data.remote.StreamSignal
import dev.oi.android.data.remote.dto.StreamEventDto
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Runs one event stream loop with backoff, watchdogs and a terminal 401.
 *
 * The feed can drop because of a network change, a dead tunnel that keeps TCP
 * open, or an expired cursor. Each case has its own recovery: backoff for a
 * drop, a reconnect after silence or a slow open, and a history reload after
 * expiry. A 401 is terminal because the token will not become valid by
 * retrying. The retry wait ends early when the network moves or the server
 * answers another request, and it waits for a network to return when the phone
 * has none.
 */
class StreamRunner(
    private val scope: CoroutineScope,
    private val flow: () -> Flow<StreamSignal>,
    private val onConnected: () -> Unit,
    private val onDisconnected: (String) -> Unit,
    private val onEvent: (StreamEventDto) -> Unit,
    private val onUnauthorized: () -> Unit,
    private val onReconnect: () -> Unit = {},
    private val onExpired: () -> Unit = {},
    private val policy: ReconnectPolicy = ReconnectPolicy(),
    private val watchdogMs: Long = WATCHDOG_MS,
    private val connectTimeoutMs: Long = CONNECT_TIMEOUT_MS,
    private val wake: Flow<Unit> = emptyFlow(),
    private val isOnline: () -> Boolean = { true },
    private val awaitOnline: suspend () -> Unit = {},
    private val canRetry: () -> Boolean = { true },
    private val now: () -> Long = { System.currentTimeMillis() },
) {
    private var job: Job? = null

    fun start() {
        job?.cancel()
        job = scope.launch {
            // The first open after start() counts as a reconnect: the pre-start
            // sync may have failed while the network woke up, and the open is
            // the signal that the server answers now.
            var reconnecting = true
            while (isActive) {
                val outcome = collectOne(
                    onOpened = {
                        policy.reset()
                        if (reconnecting) {
                            reconnecting = false
                            onReconnect()
                        }
                    },
                )
                if (!isActive || outcome == Outcome.Unauthorized) break
                reconnecting = true
                onDisconnected(reasonFor(outcome))
                if (outcome == Outcome.Expired) {
                    onExpired()
                    continue
                }
                // An overflow reconnects at once from the last durable cursor.
                if (outcome == Outcome.Overflow) continue
                if (!canRetry()) break
                val wait = waitBeforeRetry() ?: break
                if (!isActive) break
                withTimeoutOrNull(wait) { wake.first() }
            }
        }
    }

    /** Starts again from the first backoff step, for a manual retry. */
    fun restart() {
        policy.reset()
        start()
    }

    fun stop() {
        job?.cancel()
        job = null
    }

    /** Waits out the network gap and the backoff; null when no retry is allowed. */
    private suspend fun waitBeforeRetry(): Long? {
        if (!isOnline()) awaitOnline()
        if (!canRetry()) return null
        return policy.nextDelay()
    }

    private fun reasonFor(outcome: Outcome): String = when (outcome) {
        Outcome.Watchdog -> "No frames from the server."
        Outcome.ConnectTimeout -> "The server did not answer."
        Outcome.Overflow -> "The live queue overflowed; reconnecting."
        Outcome.Expired -> "The replay cursor expired; reloading history."
        else -> "Connection lost."
    }

    private suspend fun collectOne(onOpened: () -> Unit): Outcome = coroutineScope {
        var outcome = Outcome.Closed
        var unauthorized = false
        var opened = false
        var lastActivity = now()
        val collectJob = launch {
            try {
                flow().collect { signal ->
                    lastActivity = now()
                    when (signal) {
                        is StreamSignal.Connected -> {
                            opened = true
                            onOpened()
                            onConnected()
                        }

                        is StreamSignal.Disconnected -> {
                            outcome = Outcome.Closed
                            throw StopCollect(Outcome.Closed)
                        }

                        is StreamSignal.Event -> onEvent(signal.event)
                        is StreamSignal.Overflow -> throw StopCollect(Outcome.Overflow)
                        is StreamSignal.Expired -> throw StopCollect(Outcome.Expired)
                        is StreamSignal.Unauthorized -> {
                            unauthorized = true
                            throw StopCollect(Outcome.Unauthorized)
                        }
                    }
                }
            } catch (e: StopCollect) {
                outcome = e.outcome
            }
        }
        val poll = minOf(connectTimeoutMs, WATCHDOG_POLL_MS).coerceAtLeast(1L)
        while (collectJob.isActive) {
            val quiet = now() - lastActivity
            val limit = if (opened) watchdogMs else connectTimeoutMs
            if (quiet >= limit) {
                outcome = if (opened) Outcome.Watchdog else Outcome.ConnectTimeout
                break
            }
            // Wake as soon as the collector ends, not only on the next poll.
            withTimeoutOrNull(minOf(poll, limit - quiet).coerceAtLeast(1L)) { collectJob.join() }
        }
        collectJob.cancelAndJoin()
        if (unauthorized) {
            onDisconnected("Wrong token, or the pairing link expired.")
            onUnauthorized()
            Outcome.Unauthorized
        } else {
            outcome
        }
    }

    private class StopCollect(val outcome: Outcome) : Exception()

    private enum class Outcome { Closed, Watchdog, ConnectTimeout, Overflow, Expired, Unauthorized }

    companion object {
        const val WATCHDOG_MS = 45_000L
        const val CONNECT_TIMEOUT_MS = 4_500L
        private const val WATCHDOG_POLL_MS = 1_000L
    }
}
