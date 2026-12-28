// Tool input, diff and result blocks. Long output collapses to a preview so a
// single command cannot flood the transcript.

import { useState } from "react"
import { CopyButton } from "./CopyButton"

/** Lines shown before the block offers to expand. */
const PREVIEW_LINES = 12

function toneOf(line: string, diff: boolean): string {
  if (!diff) return ""
  if (line.startsWith("@@")) return " oi-diff__hunk"
  if (line.startsWith("+") && !line.startsWith("+++")) return " oi-diff__add"
  if (line.startsWith("-") && !line.startsWith("---")) return " oi-diff__del"
  return ""
}

export function CodeBlock(props: {
  label: string
  text: string
  diff?: boolean
  error?: boolean
  /** Cap output and offer an expand control. Input blocks stay whole. */
  cap?: boolean
}) {
  const lines = props.text.replace(/\n$/, "").split("\n")
  const hidden = props.cap ? Math.max(0, lines.length - PREVIEW_LINES) : 0
  const shown = hidden > 0 ? lines.slice(0, PREVIEW_LINES) : lines
  const errorClass = props.error ? " oi-code--error" : ""
  const [expanded, setExpanded] = useState(false)

  return (
    <div className="oi-codeblock">
      <div className="oi-codeblock__bar">
        <span className="oi-label">{props.label}</span>
        <CopyButton text={props.text} ariaLabel={`Copy ${props.label}`} />
      </div>
      <pre className={`oi-code${errorClass}${props.diff ? " oi-diff" : ""}`}>
        {shown.map((line, i) => (
          <span key={i} className={`oi-diff__line${toneOf(line, !!props.diff)}`}>
            {line || " "}
          </span>
        ))}
      </pre>
      {hidden > 0 && (
        <details className="oi-codeblock__more" onToggle={(e) => setExpanded(e.currentTarget.open)}>
          <summary>{`Show all ${lines.length} lines`}</summary>
          {expanded && (
            <pre className={`oi-code${errorClass}`}>
              {lines.slice(PREVIEW_LINES).map((line, i) => (
                <span key={i} className="oi-diff__line">
                  {line || " "}
                </span>
              ))}
            </pre>
          )}
        </details>
      )}
    </div>
  )
}
