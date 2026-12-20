package dev.oi.android.ui.files

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import java.io.File

/**
 * Hands a cached file to another app.
 *
 * The cache is private to this app, so every export goes through the one
 * `FileProvider` that exposes `<cache>/agent-files/` and nothing else.
 */
object FileExporter {

    fun uri(context: Context, file: File): Uri =
        FileProvider.getUriForFile(context, "${context.packageName}.files", file)

    /** Saves a copy through the system picker's returned `Uri`. */
    fun copyTo(context: Context, file: File, destination: Uri): Boolean = runCatching {
        context.contentResolver.openOutputStream(destination)?.use { output ->
            file.inputStream().use { input -> input.copyTo(output) }
        } != null
    }.getOrDefault(false)

    /** Opens the share sheet. False when no app can take the file. */
    fun share(context: Context, file: File, mime: String): Boolean {
        val fileUri = runCatching { uri(context, file) }.getOrNull() ?: return false
        val send = Intent(Intent.ACTION_SEND).apply {
            type = mime
            putExtra(Intent.EXTRA_STREAM, fileUri)
            clipData = ClipData.newUri(context.contentResolver, file.name, fileUri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return launch(context, Intent.createChooser(send, "Share ${file.name}"))
    }

    /** Opens the file in whatever app handles its type. False when there is none. */
    fun openInAnotherApp(context: Context, file: File, mime: String): Boolean {
        val fileUri = runCatching { uri(context, file) }.getOrNull() ?: return false
        val view = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(fileUri, mime)
            clipData = ClipData.newUri(context.contentResolver, file.name, fileUri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        return launch(context, view)
    }

    private fun launch(context: Context, intent: Intent): Boolean = try {
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
        true
    } catch (_: ActivityNotFoundException) {
        false
    } catch (_: SecurityException) {
        false
    }
}
