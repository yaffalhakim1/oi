package dev.oi.android.core.net

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** What the connection banner shows. */
enum class ConnectionStatus { Connected, Reconnecting, Offline }

/**
 * Decides when a dropped connection becomes visible.
 *
 * A stream drops for a moment on a network handoff, and a banner that flashes
 * for that moment reads as a broken app. The first seconds stay quiet
 * (`graceMs`). A retry that keeps failing shows Reconnecting, and after
 * `offlineGraceMs` with enough failed attempts, or `noNetworkGraceMs` with no
 * network at all, the state becomes Offline and offers a manual retry.
 */
class ConnectionGrace(
    private val graceMs: Long = GRACE_MS,
    private val offlineGraceMs: Long = OFFLINE_GRACE_MS,
    private val noNetworkGraceMs: Long = NO_NETWORK_GRACE_MS,
    private val offlineFailures: Int = OFFLINE_FAILURES,
) {
    private var lostAt: Long? = null
    private var failures = 0
    private var noNetwork = false

    fun connected(): ConnectionStatus {
        lostAt = null
        failures = 0
        noNetwork = false
        return ConnectionStatus.Connected
    }

    fun lost(now: Long, noNetwork: Boolean): ConnectionStatus {
        if (lostAt == null) lostAt = now
        failures += 1
        this.noNetwork = noNetwork
        return status(now)
    }

    /** The status at [now]; Connected while the grace period hides the gap. */
    fun status(now: Long): ConnectionStatus {
        val start = lostAt ?: return ConnectionStatus.Connected
        val elapsed = now - start
        return when {
            noNetwork && elapsed >= noNetworkGraceMs -> ConnectionStatus.Offline
            failures >= offlineFailures && elapsed >= offlineGraceMs -> ConnectionStatus.Offline
            elapsed >= graceMs -> ConnectionStatus.Reconnecting
            else -> ConnectionStatus.Connected
        }
    }

    /** How long until the next visible change, or null when no change is pending. */
    fun nextChangeMs(now: Long): Long? {
        val start = lostAt ?: return null
        if (status(now) == ConnectionStatus.Offline) return null
        val elapsed = now - start
        val deadlines = buildList {
            if (elapsed < graceMs) add(graceMs)
            if (noNetwork && elapsed < noNetworkGraceMs) add(noNetworkGraceMs)
            if (failures >= offlineFailures && elapsed < offlineGraceMs) add(offlineGraceMs)
        }
        return deadlines.minOrNull()?.let { (it - elapsed).coerceAtLeast(0L) }
    }

    private companion object {
        const val GRACE_MS = 2_000L
        const val OFFLINE_GRACE_MS = 12_000L
        const val NO_NETWORK_GRACE_MS = 4_000L
        const val OFFLINE_FAILURES = 2
    }
}

/** Keeps a view model's connection banner in step with the grace timers. */
class ConnectionWatcher(
    private val scope: CoroutineScope,
    private val grace: ConnectionGrace = ConnectionGrace(),
    private val now: () -> Long = { System.currentTimeMillis() },
    private val onChange: (ConnectionStatus) -> Unit = {},
) {
    private var timer: Job? = null
    private var last: ConnectionStatus? = ConnectionStatus.Connected

    fun connected() = publish(grace.connected())

    fun lost(noNetwork: Boolean) = publish(grace.lost(now(), noNetwork))

    /** The user asked to try again: show the retrying lone line at once. */
    fun retrying() {
        timer?.cancel()
        publish(ConnectionStatus.Reconnecting, schedule = false)
    }

    private fun publish(status: ConnectionStatus, schedule: Boolean = true) {
        if (status != last) {
            last = status
            onChange(status)
        }
        timer?.cancel()
        if (!schedule) return
        val wait = grace.nextChangeMs(now()) ?: return
        timer = scope.launch {
            delay(wait.coerceAtLeast(1L))
            publish(grace.status(now()))
        }
    }
}
