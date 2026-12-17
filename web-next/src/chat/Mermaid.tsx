// Mermaid diagrams in model output. The UMD build is imported as text and
// appended as a real script once: its ESM entry loads diagram types with
// import(), which a single-file build cannot serve, and bundling the UMD build
// collides with the bundler's CommonJS interop.

import DOMPurify from "dompurify"
import { useTheme } from "@openuidev/react-ui"
import mermaidSource from "mermaid/dist/mermaid.min.js?raw"
import { useEffect, useState } from "react"

let mermaid: any = null
let initialised = ""
let seq = 0

function api(): any {
  if (mermaid) return mermaid
  if ((globalThis as any).mermaid) {
    mermaid = (globalThis as any).mermaid
    return mermaid
  }
  const script = document.createElement("script")
  script.textContent = mermaidSource
  document.head.appendChild(script)
  script.remove()
  mermaid = (globalThis as any).mermaid ?? null
  if (!mermaid) console.warn("oi: mermaid did not install its global")
  return mermaid
}

function ensure(m: any, theme: string) {
  if (initialised === theme) return
  // `htmlLabels: false` keeps node labels as SVG <text>. With HTML labels
  // mermaid puts them in <foreignObject><div>, and the sanitizer that must run
  // on this SVG (it sits beside a token that can run commands) drops the HTML
  // children, leaving empty boxes.
  m.initialize({
    startOnLoad: false,
    securityLevel: "strict",
    theme,
    htmlLabels: false,
    themeVariables: { fontFamily: "Inter, ui-sans-serif, system-ui, sans-serif", fontSize: "14px" },
  })
  initialised = theme
}

async function renderSvg(code: string, theme: string): Promise<string> {
  const m = api()
  if (!m) throw new Error("mermaid is not available")
  ensure(m, theme)
  const { svg } = await m.render(`oi-mermaid-${++seq}`, code)
  return String(
    DOMPurify.sanitize(svg, {
      USE_PROFILES: { svg: true, svgFilters: true },
      ADD_ATTR: ["style", "class", "dominant-baseline", "text-anchor"],
    }),
  )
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
