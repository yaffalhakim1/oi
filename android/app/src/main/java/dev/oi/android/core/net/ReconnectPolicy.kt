package dev.oi.android.core.net

import java.util.concurrent.ThreadLocalRandom

/**
 * Backoff for a dropped event stream.
 *
 * A phone changes networks and a tunnel reconnects. Retrying every 1.5 s
 * hammers the server and drains the battery, so the delay doubles from [baseMs]
 * up to [capMs] with jitter and resets when a new socket opens. During the
 * first [fastWindowMs] the delay stays under [fastMaxMs], because most drops
 * are a handoff that clears in a second or two.
 */
class ReconnectPolicy(
    private val baseMs: Long = BASE_MS,
    private val capMs: Long = CAP_MS,
    private val fastWindowMs: Long = FAST_WINDOW_MS,
    private val fastMaxMs: Long = FAST_MAX_MS,
    private val random: (Long) -> Long = { bound ->
        if (bound <= 1L) 0L else ThreadLocalRandom.current().nextLong(bound)
    },
    private val now: () -> Long = { System.currentTimeMillis() },
) {
    private var attempt = 0
    private var firstAt = 0L

    fun reset() {
        attempt = 0
    }

    /**
     * The wait before the next attempt, or null when the server rejected the
     * token. A 401 answers the same way forever, so the stream stops and the
     * app returns to the pair screen.
     */
    fun nextDelay(unauthorized: Boolean = false): Long? {
        if (unauthorized) return null
        val current = now()
        if (attempt == 0) firstAt = current
        val step = if (attempt >= 30) capMs else minOf(capMs, baseMs shl attempt)
        val raw = if (current - firstAt < fastWindowMs) minOf(step, fastMaxMs) else step
        attempt += 1
        val half = raw / 2
        if (half <= 0L) return raw
        val jitter = random(half + 1).coerceIn(0L, half)
        return half + jitter
    }

    companion object {
        const val BASE_MS = 500L
        const val CAP_MS = 15_000L
        const val FAST_WINDOW_MS = 15_000L
        const val FAST_MAX_MS = 2_000L
    }
}
