// Pure logic for `@` mentions: how a path is written in a message, and how a
// typed query turns into a directory listing and a list of candidates.

import type { DirListing } from "../oi/api"

/** How many entries one query offers. */
const MAX_ITEMS = 200
const MAX_QUERY = 160

export interface MentionItem {
  /** Absolute path on oi's machine, sent as the mention. */
  value: string
  /** What the row shows: the path relative to the typed folder. */
  label: string
  dir: boolean
}

/** How a path is written in a message: relative inside the project, quoted with spaces. */
export function mentionFor(path: string, cwd: string, home = ""): string {
  const base = cwd.replace(/[\\/]+$/, "")
  let p = path
  if (base && (p === base || p.startsWith(base + "/") || p.startsWith(base + "\\"))) p = p.slice(base.length + 1) || "."
  // oi expands ~/ in mentions
  else if (home && p.startsWith(home + "/")) p = "~" + p.slice(home.length)
  return /\s|"/.test(p) ? `@"${p.replace(/"/g, '\\"')}"` : `@${p}`
}

/** Splits a typed path into the folder to list and the name being typed in it. */
export function splitQuery(query: string): { dir: string; name: string } {
  const cut = Math.max(query.lastIndexOf("/"), query.lastIndexOf("\\"))
  return cut < 0 ? { dir: "", name: query } : { dir: query.slice(0, cut + 1), name: query.slice(cut + 1) }
}

/** A typed folder as an absolute path: ~ is the home folder, a relative name is under cwd. */
export function absolutePath(dir: string, cwd: string, home: string): string {
  const tail = dir.replace(/^~[\\/]?/, "")
  if (tail !== dir) return home ? home.replace(/[\\/]+$/, "") + "/" + tail : cwd
  if (/^([a-zA-Z]:[\\/]|[\\/])/.test(dir)) return dir
  return cwd.replace(/[\\/]+$/, "") + "/" + dir
}

function join(base: string, name: string): string {
  return base.replace(/[\\/]+$/, "") + "/" + name
}

/** Turns a directory listing into ranked mention rows, folders first. */
export function buildMentionItems(
  query: string,
  listing: DirListing,
  base: string,
  limit = MAX_ITEMS,
): MentionItem[] {
  const { dir, name } = splitQuery(query)
  const needle = name.toLowerCase()
  // a leading dot is only listed when the typed name starts with one
  const shown = (n: string) => (needle.startsWith(".") || !n.startsWith(".")) && n.toLowerCase().includes(needle)
  const rank = (n: string) => (n.toLowerCase().startsWith(needle) ? 0 : 1)
  const pick = (names: string[], isDir: boolean): MentionItem[] =>
    names
      .filter(shown)
      .sort((a, b) => rank(a) - rank(b) || (a < b ? -1 : a > b ? 1 : 0))
      .map((n) => ({
        value: join(base, n),
        label: dir + n + (isDir ? "/" : ""),
        dir: isDir,
      }))
  return [...pick(listing.dirs, true), ...pick(listing.files ?? [], false)].slice(0, limit)
}

/**
 * The `@` token that ends at the caret, or null. The `@` must start the text or
 * follow whitespace, and the query may hold only path characters.
 */
export function findMention(text: string, caret: number): { start: number; query: string } | null {
  const end = Math.max(0, Math.min(caret, text.length))
  for (let i = end - 1; i >= 0; i--) {
    const ch = text[i]
    if (ch === "@") {
      if (i > 0 && !/\s/.test(text[i - 1])) return null
      const query = text.slice(i + 1, end)
      if (query.length > MAX_QUERY) return null
      if (!/^[\p{L}\p{N}\p{M}_\-.\/~\\]*$/u.test(query)) return null
      return { start: i, query }
    }
    if (/\s/.test(ch)) return null
  }
  return null
}

/** The mention text to write at the caret for a chosen row. */
export function mentionInsert(item: MentionItem, cwd: string, home: string): string {
  const mention = mentionFor(item.value, cwd, home)
  // a folder is mentioned as-is; a file takes a space so typing carries on
  return item.dir ? mention : mention + " "
}
