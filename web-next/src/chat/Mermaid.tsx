// Mermaid diagrams in model output. Mermaid runs inside a sandboxed iframe
// with an opaque origin (allow-scripts only): it cannot read the app's DOM,
// cookies or API, and only returns SVG text that is sanitized here before it
// reaches the page. The web build generates CSP hashes for the inline scripts
// that the iframe document inherits.

import DOMPurify from "dompurify"
import { useTheme } from "@openuidev/react-ui"
import mermaidSource from "mermaid/dist/mermaid.min.js?raw"
import frameSource from "./mermaid-frame.js?raw"
import { useEffect, useState } from "react"

interface PendingRender {
  resolve: (svg: string) => void
  reject: (e: Error) => void
  timer: number
}

let framePromise: Promise<HTMLIFrameElement> | null = null
let seq = 0
const pending = new Map<number, PendingRender>()

function scriptText(source: string): string {
  return source.replace(/<\/script/gi, "<\\/script")
}

function sanitize(svg: string): string {
  return DOMPurify.sanitize(svg, {
    USE_PROFILES: { svg: true, svgFilters: true },
    ADD_ATTR: ["style", "class", "dominant-baseline", "text-anchor"],
    FORBID_TAGS: ["foreignObject", "script", "iframe", "object", "embed"],
  })
}

function fail(id: number, message: string) {
  const p = pending.get(id)
  if (!p) return
  pending.delete(id)
  window.clearTimeout(p.timer)
  p.reject(new Error(message))
}

function ensureFrame(): Promise<HTMLIFrameElement> {
  if (framePromise) return framePromise
  const promise = new Promise<HTMLIFrameElement>((resolve, reject) => {
    const frame = document.createElement("iframe")
    frame.setAttribute("sandbox", "allow-scripts")
    frame.setAttribute("aria-hidden", "true")
    frame.tabIndex = -1
    frame.title = "Mermaid diagram renderer"
    frame.style.position = "fixed"
    frame.style.width = "1px"
    frame.style.height = "1px"
    frame.style.left = "-10000px"
    frame.style.top = "0"
    frame.style.border = "0"
    frame.style.opacity = "0"
    frame.style.pointerEvents = "none"

    let ready = false
    const timeout = window.setTimeout(() => {
      if (ready) return
      window.removeEventListener("message", onMessage)
      reject(new Error("mermaid frame timed out"))
    }, 15000)

    function onMessage(event: MessageEvent) {
      if (event.source !== frame.contentWindow) return
      const data = event.data
      if (!data || typeof data !== "object") return
      if (data.type === "oi-mermaid-ready" && !ready) {
        ready = true
        window.clearTimeout(timeout)
        resolve(frame)
        return
      }
      if (data.type !== "oi-mermaid-result" || typeof data.id !== "number") return
      if (typeof data.error === "string") return fail(data.id, data.error)
      if (typeof data.svg !== "string") return fail(data.id, "mermaid returned no SVG")
      const p = pending.get(data.id)
      if (!p) return
      pending.delete(data.id)
      window.clearTimeout(p.timer)
      p.resolve(sanitize(data.svg))
    }

    window.addEventListener("message", onMessage)
    // Mermaid's source contains non-ASCII characters; without a UTF-8 charset
    // the blob document would decode them differently and fail the CSP hash.
    const html = `<!doctype html><html><head><meta charset="utf-8"></head><body style="margin:0;background:transparent"><script>${scriptText(mermaidSource)}</script><script>${scriptText(frameSource)}</script></body></html>`
    frame.src = URL.createObjectURL(new Blob([html], { type: "text/html;charset=utf-8" }))
    document.body.appendChild(frame)
  })
  framePromise = promise
  promise.catch(() => {
    if (framePromise === promise) framePromise = null
  })
  return promise
}

async function renderSvg(code: string, theme: string): Promise<string> {
  const frame = await ensureFrame()
  const id = ++seq
  return new Promise<string>((resolve, reject) => {
    const timer = window.setTimeout(() => fail(id, "mermaid render timed out"), 20000)
    pending.set(id, { resolve, reject, timer })
    const target = frame.contentWindow
    if (!target) {
      fail(id, "mermaid frame is not available")
      return
    }
    target.postMessage({ type: "oi-mermaid-render", id, code, theme }, "*")
  })
}

function prefersDark(): boolean {
  return typeof window !== "undefined" && !!window.matchMedia?.("(prefers-color-scheme: dark)").matches
}

export function MermaidDiagram({ code }: { code: string }) {
  const theme = useTheme() as { mode?: string } | undefined
  const mode = theme?.mode
  const resolved = mode === "dark" || mode === "light" ? mode : prefersDark() ? "dark" : "light"
  const mermaidTheme = resolved === "dark" ? "dark" : "default"
  const [svg, setSvg] = useState("")
  const [failed, setFailed] = useState(false)

  useEffect(() => {
    let cancelled = false
    setFailed(false)
    // Streaming changes the code every token; wait for a pause before drawing.
    const timer = window.setTimeout(() => {
      renderSvg(code, mermaidTheme).then(
        (out) => {
          if (!cancelled) setSvg(out)
        },
        (e) => {
          if (cancelled) return
          console.warn("oi: mermaid render failed", e)
          setSvg("")
          setFailed(true)
        },
      )
    }, 120)
    return () => {
      cancelled = true
      window.clearTimeout(timer)
    }
  }, [code, mermaidTheme])

  if (failed || !svg) {
    return (
      <div className="oi-mermaid">
        <pre className="oi-code oi-mermaid__code">
          <code>{code}</code>
        </pre>
      </div>
    )
  }
  return <div className="oi-mermaid" dangerouslySetInnerHTML={{ __html: svg }} />
}
