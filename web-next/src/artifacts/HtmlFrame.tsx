// Artifact HTML runs in an opaque-origin iframe. Scripts may run, but network,
// forms, nested frames and top navigation are blocked.

import { useEffect, useState } from "react"

const CSP = [
  "default-src 'none'",
  "img-src data: blob:",
  "style-src 'unsafe-inline'",
  "script-src 'unsafe-inline'",
  "connect-src 'none'",
  "frame-src 'none'",
  "form-action 'none'",
  "base-uri 'none'",
].join("; ")

function frameDocument(html: string): string {
  const meta = `<meta http-equiv="Content-Security-Policy" content="${CSP}">`
  return `<!doctype html><meta charset="utf-8">${meta}${html}`
}

export function HtmlFrame({ html }: { html: string }) {
  const [url, setUrl] = useState("")

  useEffect(() => {
    const doc = frameDocument(html)
    const next = URL.createObjectURL(new Blob([doc], { type: "text/html;charset=utf-8" }))
    setUrl(next)
    return () => URL.revokeObjectURL(next)
  }, [html])

  if (!url) return null
  return (
    <iframe
      className="oi-artifact-html"
      title="Artifact HTML"
      sandbox="allow-scripts"
      referrerPolicy="no-referrer"
      src={url}
    />
  )
}
