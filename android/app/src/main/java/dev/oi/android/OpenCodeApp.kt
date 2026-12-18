package dev.oi.android

import android.app.Application
import coil3.ImageLoader
import coil3.PlatformContext
import coil3.SingletonImageLoader
import coil3.network.okhttp.OkHttpNetworkFetcherFactory
import dev.oi.android.data.settings.ConnectionStore
import dev.oi.android.data.settings.SettingsStore
import okhttp3.OkHttpClient
import java.util.concurrent.TimeUnit

class OpenCodeApp : Application(), SingletonImageLoader.Factory {

    lateinit var container: AppContainer
        private set

    override fun onCreate() {
        super.onCreate()
        container = AppContainer(this)
    }

    /**
     * The loader that draws pictures from the server.
     *
     * Coil 3 does not include a network fetcher unless one is registered, and
     * without it every remote image fails silently. It gets its own client: the
     * app's client is built per connection and carries that connection's
     * credentials, while an image request carries its own header.
     */
    override fun newImageLoader(context: PlatformContext): ImageLoader =
        ImageLoader.Builder(context)
            .components {
                add(
                    OkHttpNetworkFetcherFactory(
                        callFactory = {
                            OkHttpClient.Builder()
                                .connectTimeout(15, TimeUnit.SECONDS)
                                .readTimeout(30, TimeUnit.SECONDS)
                                .build()
                        }
                    )
                )
            }
            .build()
}

/** Manual dependency graph: one process, one client */
class AppContainer(application: Application) {
    val connectionStore: ConnectionStore = ConnectionStore(application)
    val settingsStore: SettingsStore = SettingsStore(application)

    /** Application context for content resolvers (file attachments). */
    val appContext: android.content.Context = application
}
