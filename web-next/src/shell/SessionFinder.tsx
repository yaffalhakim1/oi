// Find session: a filtered list over the sessions the sidebar already holds.

import { useEffect, useMemo, useRef, useState } from "react"
import { Search } from "lucide-react"
import { openRoute, routeSession, useOi } from "../oi/store"
import { relativeTime } from "../oi/time"
import { hideModal, showModal } from "./modal"
import "./dialogs.css"

export function SessionFinder({ open, onOpenChange }: { open: boolean; onOpenChange: (open: boolean) => void }) {
  const ref = useRef<HTMLDialogElement>(null)
  const inputRef = useRef<HTMLInputElement>(null)
  const sessions = useOi((s) => s.sessions)
  const pathname = useOi((s) => s.pathname)
  const currentId = routeSession(pathname)
  const [query, setQuery] = useState("")
  const [active, setActive] = useState(0)

  const list = useMemo(() => {
    const q = query.trim().toLowerCase()
    return sessions
      .filter((s) => {
        if (!q) return true
        const title = (s.title || "Untitled").toLowerCase()
        return title.includes(q) || s.cwd.toLowerCase().includes(q)
      })
      .slice()
      .sort((a, b) => b.created_ns - a.created_ns)
  }, [sessions, query])

  useEffect(() => {
    const dialog = ref.current
    if (!dialog) return
    if (open) {
      setQuery("")
      setActive(0)
      showModal(dialog)
      requestAnimationFrame(() => inputRef.current?.focus())
    } else {
      hideModal(dialog)
    }
  }, [open])

  useEffect(() => {
    if (active >= list.length) setActive(Math.max(0, list.length - 1))
  }, [active, list.length])

  const choose = (id: string) => {
    onOpenChange(false)
    openRoute(`/s/${encodeURIComponent(id)}`)
  }

  const onKeyDown = (e: React.KeyboardEvent<HTMLInputElement>) => {
    if (e.key === "ArrowDown") {
      e.preventDefault()
      if (list.length) setActive((i) => (i + 1) % list.length)
    } else if (e.key === "ArrowUp") {
      e.preventDefault()
      if (list.length) setActive((i) => (i - 1 + list.length) % list.length)
    } else if (e.key === "Enter") {
      e.preventDefault()
      const hit = list[active]
      if (hit) choose(hit.id)
    }
  }

  return (
    <dialog
      ref={ref}
      className="oi-finder"
      aria-labelledby="oi-finder-title"
      onCancel={(e) => {
        e.preventDefault()
        onOpenChange(false)
      }}
      onClick={(e) => {
        if (e.target === ref.current) onOpenChange(false)
      }}
    >
      <div className="oi-finder__panel">
        <h2 id="oi-finder-title" className="oi-finder__hidden">
          Find session
        </h2>
        <div className="oi-finder__search">
          <Search className="oi-finder__icon" size={15} aria-hidden="true" />
          <input
            ref={inputRef}
            className="oi-finder__input"
            value={query}
            onChange={(e) => {
              setQuery(e.target.value)
              setActive(0)
            }}
            onKeyDown={onKeyDown}
            placeholder="Search by title or directory"
            aria-label="Search sessions"
            role="combobox"
            aria-expanded="true"
            aria-controls="oi-finder-list"
            aria-activedescendant={list[active] ? `oi-finder-row-${list[active].id}` : undefined}
            spellCheck={false}
            autoComplete="off"
          />
        </div>
        {list.length === 0 ? (
          <p className="oi-finder__empty">No sessions match that title or directory.</p>
        ) : (
          <ul className="oi-finder__list" id="oi-finder-list" role="listbox" aria-label="Sessions">
            {list.map((s, i) => {
              const title = s.title || "Untitled"
              const current = s.id === currentId
              return (
                <li key={s.id} role="presentation">
                  <button
                    id={`oi-finder-row-${s.id}`}
                    type="button"
                    role="option"
                    aria-selected={i === active}
                    aria-current={current ? "true" : undefined}
                    className={`oi-finder__row${i === active ? " oi-finder__row--active" : ""}`}
                    onMouseEnter={() => setActive(i)}
                    onClick={() => choose(s.id)}
                  >
                    <span className="oi-finder__text">
                      <span className="oi-finder__title">{title}</span>
                      <span className="oi-finder__meta">
                        <span className="oi-finder__cwd" title={s.cwd}>
                          {s.cwd}
                        </span>
                        <span className="oi-finder__age">{relativeTime(s.created_ns)}</span>
                      </span>
                    </span>
                    {current && <span className="oi-finder__current">Current</span>}
                  </button>
                </li>
              )
            })}
          </ul>
        )}
        <div className="oi-finder__foot">
          <span>
            <kbd>Up</kbd> <kbd>Down</kbd> move
          </span>
          <span>
            <kbd>Enter</kbd> open
          </span>
          <span>
            <kbd>Esc</kbd> close
          </span>
        </div>
      </div>
    </dialog>
  )
}
