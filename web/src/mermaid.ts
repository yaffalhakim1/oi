// Mermaid diagrams in model output.
//
// Marked turns ```mermaid fences into <pre><code class="language-mermaid">.
// After the sanitized HTML is in the DOM, each block is replaced by the SVG
// Mermaid renders for it. That SVG is sanitized separately: it carries `style`
// attributes the prose sanitizer forbids, and the page holds a token that can
// run commands, so it must never be injected raw.
//
// How mermaid is loaded, and why not `import`:
// - its ESM entry loads each diagram type with import(), which a single-file
//   build cannot serve (Vite injects __VITE_PRELOAD__ helpers that do not exist);
// - bundling the UMD build collides with the bundler's CommonJS interop and
//   throws while reading its own namespace object.
// So the UMD source is imported as text (`?raw`) and appended as a real script
// the first time a diagram appears. It then installs window.mermaid exactly as
// it would from a <script src>, and nothing is fetched over the network.

import DOMPurify from "dompurify"
import mermaidSource from "mermaid/dist/mermaid.min.js?raw"
import { resolved } from "./theme"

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

function ensure(theme: string) {
  if (initialised === theme) return
  const m = api()
  if (!m) return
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

/**
 * Renders Mermaid under `root`. Idempotent and cheap to call on every token:
 * rendered blocks are skipped unless the color scheme changed.
 */
export async function renderMermaid(root: HTMLElement) {
  try {
    const pending = Array.from(root.querySelectorAll<HTMLElement>("pre > code.language-mermaid, pre > code.lang-mermaid"))
    const theme = resolved() === "dark" ? "dark" : "default"
    const stale = Array.from(root.querySelectorAll<HTMLElement>(".mermaid-block[data-src], pre[data-src]")).filter(
      (b) => b.getAttribute("data-theme") !== theme,
    )
    if (!pending.length && !stale.length) return

    ensure(theme)
    for (const code of pending) {
      const pre = code.parentElement
      if (!pre) continue
      const src = code.textContent ?? ""
      pre.setAttribute("data-src", src)
      await draw(pre, src, theme)
    }
    for (const block of stale) {
      await draw(block, block.getAttribute("data-src") ?? "", theme)
    }
  } catch {
    // A diagram is never worth breaking the transcript for. The source stays.
  }
}

async function draw(host: HTMLElement, src: string, theme: string) {
  const m = api()
  if (!m) return
  try {
    const { svg } = await m.render(`oi-mermaid-${++seq}`, src)
    const wrapper = document.createElement("div")
    wrapper.className = "mermaid-block"
    wrapper.setAttribute("data-src", src)
    wrapper.setAttribute("data-theme", theme)
    // The labels are <text> now (htmlLabels is off), so the SVG profile alone
    // is enough: no HTML has to be allowed through here.
    wrapper.innerHTML = DOMPurify.sanitize(svg, {
      USE_PROFILES: { svg: true, svgFilters: true },
      ADD_ATTR: ["style", "class", "dominant-baseline", "text-anchor"],
    })
    host.replaceWith(wrapper)
  } catch (e) {
    console.warn("oi: mermaid render failed", e)
    const pre = document.createElement("pre")
    pre.className = "code"
    pre.setAttribute("data-src", src)
    pre.setAttribute("data-theme", theme)
    pre.textContent = src
    host.replaceWith(pre)
  }
}
