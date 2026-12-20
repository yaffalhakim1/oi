package dev.oi.android.ui.chat

import dev.oi.android.core.net.ReconnectPolicy
import dev.oi.android.core.net.ServerConnection
import dev.oi.android.data.remote.EventStream
import dev.oi.android.data.remote.StreamSignal
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.atomic.AtomicInteger

class ChatStreamConnectionTest {

    private val events = EventStream(ServerConnection("http://localhost", "x"))

    @Test
    fun `a 401 stops the stream and reports it once`() = runBlocking {
        val calls = AtomicInteger()
        var unauthorized = 0
        val connection = ChatStreamConnection(
            events = events,
            scope = this,
            onEvent = {},
            onConnectionChanged = {},
            onReconnect = {},
            onUnauthorized = { unauthorized += 1 },
            policy = ReconnectPolicy(random = { 0L }),
            flow = {
                calls.incrementAndGet()
                flowOf(StreamSignal.Unauthorized)
            },
        )
        connection.start()
        delay(200)
        connection.stop()
        assertEquals(1, calls.get())
        assertEquals(1, unauthorized)
    }

    @Test
    fun `an expired cursor reloads history and reconnects`() = runBlocking {
        val calls = AtomicInteger()
        var expired = 0
        val connection = ChatStreamConnection(
            events = events,
            scope = this,
            onEvent = {},
            onConnectionChanged = {},
            onReconnect = {},
            onExpired = { expired += 1 },
            policy = ReconnectPolicy(baseMs = 1, capMs = 2, random = { 0L }),
            flow = {
                if (calls.incrementAndGet() == 1) {
                    flowOf(StreamSignal.Expired)
                } else {
                    flow { awaitCancellation() }
                }
            },
        )
        connection.start()
        delay(200)
        connection.stop()
        assertTrue(expired >= 1)
        assertTrue(calls.get() >= 2)
    }
}