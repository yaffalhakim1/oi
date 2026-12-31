import { gzipSync } from "node:zlib"
import { createHash } from "node:crypto"
import { readFileSync, writeFileSync } from "node:fs"
import { resolve } from "node:path"
import { defineConfig, type Plugin } from "vite"
import react from "@vitejs/plugin-react"

// The API routes `oi serve` answers; the dev server forwards them.
const api = [
  "/health",
  "/session",
  "/events",
  "/commands",
  "/models",
  "/agents",
  "/project",
  "/fs",
  "/upload",
  "/permission",
  "/question",
  "/checkpoint",
  "/openapi.json",
  "/v1",
  "/auth",
]
const target = process.env.OI_SERVE_URL ?? "http://127.0.0.1:4096"

export default defineConfig({
  server: {
    port: 5174,
    proxy: Object.fromEntries(api.map((p) => [p, { target, changeOrigin: true }])),
  },
  build: {
    // one file: oi embeds it in the binary
    assetsInlineLimit: () => true,
    cssCodeSplit: false,
    modulePreload: false,
    chunkSizeWarningLimit: 4000,
    rolldownOptions: { output: { codeSplitting: false } },
  },
  plugins: [react(), singleFile()],
})

/** Inlines the script and stylesheet into index.html, then writes index.html.gz
 *  and csp.txt (the header policy that allows the inline scripts by hash). */
function singleFile(): Plugin {
  let outDir = "dist"
  let rootDir = "."
  let csp = ""
  return {
    name: "oi-single-file",
    apply: "build",
    enforce: "post",
    configResolved(config) {
      rootDir = config.root
      outDir = resolve(config.root, config.build.outDir)
    },
    generateBundle(_, bundle) {
      const page = bundle["index.html"]
      if (!page || page.type !== "asset") return
      let html = String(page.source)
      let scriptHash = ""
      for (const [name, file] of Object.entries(bundle)) {
        if (file.type === "chunk" && file.isEntry) {
          const tag = new RegExp(`<script[^>]*src="[^"]*${escape(name)}"[^>]*></script>`)
          // keep "</script" inside the code from ending the element
          const code = file.code.replace(/<\/script/gi, "<\\/script")
          scriptHash = sha256(code)
          html = html.replace(tag, () => `<script type="module">${code}</script>`)
          delete bundle[name]
        } else if (file.type === "asset" && name.endsWith(".css")) {
          const tag = new RegExp(`<link[^>]*href="[^"]*${escape(name)}"[^>]*>`)
          html = html.replace(tag, () => `<style>${String(file.source)}</style>`)
          delete bundle[name]
        }
      }
      page.source = html
      // The Mermaid iframe runs these exact scripts inside a sandboxed blob
      // document, which inherits this page's CSP.
      const mermaid = safeScript(readFileSync(resolve(rootDir, "node_modules/mermaid/dist/mermaid.min.js"), "utf8"))
      const frame = safeScript(readFileSync(resolve(rootDir, "src/chat/mermaid-frame.js"), "utf8"))
      const scriptSrc = [
        scriptHash ? `'${scriptHash}'` : "",
        `'${sha256(mermaid)}'`,
        `'${sha256(frame)}'`,
      ].filter(Boolean).join(" ")
      csp = [
        "default-src 'none'",
        `script-src ${scriptSrc}`,
        "style-src 'self' 'unsafe-inline'",
        "img-src 'self' data: blob:",
        "font-src 'self' data:",
        "connect-src 'self'",
        "frame-src 'self' blob:",
        "base-uri 'none'",
        "form-action 'self'",
        "object-src 'none'",
        "frame-ancestors 'none'",
      ].join("; ")
    },
    closeBundle() {
      const path = resolve(outDir, "index.html")
      writeFileSync(`${path}.gz`, gzipSync(readFileSync(path), { level: 9 }))
      // Writing into outDir during generateBundle stops Vite from emitting
      // index.html on a fresh checkout, so csp.txt is written after the bundle.
      writeFileSync(resolve(outDir, "csp.txt"), csp)
    },
  }
}

function safeScript(s: string) {
  return s.replace(/<\/script/gi, "<\\/script")
}

function sha256(s: string) {
  return `sha256-${createHash("sha256").update(s).digest("base64")}`
}

function escape(s: string) {
  return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
}
