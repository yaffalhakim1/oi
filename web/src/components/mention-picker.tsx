// The `@` picker: paths under the session's folder, narrowed as you type.
//
// The listing comes from the same route the paperclip's server picker uses
// (`GET /fs`). Typing a folder and a slash lists inside it, so the picker walks
// the tree without a route of its own.

import { TriggerMenuItem, type TriggerDefinition, type TriggerMenuDataItem } from "@ui-sdk/solid/trigger-menu"
import { For, Show } from "solid-js"
import { api } from "../api"
import { FileIcon, FolderIcon } from "./icons"

/** How many entries one query offers. */
const MAX_ITEMS = 200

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
function split(query: string): { dir: string; name: string } {
  const cut = Math.max(query.lastIndexOf("/"), query.lastIndexOf("\\"))
  return cut < 0 ? { dir: "", name: query } : { dir: query.slice(0, cut + 1), name: query.slice(cut + 1) }
}

/** A typed folder as an absolute path: ~ is the home folder, anything else is a name. */
function absolute(dir: string, cwd: string, home: string): string {
  const tail = dir.replace(/^~[\\/]?/, "")
  if (tail !== dir) return home ? home.replace(/[\\/]+$/, "") + "/" + tail : cwd
  if (/^([a-zA-Z]:[\\/]|[\\/])/.test(dir)) return dir
  return cwd.replace(/[\\/]+$/, "") + "/" + dir
}

interface Entry {
  name: string
  dir: boolean
}

/**
 * The `@` trigger. Choosing an item replaces `@` and the typed query with the
 * mention oi resolves into an attachment: text, an image, or a file reference.
 */
export function mentionTrigger(opts: { cwd: () => string; home: () => string }): TriggerDefinition {
  return {
    char: "@",
    // a path holds slashes, backslashes and a leading ~, where a mention's default is word characters
    pattern: /[\p{L}\p{N}\p{M}_\-.\/~\\]/u,
    maxLength: 160,
    items: async (query, ctx) => {
      const cwd = opts.cwd()
      if (!cwd) return []
      const { dir, name } = split(query)
      const base = dir ? absolute(dir, cwd, opts.home()) : cwd
      let listing
      try {
        listing = await api.listDir(base, true)
      } catch {
        return []
      }
      if (ctx.signal.aborted) return []

      const needle = name.toLowerCase()
      // a leading dot is only listed when the typed name starts with one
      const shown = (n: string) => (needle.startsWith(".") || !n.startsWith(".")) && n.toLowerCase().includes(needle)
      const rank = (n: string) => (n.toLowerCase().startsWith(needle) ? 0 : 1)
      const pick = (names: string[], isDir: boolean): Entry[] =>
        names
          .filter(shown)
          .sort((a, b) => rank(a) - rank(b) || (a < b ? -1 : a > b ? 1 : 0))
          .map((n) => ({ name: n, dir: isDir }))

      return [...pick(listing.dirs, true), ...pick(listing.files ?? [], false)].slice(0, MAX_ITEMS).map((e) => ({
        value: join(base, e.name),
        label: dir + e.name + (e.dir ? "/" : ""),
      }))
    },
    insert: (item) => {
      const mention = mentionFor(item.value, opts.cwd(), opts.home())
      // a folder is mentioned as-is; a file takes a space so typing carries on
      return item.label.endsWith("/") ? mention : mention + " "
    },
  }
}

function join(base: string, name: string): string {
  return base.replace(/[\\/]+$/, "") + "/" + name
}

/** One row per path: a folder icon for a folder, the path as it will be written. */
export function MentionRows(props: { items: TriggerMenuDataItem[] }) {
  return (
    <For each={props.items}>
      {(item) => (
        <TriggerMenuItem class="popup-item mention-item" value={item.value} label={item.label}>
          <Show when={String(item.label).endsWith("/")} fallback={<FileIcon class="icon" />}>
            <FolderIcon class="icon" />
          </Show>
          <span class="mention-path">{String(item.label)}</span>
        </TriggerMenuItem>
      )}
    </For>
  )
}
