// A folder picker for adding a project: browses directories on the machine
// oi serve runs on, so the user can click a folder instead of typing a path.

import { useEffect, useMemo, useRef, useState } from "react"
import { ArrowUp, Folder } from "lucide-react"
import { api, type DirListing } from "../oi/api"
import { useOi } from "../oi/store"
import { hideModal, showModal } from "../shell/modal"
import { splitQuery } from "./mention"
import "./folder-picker.css"

type View =
  | { status: "loading" }
  | { status: "ready"; listing: DirListing }
  | { status: "error"; error: string }

interface Entry {
  name: string
  up: boolean
}

const MAX_ROWS = 500
const NO_DIR = "Type an absolute path, or start with ~/"

/** A directory path with a trailing separator, so the picker lists it. */
function asDir(path: string): string {
  return path.endsWith("/") || path.endsWith("\\") ? path : path + "/"
}

/** ~ for the home directory, so paths stay short in the field. */
function tilde(path: string, home: string): string {
  if (!home) return path
  const base = home.replace(/[\\/]+$/, "")
  if (path === base) return "~"
  if (path.startsWith(base + "/") || path.startsWith(base + "\\")) return "~" + path.slice(base.length)
  return path
}

function childDir(dir: string, name: string): string {
  return asDir(dir) + name + "/"
}

/**
 * The field is the path: text after the last separator filters the current
 * folder, a click opens a folder, and Enter opens the highlighted folder or
 * adds the typed path. Add stays available for the current path.
 */
export function FolderPicker({
  open,
  onOpenChange,
  onPick,
}: {
  open: boolean
  onOpenChange: (open: boolean) => void
  onPick: (path: string) => Promise<string | null>
}) {
  const ref = useRef<HTMLDialogElement>(null)
  const inputRef = useRef<HTMLInputElement>(null)
  const seqRef = useRef(0)
  const home = useOi((s) => s.home)
  const [query, setQuery] = useState("~/")
  const [view, setView] = useState<View>({ status: "loading" })
  const [active, setActive] = useState(-1)
  const [busy, setBusy] = useState(false)
  const [pickError, setPickError] = useState("")

  const parts = useMemo(() => splitQuery(query), [query])
  const dir = parts.dir
  const partial = parts.name.toLowerCase()
  const showHidden = partial.startsWith(".")

  useEffect(() => {
    const dialog = ref.current
    if (!dialog) return
    if (open) {
      setQuery("~/")
      setView({ status: "loading" })
      setActive(-1)
      setBusy(false)
      setPickError("")
      showModal(dialog)
      requestAnimationFrame(() => inputRef.current?.focus())
    } else {
      hideModal(dialog)
    }
  }, [open])

  useEffect(() => {
    if (!open) return
    if (!dir) {
      setView({ status: "error", error: NO_DIR })
      return
    }
    const mine = ++seqRef.current
    setView({ status: "loading" })
    api.listDir(dir, false).then(
      (listing) => {
        if (mine === seqRef.current) setView({ status: "ready", listing })
      },
      (e) => {
        if (mine === seqRef.current) setView({ status: "error", error: e instanceof Error ? e.message : String(e) })
      },
    )
    return () => {
      if (seqRef.current === mine) seqRef.current++
    }
  }, [open, dir])

  useEffect(() => setActive(-1), [query])

  const listing = view.status === "ready" ? view.listing : null
  const entries = useMemo<Entry[]>(() => {
    if (!listing) return []
    const keep = (n: string) => (showHidden || !n.startsWith(".")) && n.toLowerCase().startsWith(partial)
    const rows: Entry[] = []
    if (!parts.name && listing.parent) rows.push({ name: "..", up: true })
    for (const name of listing.dirs) if (keep(name)) rows.push({ name, up: false })
    return rows.slice(0, MAX_ROWS)
  }, [listing, partial, parts.name, showHidden])
  const activeEntry = entries[active]

  const enter = (entry: Entry) => {
    if (!listing) return
    if (entry.up) setQuery(asDir(tilde(listing.parent, listing.home || home)))
    else setQuery(childDir(parts.dir, entry.name))
    // Keep typing available after a click moves focus to the folder row.
    requestAnimationFrame(() => inputRef.current?.focus())
  }

  const take = async (path: string) => {
    const next = path.trim()
    if (!next || busy) return
    setBusy(true)
    setPickError("")
    const error = await onPick(next)
    setBusy(false)
    if (error) setPickError(error)
    else onOpenChange(false)
  }

  const fallbackHome = listing?.home || home
  const onKeyDown = (e: React.KeyboardEvent<HTMLInputElement>) => {
    if (e.key === "ArrowDown") {
      e.preventDefault()
      if (entries.length > 0) setActive((i) => (i < 0 ? 0 : (i + 1) % entries.length))
    } else if (e.key === "ArrowUp") {
      e.preventDefault()
      if (entries.length > 0) setActive((i) => (i <= 0 ? entries.length - 1 : i - 1))
    } else if (e.key === "Enter") {
      if (e.nativeEvent.isComposing) return
      e.preventDefault()
      if (activeEntry) enter(activeEntry)
      else void take(query)
    }
  }

  const status = pickError || (view.status === "error" ? view.error : "")
  const hint = view.status === "loading" ? "Loading…" : entries.length === 0 && listing ? "No folders match." : ""

  return (
    <dialog
      ref={ref}
      className="oi-folder-picker"
      aria-labelledby="oi-folder-picker-title"
      onCancel={(e) => {
        e.preventDefault()
        onOpenChange(false)
      }}
      onClick={(e) => {
        if (e.target === ref.current) onOpenChange(false)
      }}
    >
      <div className="oi-folder-picker__panel">
        <h2 id="oi-folder-picker-title" className="oi-folder-picker__title">
          Add a project
        </h2>
        <div className="oi-folder-picker__path">
          <Folder className="oi-folder-picker__path-icon" size={15} aria-hidden="true" />
          <input
            ref={inputRef}
            className="oi-folder-picker__input"
            value={query}
            onChange={(e) => {
              setQuery(e.target.value)
              setPickError("")
            }}
            onKeyDown={onKeyDown}
            placeholder="Enter a path, or browse the folders below"
            aria-label="Folder path"
            role="combobox"
            aria-expanded="true"
            aria-controls="oi-folder-picker-list"
            aria-activedescendant={activeEntry ? `oi-folder-picker-row-${active}` : undefined}
            spellCheck={false}
            autoComplete="off"
            title={listing?.path || (fallbackHome ? tilde(query, fallbackHome) : query)}
          />
        </div>
        <ul id="oi-folder-picker-list" className="oi-folder-picker__list" role="listbox" aria-label="Folders">
          {entries.map((entry, i) => (
            <li key={entry.up ? "up" : entry.name} role="presentation">
              <button
                id={`oi-folder-picker-row-${i}`}
                type="button"
                role="option"
                aria-selected={i === active}
                className={`oi-folder-picker__row${i === active ? " oi-folder-picker__row--active" : ""}`}
                onMouseEnter={() => setActive(i)}
                onClick={() => enter(entry)}
              >
                {entry.up ? (
                  <ArrowUp className="oi-folder-picker__icon" size={15} aria-hidden="true" />
                ) : (
                  <Folder className="oi-folder-picker__icon" size={15} aria-hidden="true" />
                )}
                <span className="oi-folder-picker__name">{entry.up ? ".." : `${entry.name}/`}</span>
              </button>
            </li>
          ))}
        </ul>
        <p className={`oi-folder-picker__status${status ? " oi-folder-picker__status--error" : ""}`} role={status ? "alert" : undefined}>
          {status || hint}
        </p>
        <div className="oi-folder-picker__foot">
          <span className="oi-folder-picker__keys">
            <span>
              <kbd>Up</kbd>
              <kbd>Down</kbd> move
            </span>
            <span>
              <kbd>Enter</kbd> open or add
            </span>
            <span>
              <kbd>Esc</kbd> close
            </span>
          </span>
          <span className="oi-folder-picker__actions">
            <button type="button" className="oi-btn" onClick={() => onOpenChange(false)}>
              Cancel
            </button>
            <button
              type="button"
              className="oi-btn oi-btn--primary"
              disabled={!query.trim() || busy || view.status === "error"}
              onClick={() => void take(query)}
            >
              {busy ? "Adding…" : "Add"}
            </button>
          </span>
        </div>
      </div>
    </dialog>
  )
}
