// How a sub-agent's final report is read. Some children answer with one JSON
// object (the `output_schema` shape), others with prose. The chip popover and
// the child's own transcript share this reader, so both show the same fields.

function isJsonContainer(v: unknown): v is Record<string, unknown> | unknown[] {
  return v !== null && typeof v === "object"
}

/**
 * The report as JSON, when it is JSON: a child asked for an `output_schema`
 * answers with one object, sometimes fenced. Returns null for prose reports.
 */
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

/** True when the text uses Markdown syntax, so it can render as prose. */
export function looksMarkdown(text: string): boolean {
  return MARKDOWN_BLOCK.test(text) || MARKDOWN_INLINE.test(text)
}
