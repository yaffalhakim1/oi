// Recognizes file paths in markdown and user text. The rules are deliberately
// strict: an agent writes routes, flags and member access as inline code just
// as often as it writes real paths, so inline code only counts when the last
// part has a recognizable file name.

import {
  KNOWN_FILE_NAMES,
  extensionOf,
  isViewableName,
  makeReference,
  referenceKey,
  type FileReference,
} from "./reference"

export const FILE_HREF_PREFIX = "#oi-file="

const URL_SCHEME_PREFIX = /^[A-Za-z][A-Za-z0-9+.-]*:\/\//
const SCHEME_PREFIX = /^[A-Za-z][A-Za-z0-9+.-]*:(?!\d+(?::\d+)?$)/
const WINDOWS_ABSOLUTE = /^[A-Za-z]:[\\/]/
const WINDOWS_DRIVE_IN_FILE_URL = /^\/[A-Za-z]:\//
const COLON_LOCATION = /:(\d+)(?::\d+)?$/
const ANCHOR_LOCATION = /#L(\d+)(?:-L?\d+)?$/i
const LINE_ANCHOR = /#L\d+(?:-L?\d+)?$/i
const CODE_BREAKERS = /[\s()\[\]{}*+=<>|&^"';,$`]/
// C0 controls and the C1 block: a decoded path with one is not a real path.
const CONTROL_CHARS = /[\u0000-\u001f\u007f-\u009f]/
const TRAILING_PUNCTUATION = /[.,;!?)\]}'"]+$/
const UPPER_START = /^\p{Lu}/u
const MENTION_OPENERS = new Set(["(", "[", '"', "'"])
const MEMBER_ACCESS_SUFFIXES = new Set(["json", "map", "log", "lock", "env"])

/**
 * Splits a trailing `:line`, `:line:col`, `#L42` or `#L42-L50` off a raw path
 * and builds a reference from the rest. Null when nothing is left.
 */
export function withLocation(raw: string): FileReference | null {
  let path = raw
  let line: number | undefined
  const colon = COLON_LOCATION.exec(path)
  if (colon) {
    line = toLine(colon[1])
    path = path.slice(0, colon.index)
  } else {
    const anchor = ANCHOR_LOCATION.exec(path)
    if (anchor) {
      line = toLine(anchor[1])
      path = path.slice(0, anchor.index)
    }
  }
  if (path === "" || path === "/" || path === "~" || path === "." || path === "..") return null
  return makeReference(path, line)
}

/**
 * Inline code that reads as a file path. The last component needs a recognized
 * extension or file name, so API routes, flags and identifiers stay code.
 */
export function fromInlineCode(code: string): FileReference | null {
  const text = code.replace(/^[ \t]+/, "").replace(/[ \t]+$/, "")
  if (text.length < 2 || text.length > 512) return null
  if (URL_SCHEME_PREFIX.test(text)) return null
  if (CODE_BREAKERS.test(text)) return null
  if (text.startsWith("-") || text.startsWith("@")) return null
  const reference = withLocation(text)
  if (!reference || !isViewableName(reference.name)) return null
  if (isMemberAccess(reference)) return null
  return reference
}

/**
 * A Markdown link's destination when it names a local file: a relative or
 * absolute path, `~/...`, or a `file://` URL. Web schemes, fragments and
 * queries are not files.
 */
export function fromLink(destination: string): FileReference | null {
  let value = destination.trim().replace(/\\/g, "/")
  if (value === "" || value.startsWith("#") || value.startsWith("?") || value.startsWith("//")) return null
  if (value.toLowerCase().startsWith("file:")) {
    const parsed = parseFileUrl(value)
    if (!parsed) return null
    const [host, urlPath] = parsed
    if (host && host !== "localhost") return null
    value = urlPath
    // `file:///C:/Users/kit/a.pdf` names a Windows path.
    if (WINDOWS_DRIVE_IN_FILE_URL.test(value)) value = value.slice(1)
  } else if (!WINDOWS_ABSOLUTE.test(value) && SCHEME_PREFIX.test(value)) {
    return null
  } else {
    const anchor = LINE_ANCHOR.exec(value)?.[0] ?? ""
    value = beforeFirst(beforeFirst(value, "#"), "?")
    value = (percentDecode(value) ?? value) + anchor
  }
  if (value === "" || CONTROL_CHARS.test(value)) return null
  const reference = withLocation(value)
  // A relative web link such as `docs/guide` is not a file; only a
  // recognizable file name becomes a viewer link.
  if (!reference || !isViewableName(reference.name)) return null
  return reference
}

/**
 * Files mentioned as `@path` in a prompt, for older stored messages that carry
 * no file metadata. The same start-of-word rule as the composer keeps
 * `someone@example.com` out.
 */
export function mentions(text: string): FileReference[] {
  const out = new Map<string, FileReference>()
  let i = 0
  while (i < text.length) {
    const at = text.indexOf("@", i)
    if (at < 0) break
    i = at + 1
    const prev = at > 0 ? text[at - 1] : " "
    if (!isMentionOpener(prev)) continue
    if (at + 1 >= text.length) continue
    const raw = text[at + 1] === '"' ? quotedMention(text, at) : bareMention(text, at)
    if (!raw) continue
    i = raw.next
    const reference = mentionReference(raw.value)
    if (!reference) continue
    const key = referenceKey(reference)
    if (!out.has(key)) out.set(key, reference)
  }
  return [...out.values()]
}

/** The `#oi-file=` link that carries a reference through a Markdown anchor. */
export function fileHref(ref: FileReference): string {
  const params = new URLSearchParams()
  params.set("path", ref.path)
  if (ref.line) params.set("line", String(ref.line))
  return `${FILE_HREF_PREFIX}${params.toString()}`
}

/** Reads a `#oi-file=` link back, and falls back to a plain destination. */
export function fileRefFromHref(href: string): FileReference | null {
  if (!href.startsWith(FILE_HREF_PREFIX)) return fromLink(href)
  const params = new URLSearchParams(href.slice(FILE_HREF_PREFIX.length))
  const path = params.get("path")
  if (!path) return null
  const line = positiveLine(params.get("line"))
  return makeReference(path, line)
}

export { fromInlineCode as fileReferenceFromInlineCode, fromLink as fileReferenceFromLink }

interface Mention {
  value: string
  next: number
}

function isMentionOpener(prev: string): boolean {
  return /\s/.test(prev) || MENTION_OPENERS.has(prev)
}

function quotedMention(text: string, at: number): Mention | null {
  const end = text.indexOf('"', at + 2)
  if (end < 0) return null
  return { value: text.slice(at + 2, end), next: end + 1 }
}

function bareMention(text: string, at: number): Mention {
  let end = at + 1
  while (end < text.length && !/\s/.test(text[end])) end++
  return { value: text.slice(at + 1, end), next: end }
}

function mentionReference(raw: string): FileReference | null {
  const cleaned = raw.replace(TRAILING_PUNCTUATION, "")
  if (cleaned === "") return null
  const reference = withLocation(cleaned)
  if (!reference || !isViewableName(reference.name)) return null
  return reference
}

/** `Config.json` style member access is not a path, so it stays plain code. */
function isMemberAccess(ref: FileReference): boolean {
  if (ref.path.includes("/")) return false
  if (KNOWN_FILE_NAMES.has(ref.name.toLowerCase())) return false
  if (!UPPER_START.test(ref.name)) return false
  return MEMBER_ACCESS_SUFFIXES.has(extensionOf(ref.name))
}

function parseFileUrl(value: string): [string | null, string] | null {
  let rest = value.slice("file:".length)
  let host: string | null = null
  if (rest.startsWith("//")) {
    rest = rest.slice(2)
    const cut = rest.search(/[/?#]/)
    const end = cut < 0 ? rest.length : cut
    host = afterLast(rest.slice(0, end), "@")
    host = beforeFirst(host, ":")
    rest = rest.slice(end)
  }
  const rawPath = beforeFirst(beforeFirst(rest, "#"), "?")
  const path = percentDecode(rawPath)
  if (path === null) return null
  return [host, path]
}

function afterLast(value: string, delimiter: string): string {
  const at = value.lastIndexOf(delimiter)
  return at < 0 ? value : value.slice(at + delimiter.length)
}

function beforeFirst(value: string, delimiter: string): string {
  const at = value.indexOf(delimiter)
  return at < 0 ? value : value.slice(0, at)
}

/** Percent escapes decode as UTF-8; a malformed escape yields null. */
function percentDecode(value: string): string | null {
  if (!value.includes("%")) return value
  try {
    return decodeURIComponent(value)
  } catch {
    return null
  }
}

function toLine(digits: string | undefined): number | undefined {
  if (!digits) return undefined
  const value = Number(digits)
  return Number.isSafeInteger(value) ? value : undefined
}

function positiveLine(value: string | null): number | undefined {
  if (!value || !/^\d+$/.test(value)) return undefined
  const line = Number(value)
  return line > 0 ? line : undefined
}
