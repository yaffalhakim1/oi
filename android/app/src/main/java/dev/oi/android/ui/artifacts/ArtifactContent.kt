package dev.oi.android.ui.artifacts

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Base64
import android.view.ViewGroup
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import dev.oi.android.data.chat.ArtifactContent
import dev.oi.android.data.chat.ArtifactKinds
import dev.oi.android.ui.components.CodeBlock
import dev.oi.android.ui.markdown.MarkdownText
import dev.oi.android.ui.theme.CodeType
import dev.oi.android.ui.theme.extendedColors
import java.io.ByteArrayInputStream

@Composable
internal fun ArtifactContentView(
    kind: String,
    content: ArtifactContent,
    modifier: Modifier = Modifier,
) {
    when (content) {
        is ArtifactContent.Text -> when (kind) {
            ArtifactKinds.Diagram -> MermaidDiagram(code = content.text, modifier = modifier)

            ArtifactKinds.Html -> SandboxedHtml(html = content.text, modifier = modifier)

            ArtifactKinds.Diff -> CodeBlock(
                text = content.text,
                label = "Diff",
                collapsedLines = 120,
                modifier = modifier,
            )

            else -> MarkdownText(markdown = content.text, modifier = modifier)
        }

        is ArtifactContent.Image -> ArtifactImage(bytes = content.bytes, modifier = modifier)
        is ArtifactContent.Svg -> SandboxedSvg(bytes = content.bytes, modifier = modifier)
    }
}

/**
 * One diff line.
 *
 * Tapping a row starts a line comment; [lineNumber] is 1-based so it matches
 * the number the server validates against.
 */
@Composable
internal fun DiffLineRow(
    lineNumber: Int,
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val scheme = MaterialTheme.colorScheme
    val ext = MaterialTheme.extendedColors
    val header = text.startsWith("+++") || text.startsWith("---")
    val hunk = text.startsWith("@@")
    val added = !header && text.startsWith("+")
    val removed = !header && text.startsWith("-")

    val fill = when {
        added -> ext.success.copy(alpha = 0.14f)
        removed -> scheme.error.copy(alpha = 0.14f)
        hunk -> scheme.primaryContainer.copy(alpha = 0.35f)
        else -> Color.Transparent
    }
    val ink = when {
        added -> ext.success
        removed -> scheme.error
        else -> scheme.onSurface
    }

    Row(
        modifier = modifier
            .fillMaxWidth()
            .background(fill)
            .clickable(onClick = onClick)
            .padding(horizontal = 8.dp, vertical = 2.dp),
        verticalAlignment = Alignment.Top,
    ) {
        Text(
            text = lineNumber.toString(),
            style = CodeType.meta,
            color = scheme.onSurfaceVariant.copy(alpha = 0.65f),
            modifier = Modifier.width(36.dp),
        )
        Text(
            text = text.ifEmpty { " " },
            style = CodeType.block,
            color = ink,
            modifier = Modifier.weight(1f),
        )
    }
}

@Composable
private fun ArtifactImage(bytes: ByteArray, modifier: Modifier = Modifier) {
    val bitmap = remember(bytes) { decodeBitmap(bytes) }
    if (bitmap == null) {
        Text(
            text = "Could not decode this image.",
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = modifier.padding(12.dp),
        )
    } else {
        Image(
            bitmap = bitmap.asImageBitmap(),
            contentDescription = "Artifact image",
            contentScale = ContentScale.Fit,
            modifier = modifier.fillMaxWidth(),
        )
    }
}

private fun decodeBitmap(bytes: ByteArray, maxDimension: Int = 2048): Bitmap? {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
    var sample = 1
    while (bounds.outWidth / sample > maxDimension || bounds.outHeight / sample > maxDimension) {
        sample *= 2
    }
    val options = BitmapFactory.Options().apply { inSampleSize = sample }
    return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
}

@Composable
private fun SandboxedHtml(html: String, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val webView = remember(html) {
        WebView(context).apply {
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            configureSandbox(javaScript = true)
            loadDataWithBaseURL(null, html, "text/html", "utf-8", null)
        }
    }
    DisposableEffect(webView) {
        onDispose { webView.destroy() }
    }
    AndroidView(
        factory = { webView },
        modifier = modifier
            .fillMaxWidth()
            .height(360.dp),
        update = { },
    )
}

@Composable
private fun SandboxedSvg(bytes: ByteArray, modifier: Modifier = Modifier) {
    val encoded = remember(bytes) { Base64.encodeToString(bytes, Base64.NO_WRAP) }
    val html = remember(encoded) {
        """
        <!doctype html>
        <html><body style="margin:0;background:transparent">
        <img style="display:block;max-width:100%;height:auto" src="data:image/svg+xml;base64,$encoded">
        </body></html>
        """.trimIndent()
    }
    val context = LocalContext.current
    val webView = remember(html) {
        WebView(context).apply {
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            configureSandbox(javaScript = false)
            loadDataWithBaseURL(null, html, "text/html", "utf-8", null)
        }
    }
    DisposableEffect(webView) {
        onDispose { webView.destroy() }
    }
    AndroidView(
        factory = { webView },
        modifier = modifier
            .fillMaxWidth()
            .height(300.dp),
        update = { },
    )
}

/**
 * Locks a WebView down for untrusted HTML or SVG.
 *
 * JavaScript is allowed only for HTML artifacts. Network loads are disabled at
 * the settings level and every non-local request is refused by the client, so
 * an artifact cannot reach the server or the internet from the WebView.
 */
internal fun WebView.configureSandbox(javaScript: Boolean) {
    settings.javaScriptEnabled = javaScript
    settings.javaScriptCanOpenWindowsAutomatically = false
    settings.allowFileAccess = false
    settings.allowContentAccess = false
    @Suppress("DEPRECATION")
    settings.allowFileAccessFromFileURLs = false
    @Suppress("DEPRECATION")
    settings.allowUniversalAccessFromFileURLs = false
    settings.blockNetworkLoads = true
    settings.cacheMode = WebSettings.LOAD_NO_CACHE
    settings.domStorageEnabled = false
    settings.databaseEnabled = false
    settings.setSupportMultipleWindows(false)
    settings.mediaPlaybackRequiresUserGesture = true
    settings.builtInZoomControls = false
    settings.displayZoomControls = false
    webChromeClient = WebChromeClient()
    webViewClient = object : WebViewClient() {
        override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean = true

        @Suppress("DEPRECATION")
        override fun shouldOverrideUrlLoading(view: WebView?, url: String?): Boolean = true

        override fun shouldInterceptRequest(
            view: WebView?,
            request: WebResourceRequest?,
        ): WebResourceResponse? {
            val scheme = request?.url?.scheme?.lowercase().orEmpty()
            return if (scheme in LOCAL_SCHEMES) null else blockedResponse()
        }
    }
}

private fun blockedResponse(): WebResourceResponse =
    WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(ByteArray(0)))

private val LOCAL_SCHEMES = setOf("about", "data", "blob", "javascript")
