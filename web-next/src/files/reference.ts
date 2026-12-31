// File reference types and the name, MIME and kind rules shared with the
// Android client. A reference keeps the path as written so the viewer can show
// it, while a target splits it into the route's cwd and path values.

export type FileKind = "text" | "image" | "video" | "audio" | "pdf" | "document"

export interface FileReference {
  path: string
  line?: number
  name: string
  kind: FileKind
  mime: string
}

export interface FileTarget {
  cwd: string
  path: string
  name: string
}

const TEXT_EXTENSIONS = new Set([
  "astro", "bash", "c", "cc", "cfg", "cjs", "clj", "conf", "cpp", "cs", "css", "csv", "cts", "dart", "diff",
  "dockerfile", "env", "erl", "ex", "exs", "fish", "go", "gql", "gradle", "graphql", "h", "hpp", "hs", "htm",
  "html", "ini", "java", "jl", "js", "json", "jsonc", "jsonl", "jsx", "kt", "kts", "less", "lock", "log", "lua",
  "m", "markdown", "md", "mdx", "mjs", "ml", "mm", "mts", "nix", "patch", "php", "pl", "plist", "properties",
  "proto", "ps1", "py", "r", "rb", "rs", "sass", "scala", "scss", "sh", "sql", "svelte", "swift", "tf", "toml",
  "ts", "tsv", "tsx", "txt", "vue", "xml", "yaml", "yml", "zig", "zsh",
])

const VIDEO_EXTENSIONS = new Set(["avi", "m4v", "mkv", "mov", "mp4", "ogv", "webm", "3gp", "mpeg", "mpg", "wmv"])
const AUDIO_EXTENSIONS = new Set(["aac", "aif", "aiff", "caf", "flac", "m4a", "mp3", "oga", "ogg", "opus", "wav", "weba", "wma"])
const IMAGE_EXTENSIONS = new Set(["bmp", "gif", "heic", "heif", "ico", "jpeg", "jpg", "png", "svg", "tif", "tiff", "webp", "avif"])
const DOCUMENT_EXTENSIONS = new Set([
  "doc", "docx", "epub", "key", "numbers", "odp", "ods", "odt", "pages", "pdf", "ppt", "pptx", "rtf", "xls", "xlsx",
  "zip", "gz", "tar", "7z", "rar", "xz", "dmg", "apk", "sqlite", "db", "wasm", "parquet",
])

export const KNOWN_FILE_NAMES = new Set([
  "brewfile", "changelog", "codeowners", "containerfile", "dockerfile", "gemfile", "justfile", "license",
  "makefile", "podfile", "procfile", "readme", "vagrantfile", ".gitignore", ".editorconfig", ".env",
])

const VIEWABLE_EXTENSIONS = new Set([
  ...TEXT_EXTENSIONS, ...VIDEO_EXTENSIONS, ...AUDIO_EXTENSIONS, ...IMAGE_EXTENSIONS, ...DOCUMENT_EXTENSIONS,
])

const MIME_TYPES: Record<string, string> = {
  pdf: "application/pdf", png: "image/png", jpg: "image/jpeg", jpeg: "image/jpeg",
  gif: "image/gif", webp: "image/webp", heic: "image/heic", heif: "image/heif",
  bmp: "image/bmp", ico: "image/vnd.microsoft.icon", svg: "image/svg+xml", tif: "image/tiff",
  tiff: "image/tiff", avif: "image/avif",
  mp4: "video/mp4", m4v: "video/x-m4v", mov: "video/quicktime", avi: "video/x-msvideo",
  mkv: "video/x-matroska", webm: "video/webm", ogv: "video/ogg", "3gp": "video/3gpp",
  mpg: "video/mpeg", mpeg: "video/mpeg", wmv: "video/x-ms-wmv",
  mp3: "audio/mpeg", m4a: "audio/mp4", aac: "audio/aac", wav: "audio/wav", flac: "audio/flac",
  aif: "audio/aiff", aiff: "audio/aiff", caf: "audio/x-caf", ogg: "audio/ogg", oga: "audio/ogg",
  opus: "audio/opus", weba: "audio/webm", wma: "audio/x-ms-wma",
  txt: "text/plain", md: "text/markdown", markdown: "text/markdown", mdx: "text/markdown",
  html: "text/html", htm: "text/html", css: "text/css", csv: "text/csv",
  tsv: "text/tab-separated-values", js: "text/javascript", mjs: "text/javascript", cjs: "text/javascript",
  json: "application/json", xml: "application/xml", yaml: "application/x-yaml",
  yml: "application/x-yaml", toml: "application/toml", zig: "text/plain", kt: "text/plain",
  kts: "text/plain", py: "text/plain", go: "text/plain", rs: "text/plain",
  java: "text/plain", c: "text/plain", h: "text/plain", cpp: "text/plain", hpp: "text/plain",
  cs: "text/plain", rb: "text/plain", php: "text/plain", swift: "text/plain",
  sh: "text/plain", bash: "text/plain", zsh: "text/plain", sql: "text/plain",
  log: "text/plain", lock: "text/plain", env: "text/plain", diff: "text/plain",
  patch: "text/plain", ts: "text/plain", tsx: "text/plain", jsx: "text/plain",
  zip: "application/zip", gz: "application/gzip", tgz: "application/gzip",
  tar: "application/x-tar", "7z": "application/x-7z-compressed", rar: "application/vnd.rar",
  xz: "application/x-xz",
  doc: "application/msword",
  docx: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  xls: "application/vnd.ms-excel",
  xlsx: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  ppt: "application/vnd.ms-powerpoint",
  pptx: "application/vnd.openxmlformats-officedocument.presentationml.presentation",
  odt: "application/vnd.oasis.opendocument.text",
  ods: "application/vnd.oasis.opendocument.spreadsheet",
  odp: "application/vnd.oasis.opendocument.presentation",
  epub: "application/epub+zip", rtf: "application/rtf",
  sqlite: "application/vnd.sqlite3", db: "application/vnd.sqlite3",
  wasm: "application/wasm", apk: "application/vnd.android.package-archive",
}

export function baseName(name: string): string {
  const parts = name.split(/[\\/]/)
  return (parts[parts.length - 1] || name).toLowerCase()
}

export function extensionOf(name: string): string {
  const base = baseName(name)
  const dot = base.lastIndexOf(".")
  if (dot <= 0 || dot === base.length - 1) return ""
  return base.slice(dot + 1)
}

export function fileName(path: string): string {
  const slashed = path.replace(/\\/g, "/").replace(/\/+$/, "")
  const slash = slashed.lastIndexOf("/")
  const leaf = slash >= 0 ? slashed.slice(slash + 1) : slashed
  return leaf || path
}

export function mimeOf(name: string): string {
  return MIME_TYPES[extensionOf(name)] ?? "application/octet-stream"
}

export function isViewableName(name: string): boolean {
  const base = baseName(name)
  if (KNOWN_FILE_NAMES.has(base)) return true
  return VIEWABLE_EXTENSIONS.has(extensionOf(name))
}

export function isMarkdown(name: string, mime?: string): boolean {
  const ext = extensionOf(name)
  if (ext === "md" || ext === "markdown" || ext === "mdx") return true
  return declaredMime(mime) === "text/markdown"
}

export function kindOfMime(mime?: string): FileKind | null {
  const value = declaredMime(mime)
  if (!value) return null
  if (value === "application/pdf") return "pdf"
  if (value.startsWith("image/")) return "image"
  if (value.startsWith("video/")) return "video"
  if (value.startsWith("audio/")) return "audio"
  if (
    value.startsWith("text/") ||
    value.includes("json") ||
    value.includes("xml") ||
    value.includes("yaml") ||
    value.includes("toml") ||
    value.includes("javascript")
  ) return "text"
  return "document"
}

function declaredMime(mime?: string): string {
  const value = mime?.split(";")[0]?.trim().toLowerCase() ?? ""
  if (!value || value === "application/octet-stream") return ""
  return value
}

export function kindOf(name: string, mime?: string): FileKind {
  const ext = extensionOf(name)
  const base = baseName(name)
  const declared = declaredMime(mime)
  if (TEXT_EXTENSIONS.has(ext) || KNOWN_FILE_NAMES.has(base) || declared.startsWith("text/")) return "text"
  if (ext === "pdf" || declared === "application/pdf") return "pdf"
  if (IMAGE_EXTENSIONS.has(ext) || declared.startsWith("image/")) return "image"
  if (VIDEO_EXTENSIONS.has(ext) || declared.startsWith("video/")) return "video"
  if (AUDIO_EXTENSIONS.has(ext) || declared.startsWith("audio/")) return "audio"
  return "document"
}

export function typeLabel(name: string, kind: FileKind, mime?: string): string {
  const ext = extensionOf(name).toUpperCase()
  switch (kind) {
    case "text":
      if (isMarkdown(name, mime)) return "Markdown"
      return ext ? `${ext} file` : "Text"
    case "image":
      return ext ? `${ext} image` : "Image"
    case "video":
      return ext ? `Video · ${ext}` : "Video"
    case "audio":
      return ext ? `Audio · ${ext}` : "Audio"
    case "pdf":
      return "PDF"
    case "document":
      return ext ? `${ext} file` : "File"
  }
}

export function referenceKey(ref: FileReference): string {
  return `${ref.path}:${ref.line ?? 0}`
}

export function makeReference(path: string, line?: number): FileReference {
  const name = fileName(path)
  const mime = mimeOf(name)
  return { path, line, name, kind: kindOf(name, mime), mime }
}

export function fromServerPath(path: string, name?: string, mime?: string): FileReference | null {
  const clean = path.trim()
  if (!clean) return null
  const display = name?.trim() ? name.trim() : fileName(clean)
  const resolvedMime = declaredMime(mime) ? mime!.split(";")[0].trim() : mimeOf(display)
  return {
    path: clean,
    name: display,
    kind: kindOf(display, resolvedMime),
    mime: resolvedMime,
  }
}

export function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes < 0) return ""
  if (bytes < 1024) return `${bytes} B`
  const units = ["KB", "MB", "GB", "TB"]
  let value = bytes / 1024
  let i = 0
  while (value >= 1024 && i < units.length - 1) {
    value /= 1024
    i++
  }
  return `${value.toFixed(value >= 10 ? 0 : 1)} ${units[i]}`
}
