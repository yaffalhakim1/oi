package dev.oi.android.core.net

import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ConnectionGraceTest {

    @Test
    fun `a short gap stays hidden and then shows reconnecting`() {
        val grace = ConnectionGrace(graceMs = 2_000, offlineGraceMs = 12_000, noNetworkGraceMs = 4_000)
        grace.lost(now = 1_000, noNetwork = false)
        assertEquals(ConnectionStatus.Connected, grace.status(1_000))
        assertEquals(ConnectionStatus.Connected, grace.status(2_999))
        assertEquals(ConnectionStatus.Reconnecting, grace.status(3_000))
        assertEquals(ConnectionStatus.Connected, grace.connected())
        assertEquals(ConnectionStatus.Connected, grace.status(4_000))
    }

    @Test
    fun `two failures over the offline grace become offline`() {
        val grace = ConnectionGrace(graceMs = 2_000, offlineGraceMs = 12_000, noNetworkGraceMs = 4_000)
        grace.lost(now = 0, noNetwork = false)
        grace.lost(now = 1_000, noNetwork = false)
        assertEquals(ConnectionStatus.Reconnecting, grace.status(11_999))
        assertEquals(ConnectionStatus.Offline, grace.status(12_000))
    }

    @Test
    fun `no network becomes offline sooner`() {
        val grace = ConnectionGrace(graceMs = 2_000, offlineGraceMs = 12_000, noNetworkGraceMs = 4_000)
        grace.lost(now = 0, noNetwork = true)
        assertEquals(ConnectionStatus.Reconnecting, grace.status(3_999))
        assertEquals(ConnectionStatus.Offline, grace.status(4_000))
    }

    @Test
    fun `the next change follows the grace deadlines`() {
        val grace = ConnectionGrace(graceMs = 2_000, offlineGraceMs = 12_000, noNetworkGraceMs = 4_000)
        assertNull(grace.nextChangeMs(0))
        grace.lost(now = 0, noNetwork = false)
        assertEquals(2_000L, grace.nextChangeMs(0))
        grace.lost(now = 0, noNetwork = false)
        assertEquals(2_000L, grace.nextChangeMs(0))
        assertEquals(10_000L, grace.nextChangeMs(2_000))
        assertNull(grace.nextChangeMs(12_000))
    }

    @Test
    fun `the watcher moves through reconnecting and offline on its own`() = runBlocking {
        val seen = mutableListOf<ConnectionStatus>()
        val watcher = ConnectionWatcher(
            scope = this,
            grace = ConnectionGrace(graceMs = 200, offlineGraceMs = 800, noNetworkGraceMs = 200),
            onChange = { seen += it },
        )
        watcher.lost(noNetwork = false)
        watcher.lost(noNetwork = false)
        withTimeout(3_000) {
            while (seen.lastOrNull() != ConnectionStatus.Offline) delay(10)
        }
        assertEquals(ConnectionStatus.Reconnecting, seen[0])
        assertEquals(ConnectionStatus.Offline, seen.last())
        watcher.connected()
        assertEquals(ConnectionStatus.Connected, seen.last())
    }
}
