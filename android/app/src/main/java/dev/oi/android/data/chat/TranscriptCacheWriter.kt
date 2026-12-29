package dev.oi.android.data.chat

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonObject

/**
 * Writes transcript pages one at a time, off the main thread.
 *
 * While a turn streams, writes are spaced at least [debounceMs] apart. A newer
 * page replaces a pending older one, so the file ends at the newest page that
 * arrived. [flush] and [close] write without waiting for the debounce.
 */
class TranscriptCacheWriter(
    private val cache: TranscriptCache,
    private val server: String,
    private val sessionID: String,
    private val debounceMs: Long = DEBOUNCE_MS,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val signals = Channel<Signal>(Channel.CONFLATED)
    private val lock = Any()
    private var pending: Pending? = null

    init {
        scope.launch {
            while (true) {
                val first = signals.receive()
                if (first == Signal.Close) {
                    writePending()
                    break
                }
                if (first == Signal.Debounced) {
                    val next = withTimeoutOrNull(debounceMs) { signals.receive() }
                    if (next == Signal.Close) {
                        writePending()
                        break
                    }
                }
                writePending()
            }
        }
    }

    fun offer(messages: List<JsonObject>, olderCursor: String?) {
        synchronized(lock) { pending = Pending(messages, olderCursor) }
        signals.trySend(Signal.Debounced)
    }

    /** Writes the newest pending page at once. */
    fun flush() {
        signals.trySend(Signal.Flush)
    }

    /** Writes the newest pending page and stops the writer. */
    fun close() {
        signals.trySend(Signal.Close)
    }

    private fun writePending() {
        val next = synchronized(lock) {
            val item = pending ?: return
            pending = null
            item
        }
        runCatching { cache.save(server, sessionID, next.messages, next.olderCursor) }
    }

    private data class Pending(val messages: List<JsonObject>, val olderCursor: String?)

    private enum class Signal { Debounced, Flush, Close }

    companion object {
        const val DEBOUNCE_MS = 500L
    }
}
