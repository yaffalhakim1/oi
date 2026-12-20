package dev.oi.android.data.settings

import android.content.Context

/** Stores one stream resume cursor per session across app restarts. */
interface CursorStore {
    fun get(sessionID: String): String?
    fun set(sessionID: String, cursor: String)
    fun clear(sessionID: String)
}

/**
 * SharedPreferences-backed cursor store.
 *
 * The cursor is the last durable event id this client applied. Persisting it
 * means a reconnect after a restart replays only what was missed; the bounded
 * dedupe set in EventStream drops anything already applied.
 */
class StreamCursorStore(context: Context) : CursorStore {
    private val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    override fun get(sessionID: String): String? =
        prefs.getString(key(sessionID), null)?.takeIf { it.isNotBlank() }

    override fun set(sessionID: String, cursor: String) {
        if (cursor.isNotBlank()) prefs.edit().putString(key(sessionID), cursor).apply()
    }

    override fun clear(sessionID: String) {
        prefs.edit().remove(key(sessionID)).apply()
    }

    private fun key(sessionID: String): String = "cursor_$sessionID"

    private companion object {
        const val PREFS = "stream_cursors"
    }
}

/** In-memory fallback for tests and for a view model with no context. */
class MemoryCursorStore : CursorStore {
    private val cursors = mutableMapOf<String, String>()

    override fun get(sessionID: String): String? = cursors[sessionID]
    override fun set(sessionID: String, cursor: String) {
        cursors[sessionID] = cursor
    }
    override fun clear(sessionID: String) {
        cursors.remove(sessionID)
    }
}