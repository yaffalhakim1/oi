package dev.oi.android.core.net

import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow

/**
 * Tells waiting retries that the server has just answered a request.
 *
 * A dropped stream is often a dead tunnel that keeps TCP open. A normal HTTP
 * request that succeeds proves the path works now, so a stream retry stops
 * waiting and tries at once.
 */
object ServerContact {
    private val heard = MutableSharedFlow<Unit>(extraBufferCapacity = 8)

    /** Fires once for every answer the server gave. */
    val answered: Flow<Unit> = heard

    fun note() {
        heard.tryEmit(Unit)
    }
}
