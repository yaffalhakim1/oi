package dev.oi.android.data.settings

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.core.stringSetPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import dev.oi.android.ui.theme.ThemeFamily
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map

private val Context.settingsDataStore: DataStore<Preferences> by preferencesDataStore(name = "settings")

/**
 * The app's preferences.
 *
 * Kept apart from the server connection: this is what the user chose, the
 * connection is what the server told us. The theme override lives here so it
 * survives a restart, rather than living in the activity and being forgotten
 * the moment the process dies.
 */
class SettingsStore(private val context: Context) {

    /** The theme the user picked. */
    val theme: Flow<ThemeChoice> = context.settingsDataStore.data.map { preferences ->
        when (preferences[THEME_KEY]) {
            "dark" -> ThemeChoice.Dark
            "light" -> ThemeChoice.Light
            else -> ThemeChoice.System
        }
    }

    suspend fun setTheme(choice: ThemeChoice) {
        context.settingsDataStore.edit { preferences ->
            preferences[THEME_KEY] = choice.stored
        }
    }

    /**
     * The palette the user picked.
     *
     * Separate from [theme] on purpose: the palette and light/dark are different
     * questions, and storing them separately is what lets someone keep their
     * theme while following the system's mode.
     */
    val family: Flow<ThemeFamily> = context.settingsDataStore.data.map { preferences ->
        // Stored by name rather than by ordinal: reordering or removing a theme
        // must not silently hand someone a different one.
        ThemeFamily.fromStored(preferences[FAMILY_KEY])
    }

    suspend fun setFamily(family: ThemeFamily) {
        context.settingsDataStore.edit { preferences ->
            preferences[FAMILY_KEY] = family.name
        }
    }

    /**
     * Sessions the user pinned.
     *
     * Pinning is a local decision — the server has no field for it — so it is
     * stored here as a set of session ids. An id that no longer exists on the
     * server simply matches nothing, which is why a stale pin is harmless and
     * does not need pruning.
     */
    val pinnedSessions: Flow<Set<String>> = context.settingsDataStore.data.map { preferences ->
        preferences[PINNED_KEY].orEmpty()
    }

    /**
     * Flips one pin and writes the whole set.
     *
     * Read-modify-write inside `edit { }` is atomic on DataStore's own
     * dispatcher, so two quick taps on different rows cannot lose one of them.
     */
    suspend fun togglePinned(sessionID: String) {
        context.settingsDataStore.edit { preferences ->
            val current = preferences[PINNED_KEY].orEmpty()
            preferences[PINNED_KEY] = if (sessionID in current) {
                current - sessionID
            } else {
                current + sessionID
            }
        }
    }

    /** Whether the chat shows the token count under each reply. */
    val showTokenUsage: Flow<Boolean> = context.settingsDataStore.data.map { preferences ->
        preferences[SHOW_TOKEN_USAGE_KEY] ?: true
    }

    suspend fun setShowTokenUsage(value: Boolean) {
        context.settingsDataStore.edit { preferences ->
            preferences[SHOW_TOKEN_USAGE_KEY] = value
        }
    }

    private companion object {
        val THEME_KEY = stringPreferencesKey("theme")
        val FAMILY_KEY = stringPreferencesKey("theme_family")
        val PINNED_KEY = stringSetPreferencesKey("pinned_sessions")
        val SHOW_TOKEN_USAGE_KEY = booleanPreferencesKey("show_token_usage")
    }
}

/** What the user picked: follow the phone, or pin it. */
enum class ThemeChoice(val stored: String) {
    /** Follow the system setting. */
    System("system"),

    /** Always light. */
    Light("light"),

    /** Always dark. */
    Dark("dark"),

    ;

    /**
     * Whether this choice means the dark set.
     *
     * One definition, because two copies of this rule is how the settings screen
     * and the app end up disagreeing about which mode is in effect.
     */
    fun isDark(systemDark: Boolean): Boolean = when (this) {
        System -> systemDark
        Dark -> true
        Light -> false
    }
}
