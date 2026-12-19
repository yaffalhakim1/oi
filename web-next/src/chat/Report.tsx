// A structured report (the JSON a child returns for an `output_schema`) becomes
// labelled fields, anything else prose. A long JSON line must not appear as an
// escaped blob.

import { MarkDownRenderer } from "@openuidev/react-ui"
import { Fragment } from "react"
import remarkGfm from "remark-gfm"

function isJsonContainer(v: unknown): v is Record<string, unknown> | unknown[] {
  return v !== null && typeof v === "object"
}

/** Returns null for prose reports, so callers can fall back to Markdown. */
export function parseReportJson(text: string): unknown | null {
  let t = text.trim()
  const fence = /^```[A-Za-z0-9_-]*\n([\s\S]*?)\n```$/.exec(t)
  if (fence) t = fence[1].trim()
  if (!t.startsWith("{") && !t.startsWith("[")) return null
  try {
    const v: unknown = JSON.parse(t)
    return isJsonContainer(v) ? v : null
  } catch {
    return null
  }
}

const MARKDOWN_BLOCK = /(^|\n)\s{0,3}(#{1,6}\s|[-*+]\s|\d+[.)]\s|>\s|```|\|)/
const MARKDOWN_INLINE = /\*\*[^*\n]+\*\*|`[^`\n]+`|\[[^\]\n]+\]\([^)\s]+\)|~~[^~\n]+~~/

// Plain text keeps its line breaks; only text with Markdown syntax goes through
// the renderer.
function looksMarkdown(text: string): boolean {
  return MARKDOWN_BLOCK.test(text) || MARKDOWN_INLINE.test(text)
}

function ReportText({ text }: { text: string }) {
  if (!looksMarkdown(text)) return <p className="oi-report-text">{text}</p>
  return (
    <div className="oi-prose">
      <MarkDownRenderer
        textMarkdown={text}
        options={{ remarkPlugins: [[remarkGfm, { singleTilde: false }]] }}
      />
    </div>
  )
}

function ReportValue({ value }: { value: unknown }) {
  if (Array.isArray(value)) {
    return (
      <ol className="oi-report-list">
        {value.map((item, i) => (
          <li key={i}>
            <ReportValue value={item} />
          </li>
        ))}
      </ol>
    )
  }
  if (value !== null && typeof value === "object") {
    return (
      <dl className="oi-report-fields">
        {Object.entries(value as Record<string, unknown>).map(([key, item]) => (
          <Fragment key={key}>
            <dt>{key}</dt>
            <dd>
              <ReportValue value={item} />
            </dd>
          </Fragment>
        ))}
      </dl>
    )
  }
  if (typeof value === "string") return <ReportText text={value} />
  const text = value === null ? "null" : String(value)
  return <code className="oi-report-scalar">{text}</code>
}

export function Report({ text }: { text: string }) {
  const json = parseReportJson(text)
  if (json === null) return <ReportText text={text} />
  return <ReportValue value={json} />
}
