package dev.oi.android.ui.chat

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import dev.oi.android.ui.components.Glyphs

/** The chat top bar's overflow: rename, move, compact and fork. */
@Composable
internal fun ChatOverflowMenu(
    onRename: () -> Unit,
    onMove: () -> Unit,
    onCompact: () -> Unit,
    onFork: () -> Unit,
) {
    var open by remember { mutableStateOf(false) }
    Box {
        IconButton(onClick = { open = true }) {
            Icon(Glyphs.More, contentDescription = "Session actions")
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            DropdownMenuItem(
                text = { Text("Rename") },
                onClick = { open = false; onRename() },
            )
            DropdownMenuItem(
                text = { Text("Move to folder…") },
                onClick = { open = false; onMove() },
            )
            DropdownMenuItem(
                text = { Text("Compact") },
                onClick = { open = false; onCompact() },
            )
            DropdownMenuItem(
                text = { Text("Fork session") },
                onClick = { open = false; onFork() },
            )
        }
    }
}

/** A one-field dialog for renaming a session or moving it to a folder. */
@Composable
internal fun ChatTextDialog(
    title: String,
    label: String,
    initial: String,
    confirm: String,
    onConfirm: (String) -> Unit,
    onDismiss: () -> Unit,
) {
    var value by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            OutlinedTextField(
                value = value,
                onValueChange = { value = it },
                label = { Text(label) },
                singleLine = true,
                modifier = Modifier.fillMaxWidth(),
            )
        },
        confirmButton = {
            TextButton(
                onClick = { onConfirm(value) },
                enabled = value.isNotBlank(),
            ) {
                Text(confirm)
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        },
    )
}