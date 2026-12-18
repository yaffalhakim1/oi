package dev.oi.android.ui.artifacts

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.view.ViewGroup
import android.webkit.JavascriptInterface
import android.webkit.WebView
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.unit.dp
import org.json.JSONObject

/**
 * Renders Mermaid source to SVG in a locked-down WebView.
 *
 * The Mermaid library ships as a local asset. Network loads are disabled, so a
 * diagram cannot fetch remote resources. A failed render shows the error
 * instead of failing silently.
 */
@Composable
internal fun MermaidDiagram(
    code: String,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val dark = isSystemInDarkTheme()
    val density = LocalDensity.current.density
    val html = remember(code, dark) { MermaidAssets.html(context, code, dark) }
    var heightDp by remember(code, dark) { mutableIntStateOf(220) }

    val webView = remember(html, density) {
        WebView(context).apply {
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
            )
            configureSandbox(javaScript = true)
            setBackgroundColor(android.graphics.Color.TRANSPARENT)
            addJavascriptInterface(
                MermaidHeightBridge { px ->
                    Handler(Looper.getMainLooper()).post {
                        heightDp = (px / density).toInt().coerceIn(120, 1600)
                    }
                },
                "OiMermaid",
            )
            loadDataWithBaseURL(null, html, "text/html", "utf-8", null)
        }
    }
    DisposableEffect(webView) {
        onDispose {
            webView.removeJavascriptInterface("OiMermaid")
            webView.destroy()
        }
    }
    AndroidView(
        factory = { webView },
        modifier = modifier
            .fillMaxWidth()
            .height(heightDp.dp),
        update = { },
    )
}

internal class MermaidHeightBridge(private val onHeight: (Int) -> Unit) {
    @JavascriptInterface
    fun rendered(px: Int) {
        onHeight(px)
    }
}

private object MermaidAssets {
    @Volatile
    private var scriptCache: String? = null

    private fun script(context: Context): String {
        scriptCache?.let { return it }
        return synchronized(this) {
            scriptCache ?: runCatching {
                context.applicationContext.assets.open("mermaid.min.js")
                    .bufferedReader(Charsets.UTF_8)
                    .use { it.readText() }
            }.getOrDefault("").also { scriptCache = it }
        }
    }

    fun html(context: Context, code: String, dark: Boolean): String {
        val source = scriptSafety(script(context))
        val codeJson = scriptSafety(JSONObject.quote(code))
        val theme = if (dark) "dark" else "default"
        val pageColor = if (dark) "#141414" else "#ffffff"
        return """
            <!doctype html>
            <html><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <style>
              html, body { margin: 0; padding: 6px; background: transparent; color: $pageColor; }
              #out { display: flex; justify-content: center; }
              #out svg { max-width: 100%; height: auto; }
              #err { display: none; font: 13px sans-serif; color: #b3261e; white-space: pre-wrap; padding: 8px; }
            </style></head>
            <body><div id="out"></div><div id="err"></div>
            <script>$source</script>
            <script>
            (function () {
              var code = $codeJson;
              var out = document.getElementById('out');
              var err = document.getElementById('err');
              function report() {
                var h = Math.max(
                  document.documentElement.scrollHeight,
                  document.body ? document.body.scrollHeight : 0
                );
                if (window.OiMermaid && window.OiMermaid.rendered) {
                  window.OiMermaid.rendered(Math.ceil(h));
                }
              }
              function fail(e) {
                out.style.display = 'none';
                err.style.display = 'block';
                err.textContent = 'Could not render Mermaid diagram: ' + (e && e.message ? e.message : e);
                report();
              }
              try {
                if (!window.mermaid) throw new Error('mermaid is not available');
                window.mermaid.initialize({
                  startOnLoad: false,
                  securityLevel: 'strict',
                  theme: '$theme',
                  htmlLabels: false,
                  themeVariables: { fontFamily: 'sans-serif', fontSize: '14px' }
                });
                Promise.resolve(window.mermaid.render('oi-mermaid', code)).then(function (result) {
                  out.innerHTML = String((result && result.svg) || '');
                  var svg = out.querySelector('svg');
                  if (svg) { svg.style.maxWidth = '100%'; svg.style.height = 'auto'; }
                  requestAnimationFrame(function () { report(); setTimeout(report, 150); });
                }, fail);
              } catch (e) {
                fail(e);
              }
            })();
            </script></body></html>
        """.trimIndent()
    }

    private fun scriptSafety(source: String): String =
        source.replace(Regex("</script", RegexOption.IGNORE_CASE), "<\\/script")
}
