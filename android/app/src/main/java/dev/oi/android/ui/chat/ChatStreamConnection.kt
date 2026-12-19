package dev.oi.android.ui.chat

import dev.oi.android.data.remote.EventStream
import dev.oi.android.data.remote.StreamSignal
import dev.oi.android.data.remote.dto.StreamEventDto
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Keeps the event stream connected.
 *
 * The feed is live-only: anything emitted while the socket was down is gone.
 * A reconnect refreshes once the new socket opens, so the refresh sees the
 * network that is actually working.
 */
class ChatStreamConnection(
    private val events: EventStream,
    private val scope: CoroutineScope,
    private val onEvent: (StreamEventDto) -> Unit,
    private val onConnectionChanged: (connected: Boolean) -> Unit,
    private val onReconnect: () -> Unit,
) {

    private var job: Job? = null

    fun start() {
        job?.cancel()
        job = scope.launch {
            var reconnecting = false
            while (isActive) {
                events.subscribe().collect { signal ->
                    when (signal) {
                        is StreamSignal.Connected -> {
                            onConnectionChanged(true)
                            if (reconnecting) {
                                reconnecting = false
                                onReconnect()
                            }
                        }

                        is StreamSignal.Disconnected -> {
                            reconnecting = true
                            onConnectionChanged(false)
                        }

                        is StreamSignal.Event -> onEvent(signal.event)
                    }
                }
                if (!isActive) break
                reconnecting = true
                delay(RECONNECT_DELAY_MS)
            }
        }
    }

    fun stop() {
        job?.cancel()
        job = null
    }

    private companion object {
        const val RECONNECT_DELAY_MS = 1_500L
    }
}
