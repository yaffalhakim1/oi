package dev.oi.android.ui


import dev.oi.android.data.sessions.SessionSnapshotStore


import dev.oi.android.core.net.AndroidNetworkPath

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.viewmodel.compose.viewModel
import dev.oi.android.core.net.HttpClientFactory
import dev.oi.android.core.net.ServerConnection
import dev.oi.android.data.remote.ArtifactsApi
import dev.oi.android.data.remote.EventStream
import dev.oi.android.data.remote.FilesApi
import dev.oi.android.data.remote.OpenCodeApi
import dev.oi.android.data.settings.ConnectionStore
import dev.oi.android.data.settings.SettingsStore
import dev.oi.android.data.settings.StreamCursorStore
import dev.oi.android.ui.artifacts.ArtifactsViewModel
import dev.oi.android.ui.chat.ChatScreen
import dev.oi.android.ui.chat.ChatViewModel
import dev.oi.android.ui.connect.ConnectScreen
import dev.oi.android.ui.connect.ConnectViewModel
import dev.oi.android.ui.markdown.LocalServer
import dev.oi.android.ui.sessions.SessionListScreen
import dev.oi.android.ui.sessions.SessionListViewModel
import dev.oi.android.ui.settings.SettingsScreen
import dev.oi.android.ui.settings.SettingsViewModel
import kotlinx.coroutines.launch
import okhttp3.Credentials

/**
 * Screen stack for a three-destination app.
 *
 * Navigation-compose would add a dependency and a graph for what is a single
 * linear stack, so the stack is modelled directly and animated with
 * `AnimatedContent` using the M3 expressive spatial springs.
 */
private sealed interface Route {
    data object Connect : Route
    data object Sessions : Route
    data class Chat(
        val sessionID: String,
        val title: String?,
        val agent: String? = null,
        val modelKey: String? = null,
        /** The project's directory on the server, for file mentions. */
        val directory: String? = null,
        /** The parent conversation when this is a sub-agent transcript. */
        val parent: Chat? = null,
    ) : Route
    data object Settings : Route
}

@Composable
fun AppRoot(
    connectionStore: ConnectionStore,
    settingsStore: SettingsStore,
    appContext: android.content.Context,
) {
    var connection by remember { mutableStateOf<ServerConnection?>(null) }
    var route by rememberSaveable(stateSaver = RouteSaver) { mutableStateOf<Route>(Route.Connect) }
    var ready by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val networkPath = remember { AndroidNetworkPath(appContext) }
    val hub = remember { StreamHub(StreamCursorStore(appContext), networkPath) }
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(hub, lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_START -> hub.setForeground(true)
                Lifecycle.Event.ON_STOP -> hub.setForeground(false)
                else -> {}
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }
    val onUnauthorized: () -> Unit = {
        connection = null
        route = Route.Connect
        scope.launch { connectionStore.clear() }
    }

    // Restore the saved connection once, so a relaunch lands on the session list.
    LaunchedEffect(connectionStore) {
        val saved = connectionStore.current()
        if (saved != null) {
            connection = saved
            route = Route.Sessions
        }
        ready = true
    }

    if (!ready) {
        Surface(
            modifier = Modifier.fillMaxSize(),
            color = MaterialTheme.colorScheme.background,
        ) {}
        return
    }

    // System back walks the route stack instead of leaving the app. Without this
    // the gesture on the chat screen finished the activity, which reads as a
    // crash to anyone used to a normal stack.
    BackHandler(enabled = route.depth > 1) {
        route = when (val current = route) {
            is Route.Chat -> current.parent ?: Route.Sessions
            Route.Settings -> Route.Sessions
            else -> Route.Connect
        }
    }

    AnimatedContent(
        targetState = route,
        transitionSpec = {
            val forward = targetState.depth >= initialState.depth
            if (forward) {
                (slideInHorizontally { it / 6 } + fadeIn()) togetherWith (fadeOut())
            } else {
                (fadeIn()) togetherWith (slideOutHorizontally { it / 6 } + fadeOut())
            }
        },
        label = "route",
    ) { current ->
        when (current) {
            Route.Connect -> ConnectScreen(
                viewModel = viewModel(factory = connectFactory(connectionStore)),
                onConnected = {
                    // The Connect view model already persisted the credential, so
                    // AppRoot must reload it: routing to Sessions with a null
                    // `connection` would bounce straight back here.
                    scope.launch {
                        connection = connectionStore.current()
                        route = Route.Sessions
                    }
                },
            )

            Route.Sessions -> {
                val active = connection
                if (active == null) {
                    route = Route.Connect
                } else {
                    SessionListScreen(
                        viewModel = viewModel(
                            key = "sessions-${active.baseUrl}",
                            factory = sessionsFactory(active, settingsStore, hub, onUnauthorized, appContext),
                        ),
                        onOpenSession = { id, title, agent, modelKey, directory ->
                            route = Route.Chat(id, title, agent, modelKey, directory)
                        },
                        onOpenSettings = { route = Route.Settings },
                    )
                }
            }

            is Route.Chat -> {
                val active = connection
                if (active == null) {
                    route = Route.Connect
                } else {
                    // Images in a reply point at files on the server, so the
                    // renderer needs the address and the same credentials the
                    // rest of the client uses.
                    CompositionLocalProvider(
                        LocalServer.baseUrl provides active.baseUrl,
                        LocalServer.directory provides current.directory,
                        LocalServer.authorization provides Credentials.basic(
                            HttpClientFactory.USERNAME,
                            active.password,
                        ),
                    ) {
                        ChatScreen(
                            viewModel = viewModel(
                                key = "chat-${current.sessionID}",
                                factory = chatFactory(active, current, appContext, hub, onUnauthorized, settingsStore),
                            ),
                            artifactsViewModel = viewModel(
                                key = "artifacts-${current.sessionID}",
                                factory = artifactsFactory(active),
                            ),
                            filesApi = remember(active) {
                                FilesApi(active, HttpClientFactory.create(active))
                            },
                            onBack = { route = current.parent ?: Route.Sessions },
                            onOpenSubagent = { subagent ->
                                if (subagent.id != current.sessionID) {
                                    route = Route.Chat(
                                        sessionID = subagent.id,
                                        title = subagent.title.ifBlank { subagent.label },
                                        agent = subagent.agent.takeIf { it.isNotBlank() },
                                        directory = current.directory,
                                        parent = current,
                                    )
                                }
                            },
                        )
                    }
                }
            }

            Route.Settings -> SettingsScreen(
                viewModel = viewModel(factory = settingsFactory(connectionStore, settingsStore)),
                onBack = { route = Route.Sessions },
                onDisconnected = {
                    connection = null
                    route = Route.Connect
                },
            )
        }
    }
}

/** Depth drives the transition direction: deeper routes slide in from the end. */
private val Route.depth: Int
    get() = when (this) {
        Route.Connect -> 0
        Route.Sessions -> 1
        is Route.Chat -> 1 + (parent?.depth ?: 1)
        Route.Settings -> 2
    }

private val RouteSaver = Saver<Route, String>(
    save = { encodeRoute(it) },
    restore = { decodeRoute(it) ?: Route.Connect },
)

private fun encodeRoute(route: Route): String = when (route) {
    Route.Connect -> "connect"
    Route.Sessions -> "sessions"
    Route.Settings -> "settings"
    is Route.Chat -> listOf(
        "chat",
        encodeRoutePart(route.sessionID),
        encodeRoutePart(route.title.orEmpty()),
        encodeRoutePart(route.agent.orEmpty()),
        encodeRoutePart(route.modelKey.orEmpty()),
        encodeRoutePart(route.directory.orEmpty()),
        encodeRoutePart(route.parent?.let(::encodeRoute).orEmpty()),
    ).joinToString("|")
}

private fun encodeRoutePart(value: String): String =
    java.net.URLEncoder.encode(value, "UTF-8")

private fun decodeRoutePart(value: String?): String =
    value?.let { runCatching { java.net.URLDecoder.decode(it, "UTF-8") }.getOrNull() }.orEmpty()

private fun decodeRoute(raw: String?): Route? = when {
    raw == null -> null
    raw == "connect" -> Route.Connect
    raw == "sessions" -> Route.Sessions
    raw == "settings" -> Route.Settings
    raw.startsWith("chat|") -> {
        val parts = raw.split('|')
        val parent = decodeRoutePart(parts.getOrNull(6))
            .takeIf { it.isNotEmpty() }
            ?.let(::decodeRoute) as? Route.Chat
        Route.Chat(
            sessionID = decodeRoutePart(parts.getOrNull(1)),
            title = decodeRoutePart(parts.getOrNull(2)).takeIf { it.isNotEmpty() },
            agent = decodeRoutePart(parts.getOrNull(3)).takeIf { it.isNotEmpty() },
            modelKey = decodeRoutePart(parts.getOrNull(4)).takeIf { it.isNotEmpty() },
            directory = decodeRoutePart(parts.getOrNull(5)).takeIf { it.isNotEmpty() },
            parent = parent,
        )
    }
    else -> null
}

private fun connectFactory(store: ConnectionStore) = viewModelFactory {
    ConnectViewModel(store)
}

private fun sessionsFactory(
    connection: ServerConnection,
    settings: SettingsStore,
    hub: StreamHub,
    onUnauthorized: () -> Unit,
    appContext: android.content.Context,
) = viewModelFactory {
    SessionListViewModel(
        api = OpenCodeApi(connection, HttpClientFactory.create(connection)),
        events = hub.eventStream(connection),
        settings = settings,
        hub = hub,
        snapshots = SessionSnapshotStore(java.io.File(appContext.filesDir, "list_snapshot.json")),
        onUnauthorized = onUnauthorized,
    )
}

private fun chatFactory(
    connection: ServerConnection,
    route: Route.Chat,
    appContext: android.content.Context,
    hub: StreamHub,
    onUnauthorized: () -> Unit,
    settings: SettingsStore,
) = viewModelFactory {
    ChatViewModel(
        sessionID = route.sessionID,
        api = OpenCodeApi(connection, HttpClientFactory.create(connection)),
        artifactsApi = ArtifactsApi(connection, HttpClientFactory.create(connection)),
        events = hub.eventStream(connection, route.sessionID),
        sessionTitle = route.title,
        sessionAgent = route.agent,
        sessionModelKey = route.modelKey,
        sessionDirectory = route.directory,
        appContext = appContext,
        hub = hub,
        settings = settings,
        onUnauthorized = onUnauthorized,
    )
}

private fun artifactsFactory(connection: ServerConnection) = viewModelFactory {
    ArtifactsViewModel(
        api = ArtifactsApi(connection, HttpClientFactory.create(connection)),
    )
}

private fun settingsFactory(
    store: ConnectionStore,
    settings: SettingsStore,
) = viewModelFactory {
    SettingsViewModel(store, settings)
}

/** Small helper so each factory stays a one-liner without boilerplate classes. */
private inline fun <reified VM : ViewModel> viewModelFactory(
    crossinline create: () -> VM,
): ViewModelProvider.Factory = object : ViewModelProvider.Factory {
    @Suppress("UNCHECKED_CAST")
    override fun <T : ViewModel> create(modelClass: Class<T>): T = create() as T
}

