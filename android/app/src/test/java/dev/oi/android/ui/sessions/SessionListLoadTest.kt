package dev.oi.android.ui.sessions

import dev.oi.android.data.remote.dto.SessionDto
import dev.oi.android.data.remote.dto.SessionPage
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SessionListLoadTest {

    private val rows = listOf(SessionDto(id = "s1", title = "One"))

    @Test
    fun `a quiet refresh changes no visible flag`() {
        val state = SessionsUiState(sessions = rows, isLoading = false, isRefreshing = false)
        val next = state.beginningLoad(initial = false, quiet = true)
        assertFalse(next.isLoading)
        assertFalse(next.isRefreshing)
    }

    @Test
    fun `a pull shows the refresh indicator over rows`() {
        val state = SessionsUiState(sessions = rows, isLoading = false, error = "old")
        val next = state.beginningLoad(initial = false, quiet = false)
        assertFalse(next.isLoading)
        assertTrue(next.isRefreshing)
        assertEquals(null, next.error)
    }

    @Test
    fun `an initial load with no rows shows the spinner only`() {
        val next = SessionsUiState().beginningLoad(initial = true, quiet = false)
        assertTrue(next.isLoading)
        assertFalse(next.isRefreshing)
    }

    @Test
    fun `a page clears the flags and replaces the rows`() {
        val loading = SessionsUiState(isLoading = true, isRefreshing = true, error = "x")
        val next = loading.withPage(SessionPage(rows, olderCursor = "c"))
        assertEquals(rows, next.sessions)
        assertEquals("c", next.olderCursor)
        assertFalse(next.isLoading)
        assertFalse(next.isRefreshing)
        assertEquals(null, next.error)
    }

    @Test
    fun `a failed refresh keeps cached rows and hides the error`() {
        val state = SessionsUiState(sessions = rows, isLoading = false, isRefreshing = true)
        val next = state.loadFailed("network down")
        assertEquals(rows, next.sessions)
        assertFalse(next.isLoading)
        assertFalse(next.isRefreshing)
        assertEquals(null, next.error)
    }

    @Test
    fun `a failed load with no rows reports the error`() {
        val next = SessionsUiState().loadFailed("network down")
        assertEquals("network down", next.error)
        assertFalse(next.isLoading)
    }
}
