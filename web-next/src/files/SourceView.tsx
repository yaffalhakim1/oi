// Numbered source view for a text file. When the reference names a line, that
// line is highlighted and centered in the panel by its mount callback ref.

import { useMemo } from "react"

function centerLine(el: HTMLSpanElement | null): void {
  if (!el) return
  const scroller = el.closest(".oi-files__body")
  if (!(scroller instanceof HTMLElement)) return
  const rect = el.getBoundingClientRect()
  const box = scroller.getBoundingClientRect()
  scroller.scrollTop += rect.top - box.top - box.height / 2 + rect.height / 2
}

export function SourceView({ text, line }: { text: string; line?: number }) {
  const lines = useMemo(() => {
    const normalized = text.replace(/\r\n?/g, "\n")
    if (!normalized) return []
    return normalized.replace(/\n$/, "").split("\n")
  }, [text])

  return (
    <pre className="oi-file-source">
      {lines.map((value, index) => {
        const number = index + 1
        const active = number === line
        return (
          <span
            key={number}
            ref={active ? centerLine : undefined}
            className={`oi-file-source__line${active ? " is-target" : ""}`}
          >
            <span className="oi-file-source__no" aria-hidden="true">
              {number}
            </span>
            <span className="oi-file-source__text">{value}</span>
          </span>
        )
      })}
    </pre>
  )
}
