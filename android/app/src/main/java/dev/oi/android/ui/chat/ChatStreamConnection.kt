package dev.oi.android.ui.chat

import dev.oi.android.core.net.ReconnectPolicy
import dev.oi.android.core.net.StreamRunner
import dev.oi.android.data.remote.EventStream
import dev.oi.android.data.remote.StreamSignal
import dev.oi.android.data.remote.dto.StreamEventDto
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.emptyFlow

/**
 * Keeps the chat's event stream connected.
 *
 * The reconnect, watchdog, overflow and 401 rules live in [StreamRunner] so the
 * session list feed follows the same rules. This class only wires a chat
 * screen's callbacks to them.
 */
class ChatStreamConnection(
    private val events: EventStream,
    scope: CoroutineScope,
    onEvent: (StreamEventDto) -> Unit,
    onConnectionChanged: (connected: Boolean) -> Unit,
    onReconnect: () -> Unit,
    onUnauthorized: () -> Unit = {},
    onExpired: () -> Unit = {},
    policy: ReconnectPolicy = ReconnectPolicy(),
    flow: (() -> Flow<StreamSignal>)? = null,
    watchdogMs: Long = StreamRunner.WATCHDOG_MS,
) {
    private val runner = StreamRunner(
        scope = scope,
        flow = flow ?: { events.subscribe() },
        onConnected = { onConnectionChanged(true) },
        onDisconnected = { onConnectionChanged(false) },
        onEvent = onEvent,
        onUnauthorized = {
            onConnectionChanged(false)
            onUnauthorized()
        },
        onReconnect = onReconnect,
        onExpired = {
            events.resetAfter()
            onExpired()
            onReconnect()
        },
        policy = policy,
        watchdogMs = watchdogMs,
    )

    /** Test hook: unused when a real EventStream flow is supplied. */
    @Suppress("unused")
    private val unused = emptyFlow<StreamSignal>()

    fun start() = runner.start()

    fun stop() = runner.stop()
}
