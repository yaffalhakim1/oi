package dev.oi.android.core.net

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.first

/** The phone's network path and a cue for when it changes. */
interface NetworkPath {
    /** False when the phone has no usable network. */
    fun isOnline(): Boolean

    /** Suspends until the phone has a network again. */
    suspend fun awaitOnline()

    /** Fires when the phone moves between networks or loses one. */
    val reroutes: Flow<Unit>
}

/** A path that never changes, for tests and for a view model with no context. */
object AlwaysOnlinePath : NetworkPath {
    override fun isOnline(): Boolean = true
    override suspend fun awaitOnline() {}
    override val reroutes: Flow<Unit> = emptyFlow()
}

/**
 * Watches the default network with a connectivity callback.
 *
 * The callback stays registered for the life of the app process. A retry that
 * waits for a network must hear about it, and a listener registered only while
 * waiting can miss a handoff that already finished.
 */
class AndroidNetworkPath(context: Context) : NetworkPath {
    private val manager = context.applicationContext.getSystemService(ConnectivityManager::class.java)
    private val online = MutableStateFlow(manager?.let(::probe) ?: true)
    private val moves = MutableSharedFlow<Unit>(extraBufferCapacity = 4)

    init {
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) = changed()
            override fun onLost(network: Network) = changed()
            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) = changed()

            private fun changed() {
                online.value = manager?.let(::probe) ?: true
                moves.tryEmit(Unit)
            }
        }
        runCatching { manager?.registerDefaultNetworkCallback(callback) }
    }

    override fun isOnline(): Boolean = online.value

    override suspend fun awaitOnline() {
        online.filter { it }.first()
    }

    override val reroutes: Flow<Unit> = moves

    private fun probe(cm: ConnectivityManager): Boolean {
        val network = cm.activeNetwork ?: return false
        val capabilities = cm.getNetworkCapabilities(network) ?: return false
        return capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }
}
