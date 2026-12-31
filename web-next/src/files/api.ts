// File reads for the viewer. A probe asks for one byte so the panel learns the
// size, MIME type and ETag before it loads the file. Text comes through fetch
// as UTF-8; images and PDFs load straight from the read URL with the session
// cookie, so the browser handles decoding and rendering.

import { ApiError } from "../oi/http"
import type { FileTarget } from "./target"

export interface FileProbe {
  notModified: boolean
  size: number | null
  mime: string
  etag: string
  lastModified: string
}

function targetQuery(target: FileTarget, version?: string): string {
  const q = new URLSearchParams({ path: target.path, cwd: target.cwd })
  if (version) q.set("v", version)
  return q.toString()
}

export function fileReadUrl(target: FileTarget): string {
  return `/v1/fs/read?${targetQuery(target)}`
}

/** Read URL with a version value, so a changed image or PDF reloads. */
export function fileRawUrl(target: FileTarget, version?: string): string {
  return `/v1/fs/read?${targetQuery(target, version)}`
}

export function fileWatchUrl(target: FileTarget): string {
  return `/v1/fs/watch?${targetQuery(target)}`
}

async function errorFrom(res: Response): Promise<ApiError> {
  const text = await res.text().catch(() => "")
  let message = res.statusText
  try {
    const data = JSON.parse(text)
    if (typeof data?.error === "string") message = data.error
    else if (typeof data?.error?.message === "string") message = data.error.message
    else if (typeof data === "string") message = data
  } catch {
    if (text) message = text
  }
  return new ApiError(res.status, message || `Request failed (${res.status})`)
}

export function parseContentRange(header: string | null): number | null {
  if (!header) return null
  const match = /^bytes\s+(?:\d+-\d+|\*)\/(\d+|\*)$/i.exec(header.trim())
  if (!match || match[1] === "*") return null
  const total = Number(match[1])
  return Number.isFinite(total) ? total : null
}

export async function probeFile(
  target: FileTarget,
  opts: { signal?: AbortSignal; etag?: string } = {},
): Promise<FileProbe> {
  const headers: Record<string, string> = { Range: "bytes=0-0" }
  if (opts.etag) headers["If-None-Match"] = opts.etag
  const res = await fetch(fileReadUrl(target), { credentials: "same-origin", headers, signal: opts.signal })
  if (res.status === 304) {
    await res.body?.cancel().catch(() => {})
    return { notModified: true, size: null, mime: "", etag: opts.etag ?? "", lastModified: "" }
  }
  if (!res.ok) throw await errorFrom(res)
  const range = parseContentRange(res.headers.get("content-range"))
  let size = range
  if (size === null && res.status === 200) {
    const length = Number(res.headers.get("content-length"))
    if (Number.isFinite(length)) size = length
  }
  const mime = (res.headers.get("content-type") ?? "").split(";")[0].trim()
  const etag = res.headers.get("etag") ?? ""
  const lastModified = res.headers.get("last-modified") ?? ""
  // Drain the single probe byte so the connection can be reused.
  await res.arrayBuffer().catch(() => {})
  return { notModified: false, size, mime, etag, lastModified }
}

/**
 * Reads a file as UTF-8 text. Returns null when the bytes look binary: a NUL
 * in the first 8 KiB or invalid UTF-8. The caller then shows a summary instead.
 */
export async function readFileText(target: FileTarget, signal?: AbortSignal): Promise<string | null> {
  const res = await fetch(fileReadUrl(target), { credentials: "same-origin", signal })
  if (!res.ok) throw await errorFrom(res)
  const buffer = await res.arrayBuffer()
  const bytes = new Uint8Array(buffer)
  const sniff = Math.min(bytes.length, 8192)
  for (let i = 0; i < sniff; i++) if (bytes[i] === 0) return null
  try {
    return new TextDecoder("utf-8", { fatal: true }).decode(buffer)
  } catch {
    return null
  }
}
