// Files attached to or mentioned in a user message. Stored events carry a
// `files` metadata array; older events and optimistic messages fall back to
// `@path` mentions in the text.

import { mentions } from "./parse"
import { fromServerPath, referenceKey, type FileReference } from "./reference"

interface FileMeta {
  path?: unknown
  name?: unknown
  media_type?: unknown
  kind?: unknown
}

function pathKey(path: string): string {
  return path.replace(/\\/g, "/").replace(/^\.\//, "")
}

function mentionLine(ref: FileReference, list: FileReference[]): number | undefined {
  const key = pathKey(ref.path)
  const match = list.find((item) => {
    const other = pathKey(item.path)
    return item.line !== undefined && (other === key || other.endsWith(`/${key}`) || key.endsWith(`/${other}`))
  })
  return match?.line
}

export function userFiles(meta: unknown, text: string): FileReference[] {
  const mentioned = mentions(text)
  const out: FileReference[] = []
  const seen = new Set<string>()
  const push = (ref: FileReference | null) => {
    if (!ref) return
    const key = referenceKey(ref)
    if (seen.has(key)) return
    seen.add(key)
    out.push(ref)
  }
  if (Array.isArray(meta)) {
    for (const raw of meta) {
      const file = raw as FileMeta
      if (!file || typeof file.path !== "string" || !file.path.trim()) continue
      // Images already render as thumbnails from the message blocks.
      if (file.kind === "image") continue
      const ref = fromServerPath(
        file.path,
        typeof file.name === "string" ? file.name : undefined,
        typeof file.media_type === "string" ? file.media_type : undefined,
      )
      if (!ref) continue
      const line = mentionLine(ref, mentioned)
      if (line !== undefined) ref.line = line
      push(ref)
    }
  }
  if (out.length > 0) return out
  for (const ref of mentioned) push(ref)
  return out
}
