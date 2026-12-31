// Decides how a probed file is shown. Text is read into the panel; images and
// PDFs load from their read URL. A file above its preview limit or outside the
// readable kinds opens as a summary with a download link.

import { readFileText, type FileProbe } from "./api"
import { isMarkdown, kindOf, type FileKind, type FileReference } from "./reference"
import type { FileTarget } from "./target"

export const FULL_LIMIT = 8 * 1024 * 1024
export const TEXT_LIMIT = 2 * 1024 * 1024
export const MARKDOWN_LIMIT = 1024 * 1024

export type PreviewMode = "markdown" | "source" | "image" | "pdf" | "summary"

export interface PreviewData {
  mode: PreviewMode
  kind: FileKind
  text?: string
  note?: string
}

function fits(size: number | null, limit: number): boolean {
  return size === null || size <= limit
}

const TOO_LARGE = "This file is too large to preview."
const BINARY = "This file is not readable as text."

export async function loadPreview(
  target: FileTarget,
  ref: FileReference,
  probe: FileProbe,
  signal?: AbortSignal,
): Promise<PreviewData> {
  const mime = probe.mime || ref.mime
  const kind = kindOf(ref.name, mime)
  const size = probe.size
  if (kind === "text") {
    if (isMarkdown(ref.name, mime) && fits(size, MARKDOWN_LIMIT)) {
      const text = await readFileText(target, signal)
      return text === null ? { mode: "summary", kind, note: BINARY } : { mode: "markdown", kind, text }
    }
    if (!isMarkdown(ref.name, mime) && fits(size, TEXT_LIMIT)) {
      const text = await readFileText(target, signal)
      return text === null ? { mode: "summary", kind, note: BINARY } : { mode: "source", kind, text }
    }
    return { mode: "summary", kind, note: TOO_LARGE }
  }
  if (kind === "image" || kind === "pdf") {
    return fits(size, FULL_LIMIT) ? { mode: kind, kind } : { mode: "summary", kind, note: TOO_LARGE }
  }
  return {
    mode: "summary",
    kind,
    note: kind === "video" || kind === "audio" ? "This file opens with its download link." : "This file cannot be previewed.",
  }
}
