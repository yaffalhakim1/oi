package dev.oi.android.ui.chat

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.atomic.AtomicInteger

class ChatPollerTest {

    @Test
    fun `the first poll runs at once and stop ends the loop`() = runBlocking {
        val calls = AtomicInteger()
        val poller = ChatPoller(
            poll = { calls.incrementAndGet(); true },
            intervalMs = { 50L },
        )
        poller.start(this) { false }
        withTimeout(1_000) { while (calls.get() < 1) delay(5) }
        assertEquals(1, calls.get())
        poller.stop()
        val atStop = calls.get()
        delay(120)
        assertEquals(atStop, calls.get())
    }

    @Test
    fun `a failed poll retries on the short backoff and a success returns to idle`() = runBlocking {
        val calls = AtomicInteger()
        val poller = ChatPoller(
            poll = { calls.incrementAndGet() > 1 },
            intervalMs = { 60_000L },
            retryMs = { 10L },
        )
        poller.start(this) { true }
        withTimeout(1_000) { while (calls.get() < 2) delay(5) }
        // The second poll succeeded, so the next wait is the idle interval.
        delay(120)
        assertEquals(2, calls.get())
        poller.stop()
    }

    @Test
    fun `failed polls keep the short backoff until one succeeds`() = runBlocking {
        val calls = AtomicInteger()
        val poller = ChatPoller(
            poll = { calls.incrementAndGet(); false },
            intervalMs = { 60_000L },
            retryMs = { failures -> if (failures < 5) 5L else 60_000L },
        )
        poller.start(this) { true }
        withTimeout(1_000) { while (calls.get() < 5) delay(5) }
        assertTrue(calls.get() >= 5)
        poller.stop()
    }

    @Test
    fun `nudge runs the next poll without waiting`() = runBlocking {
        val calls = AtomicInteger()
        val poller = ChatPoller(
            poll = { calls.incrementAndGet(); true },
            intervalMs = { 60_000L },
        )
        poller.start(this) { true }
        withTimeout(1_000) { while (calls.get() < 1) delay(5) }
        poller.nudge()
        withTimeout(1_000) { while (calls.get() < 2) delay(5) }
        assertEquals(2, calls.get())
        poller.stop()
    }

    @Test
    fun `no network waits for one instead of burning retries`() = runBlocking {
        val online = CompletableDeferred<Unit>()
        val calls = AtomicInteger()
        val poller = ChatPoller(
            poll = { calls.incrementAndGet(); true },
            intervalMs = { 60_000L },
            retryMs = { 5L },
            isOnline = { online.isCompleted },
            awaitOnline = { online.await() },
        )
        poller.start(this) { true }
        delay(80)
        assertEquals(0, calls.get())
        online.complete(Unit)
        withTimeout(1_000) { while (calls.get() < 1) delay(5) }
        poller.stop()
    }
}
