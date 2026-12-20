// Copy actions for transcript text. The clipboard API needs a secure context,
// and the daemon is often plain http, so a selection fallback stays in place.

import { useEffect, useRef, useState } from "react"

export async function copyText(text: string): Promise<boolean> {
  try {
    if (navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text)
      return true
    }
  } catch {
    // fall through to the selection fallback
  }
  const sink = document.createElement("textarea")
  sink.value = text
  sink.readOnly = true
  sink.className = "oi-copy-sink"
  document.body.append(sink)
  sink.select()
  let ok = false
  try {
    ok = document.execCommand("copy")
  } catch {
    ok = false
  }
  sink.remove()
  return ok
}

export function CopyButton(props: {
  text: string
  label?: string
  ariaLabel?: string
  className?: string
}) {
  const [copied, setCopied] = useState(false)
  const timer = useRef<number | undefined>(undefined)

  useEffect(
    () => () => {
      if (timer.current) window.clearTimeout(timer.current)
    },
    [],
  )

  const copy = () => {
    void copyText(props.text).then((ok) => {
      if (!ok) return
      setCopied(true)
      if (timer.current) window.clearTimeout(timer.current)
      timer.current = window.setTimeout(() => setCopied(false), 1500)
    })
  }

  return (
    <button
      type="button"
      className={props.className ?? "oi-text-btn"}
      aria-label={props.ariaLabel ?? props.label ?? "Copy"}
      onClick={copy}
    >
      {copied ? "Copied" : (props.label ?? "Copy")}
    </button>
  )
}
