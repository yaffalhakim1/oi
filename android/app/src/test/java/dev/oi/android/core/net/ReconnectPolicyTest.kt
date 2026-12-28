package dev.oi.android.core.net

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ReconnectPolicyTest {

    @Test
    fun `the backoff doubles from the base and stops at the cap`() {
        val policy = ReconnectPolicy(baseMs = 500, capMs = 15_000, fastWindowMs = 0, random = { it - 1 })
        val delays = List(8) { policy.nextDelay() }
        assertEquals(
            listOf(500L, 1000L, 2000L, 4000L, 8000L, 15_000L, 15_000L, 15_000L),
            delays,
        )
    }

    @Test
    fun `jitter stays in the lower half of each step`() {
        val none = ReconnectPolicy(baseMs = 500, capMs = 15_000, fastWindowMs = 0, random = { 0L })
        assertEquals(listOf(250L, 500L, 1000L, 2000L), List(4) { none.nextDelay() })
        val max = ReconnectPolicy(baseMs = 500, capMs = 15_000, fastWindowMs = 0, random = { it - 1 })
        assertEquals(500L, max.nextDelay())
    }

    @Test
    fun `a successful open resets the sequence`() {
        val policy = ReconnectPolicy(baseMs = 500, capMs = 15_000, random = { 0L })
        assertEquals(250L, policy.nextDelay())
        assertEquals(500L, policy.nextDelay())
        policy.reset()
        assertEquals(250L, policy.nextDelay())
    }

    @Test
    fun `a 401 stops instead of retrying`() {
        val policy = ReconnectPolicy(baseMs = 500, capMs = 15_000, random = { 0L })
        assertNull(policy.nextDelay(unauthorized = true))
        // The refused attempt did not consume a backoff step.
        assertEquals(250L, policy.nextDelay())
    }

    @Test
    fun `the first window caps the delay at two seconds then grows`() {
        var clock = 0L
        val policy = ReconnectPolicy(
            baseMs = 500,
            capMs = 15_000,
            random = { it - 1 },
            now = { clock },
        )
        val fast = List(5) { policy.nextDelay() }
        assertEquals(listOf(500L, 1000L, 2000L, 2000L, 2000L), fast)
        clock = 20_000L
        assertEquals(15_000L, policy.nextDelay())
    }

    @Test
    fun `every delay is inside the configured window`() {
        val policy = ReconnectPolicy(baseMs = 500, capMs = 15_000, random = { it / 2 })
        repeat(12) {
            val delay = policy.nextDelay()!!
            assertTrue(delay in 250L..15_000L)
        }
    }
}