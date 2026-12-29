package dev.oi.android.data.chat

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex

/** What one sync request did. */
enum class SyncOutcome {
    /** This caller ran a fetch and it applied. */
    Applied,

    /** This caller ran a fetch and it failed. */
    Failed,

    /** A fetch was already running; one follow-up fetch is now queued. */
    Joined,
}

/**
 * Runs newest-window fetches for one screen one at a time.
 *
 * Every caller that wants fresh data — the screen resume, a stream reconnect,
 * an event resync, the poller — goes through this coordinator. While a fetch
 * runs, later requests join it and mark one follow-up fetch. Each fetch applies
 * its page to the state that is current when it lands, never a snapshot taken
 * before the request. An old answer therefore cannot overwrite a newer one.
 *
 * [fetch] must apply its result itself. The coordinator only decides how many
 * fetches run, not what they write.
 */
class ChatSync(private val fetch: suspend () -> Unit) {
    private val mutex = Mutex()
    private var dirty = false

    /**
     * Runs or joins one fetch.
     *
     * [onFailure] runs for each failed fetch started by this caller. A caller
     * that joins an already running fetch gets [SyncOutcome.Joined] and its
     * handler is not called.
     */
    suspend fun sync(onFailure: ((Throwable) -> Unit)? = null): SyncOutcome {
        if (!mutex.tryLock()) {
            dirty = true
            return SyncOutcome.Joined
        }
        return try {
            var outcome = SyncOutcome.Applied
            do {
                dirty = false
                outcome = try {
                    fetch()
                    SyncOutcome.Applied
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Throwable) {
                    onFailure?.invoke(e)
                    SyncOutcome.Failed
                }
            } while (dirty)
            outcome
        } finally {
            mutex.unlock()
        }
    }

    /** Fire-and-forget sync in [scope]. */
    fun request(scope: CoroutineScope, onFailure: ((Throwable) -> Unit)? = null) {
        scope.launch { sync(onFailure) }
    }
}
