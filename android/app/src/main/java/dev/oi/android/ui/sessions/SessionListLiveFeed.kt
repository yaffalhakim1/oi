package dev.oi.android.ui.sessions

import dev.oi.android.core.net.AlwaysOnlinePath
import dev.oi.android.core.net.NetworkPath
import dev.oi.android.core.net.ReconnectPolicy
import dev.oi.android.core.net.ServerContact
import dev.oi.android.core.net.StreamRunner
import dev.oi.android.data.remote.EventStream
import dev.oi.android.data.remote.dto.StreamEventDto
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.merge
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive

/**
 * Keeps the session list live.
 *
 * The feed is live-only and drops events for a slow consumer, so a reconnect
 * reloads the list once the new socket opens rather than trying to replay
 * what was missed. Backoff, the silence watchdog and the terminal 401 come
 * from [StreamRunner], shared with the chat screen.
 */
class SessionListLiveFeed(
    private val events: EventStream,
    private val scope: CoroutineScope,
    /** A turn started or finished in this session. */
    private val onTurnChanged: (sessionID: String, running: Boolean) -> Unit,
    /** Something that changes a session's place in the list: a rename, a create, a delete. */
    private val onSessionChanged: () -> Unit,
    /** The socket dropped or came back. */
    private val onConnectionChanged: (connected: Boolean) -> Unit,
    /** The socket came back, so anything emitted while it was down is gone. */
    private val onReconnect: () -> Unit,
    /** The token was refused; the app returns to the pair screen. */
    private val onUnauthorized: () -> Unit = {},
    policy: ReconnectPolicy = ReconnectPolicy(),
    path: NetworkPath = AlwaysOnlinePath,
    canRetry: () -> Boolean = { true },
) {
    private val runner = StreamRunner(
        scope = scope,
        flow = { events.subscribe() },
        onConnected = { onConnectionChanged(true) },
        onDisconnected = { onConnectionChanged(false) },
        onEvent = ::handle,
        onUnauthorized = {
            onConnectionChanged(false)
            onUnauthorized()
        },
        onReconnect = onReconnect,
        onExpired = {
            events.resetAfter()
            onReconnect()
        },
        policy = policy,
        wake = merge(path.reroutes, ServerContact.answered),
        isOnline = path::isOnline,
        awaitOnline = path::awaitOnline,
        canRetry = canRetry,
    )

    fun start() = runner.start()

    fun restart() = runner.restart()

    fun stop() = runner.stop()

    private fun handle(event: StreamEventDto) {
        when (event.type) {
            // The turn's lifecycle is what the "running" dot and the Running
            // filter are about.
            "session.execution.started" ->
                event.sessionID()?.let { onTurnChanged(it, true) }

            "session.execution.succeeded",
            "session.execution.failed",
            "session.execution.interrupted",
            -> event.sessionID()?.let { onTurnChanged(it, false) }

            // These change a session's title or existence, so the list has to
            // be re-read rather than patched: the ordering and the grouping
            // both depend on fields the event does not carry.
            "session.created",
            "session.renamed",
            "session.deleted",
            "session.moved",
            -> onSessionChanged()
        }
    }
}

/** The session an event is about. */
private fun StreamEventDto.sessionID(): String? =
    (data as? JsonObject)?.get("sessionID")?.jsonPrimitive?.contentOrNull
