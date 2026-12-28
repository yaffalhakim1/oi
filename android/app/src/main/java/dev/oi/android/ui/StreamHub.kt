package dev.oi.android.ui

import dev.oi.android.core.net.AlwaysOnlinePath
import dev.oi.android.core.net.NetworkPath
import dev.oi.android.core.net.ServerConnection
import dev.oi.android.data.remote.EventStream
import dev.oi.android.data.settings.CursorStore
import java.util.concurrent.ConcurrentHashMap

/**
 * One foreground owner for live streams plus the resume cursors.
 *
 * Only the screen the user is looking at keeps a stream open. The hub tracks
 * which owner is active and whether the app is in the foreground, so streams
 * stop in the background and resume when the app returns.
 */
class StreamHub(
    private val cursors: CursorStore? = null,
    /** The phone's network path and its reroute cues. */
    val path: NetworkPath = AlwaysOnlinePath,
) {

    /** A screen that wants a live stream while it is the active owner. */
    interface Owner {
        fun onStreamResume()
        fun onStreamPause()
    }

    private val streams = ConcurrentHashMap<String, EventStream>()
    private var activeOwner: Owner? = null
    private var foreground = true

    /** One shared stream per server and session; a session of null is the global list stream. */
    fun eventStream(connection: ServerConnection, sessionID: String? = null): EventStream =
        streams.getOrPut("${connection.baseUrl}|${sessionID.orEmpty()}") {
            EventStream(connection, sessionID, cursorStore = cursors)
        }

    fun cursor(sessionID: String): String = cursors?.get(sessionID).orEmpty()

    fun saveCursor(sessionID: String, cursor: String) {
        if (cursor.isNotBlank()) cursors?.set(sessionID, cursor)
    }

    fun clearCursor(sessionID: String) {
        cursors?.clear(sessionID)
    }

    /** Makes [owner] the one stream consumer. The previous owner pauses first. */
    fun claim(owner: Owner) {
        if (activeOwner !== owner) {
            activeOwner?.onStreamPause()
            activeOwner = owner
        }
        if (foreground) owner.onStreamResume()
    }

    fun release(owner: Owner) {
        if (activeOwner === owner) {
            activeOwner = null
            owner.onStreamPause()
        }
    }

    fun setForeground(value: Boolean) {
        if (foreground == value) return
        foreground = value
        if (value) activeOwner?.onStreamResume() else activeOwner?.onStreamPause()
    }

    val isForeground: Boolean get() = foreground
}