package dev.oi.android.ui.chat

import dev.oi.android.core.net.AlwaysOnlinePath
import dev.oi.android.core.net.NetworkPath
import dev.oi.android.core.net.ReconnectPolicy
import dev.oi.android.core.net.ServerContact
import dev.oi.android.core.net.StreamRunner
import dev.oi.android.data.remote.EventStream
import dev.oi.android.data.remote.StreamSignal
import dev.oi.android.data.remote.dto.StreamEventDto
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.merge

/**
 * Keeps the chat's event stream connected.
 *
 * The reconnect, watchdog, overflow and 401 rules live in [StreamRunner] so the
 * session list feed follows the same rules. This class only wires a chat
 * screen's callbacks and the network cues to them.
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
    path: NetworkPath = AlwaysOnlinePath,
    canRetry: () -> Boolean = { true },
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
        wake = merge(path.reroutes, ServerContact.answered),
        isOnline = path::isOnline,
        awaitOnline = path::awaitOnline,
        canRetry = canRetry,
    )

    fun start() = runner.start()

    fun restart() = runner.restart()

    fun stop() = runner.stop()
}
