package dev.oi.android.core.net

import java.util.concurrent.ThreadLocalRandom

/**
 * Backoff for a dropped event stream.
 *
 * A phone changes networks and a tunnel reconnects. Retrying every 1.5 s
 * hammers the server and drains the battery. The delay doubles from [baseMs]
 * up to [capMs] with jitter, and resets when a new socket opens.
 */
class ReconnectPolicy(
    private val baseMs: Long = BASE_MS,
    private val capMs: Long = CAP_MS,
    private val random: (Long) -> Long = { bound ->
        if (bound <= 1L) 0L else ThreadLocalRandom.current().nextLong(bound)
    },
) {
    private var attempt = 0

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
        val raw = if (attempt >= 30) capMs else minOf(capMs, baseMs shl attempt)
        attempt += 1
        val half = raw / 2
        if (half <= 0L) return raw
        val jitter = random(half + 1).coerceIn(0L, half)
        return half + jitter
    }

    companion object {
        const val BASE_MS = 500L
        const val CAP_MS = 15_000L
    }
}