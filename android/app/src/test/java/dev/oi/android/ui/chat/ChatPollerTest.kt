package dev.oi.android.ui.chat

import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Test

class ChatPollerTest {

    @Test
    fun pollsUntilTheTurnSettlesAndStops() = runBlocking {
        var calls = 0
        var seen: ChatTimelineState? = null
        val poller = ChatPoller(
            fetch = { state ->
                calls++
                state.copy(isRunning = false)
            },
            intervalMs = { 10L },
        )
        poller.start(
            scope = this,
            current = { ChatTimelineState(isRunning = true) },
            onTimeline = { seen = it },
        )
        withTimeout(1_000) {
            while (seen == null) delay(5)
        }
        assertNotNull(seen)
        assertFalse(seen!!.isRunning)
        poller.stop()
        val atStop = calls
        delay(50)
        assertEquals(atStop, calls)
    }

    @Test
    fun failedPollDoesNotStopTheLoop() = runBlocking {
        var calls = 0
        var seen: ChatTimelineState? = null
        val poller = ChatPoller(
            fetch = { state ->
                calls++
                if (calls == 1) error("network down")
                state.copy(isRunning = false)
            },
            intervalMs = { 10L },
        )
        poller.start(
            scope = this,
            current = { ChatTimelineState(isRunning = true) },
            onTimeline = { seen = it },
        )
        withTimeout(1_000) {
            while (seen == null) delay(5)
        }
        assertFalse(seen!!.isRunning)
        poller.stop()
    }

    @Test
    fun nudgeRunsTheNextPollWithoutWaiting() = runBlocking {
        var calls = 0
        var seen: ChatTimelineState? = null
        val poller = ChatPoller(
            fetch = { state ->
                calls++
                state.copy(isRunning = false)
            },
            intervalMs = { 60_000L },
        )
        poller.start(
            scope = this,
            current = { ChatTimelineState(isRunning = true) },
            onTimeline = { seen = it },
        )
        poller.nudge()
        withTimeout(1_000) {
            while (seen == null) delay(5)
        }
        assertFalse(seen!!.isRunning)
        poller.stop()
    }
}
