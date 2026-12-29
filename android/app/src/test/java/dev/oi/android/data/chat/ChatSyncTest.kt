package dev.oi.android.data.chat

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.atomic.AtomicInteger

class ChatSyncTest {

    @Test
    fun `concurrent requests share one fetch and one follow-up`() = runBlocking {
        val started = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        val calls = AtomicInteger()
        val sync = ChatSync {
            val call = calls.incrementAndGet()
            if (call == 1) {
                started.complete(Unit)
                release.await()
            }
        }
        val first = async { sync.sync() }
        started.await()
        val joined = List(4) { async { sync.sync() } }.awaitAll()
        assertTrue(joined.all { it == SyncOutcome.Joined })
        release.complete(Unit)
        assertEquals(SyncOutcome.Applied, first.await())
        withTimeout(1_000) { while (calls.get() < 2) delay(5) }
        delay(50)
        assertEquals(2, calls.get())
    }

    @Test
    fun `requests after a finished sync run a new fetch`() = runBlocking {
        val calls = AtomicInteger()
        val sync = ChatSync { calls.incrementAndGet() }
        assertEquals(SyncOutcome.Applied, sync.sync())
        assertEquals(SyncOutcome.Applied, sync.sync())
        assertEquals(2, calls.get())
    }

    @Test
    fun `a failure is reported to the starter and does not stop a later sync`() = runBlocking {
        var calls = 0
        var failures = 0
        val sync = ChatSync {
            calls++
            if (calls == 1) error("network down")
        }
        assertEquals(SyncOutcome.Failed, sync.sync(onFailure = { failures++ }))
        assertEquals(1, failures)
        assertEquals(SyncOutcome.Applied, sync.sync())
        assertEquals(2, calls)
    }
}
