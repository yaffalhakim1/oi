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
import kotlinx.coroutines.withTimeout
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
    fun `the first open after start syncs once`() = runBlocking {
        val reconnects = AtomicInteger()
        val calls = AtomicInteger()
        val connection = ChatStreamConnection(
            events = events,
            scope = this,
            onEvent = {},
            onConnectionChanged = {},
            onReconnect = { reconnects.incrementAndGet() },
            policy = ReconnectPolicy(baseMs = 1, capMs = 2, random = { 0L }),
            flow = {
                calls.incrementAndGet()
                flow {
                    emit(StreamSignal.Connected)
                    awaitCancellation()
                }
            },
        )
        connection.start()
        delay(200)
        connection.stop()
        assertEquals(1, reconnects.get())
        assertEquals(1, calls.get())
    }

    @Test
    fun `a reconnect syncs again after the first open`() = runBlocking {
        val reconnects = AtomicInteger()
        val calls = AtomicInteger()
        val connection = ChatStreamConnection(
            events = events,
            scope = this,
            onEvent = {},
            onConnectionChanged = {},
            onReconnect = { reconnects.incrementAndGet() },
            policy = ReconnectPolicy(baseMs = 5, capMs = 10, fastWindowMs = 0, random = { 0L }),
            flow = {
                if (calls.incrementAndGet() == 1) {
                    flow {
                        emit(StreamSignal.Connected)
                        emit(StreamSignal.Disconnected("dropped"))
                    }
                } else {
                    flow {
                        emit(StreamSignal.Connected)
                        awaitCancellation()
                    }
                }
            },
        )
        connection.start()
        withTimeout(2_000) { while (reconnects.get() < 2) delay(5) }
        connection.stop()
        assertEquals(2, reconnects.get())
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