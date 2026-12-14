import { Collapsible, CollapsiblePanel, CollapsibleTrigger } from "@ui-sdk/solid/collapsible"
import { Command, CommandEmpty, CommandInput, CommandItem, CommandList } from "@ui-sdk/solid/command"
import { Dialog, DialogBackdrop, DialogContent, DialogDescription, DialogTitle } from "@ui-sdk/solid/dialog"
import { Menu, MenuContent, MenuItem, MenuTrigger } from "@ui-sdk/solid/menu"
import { createMemo, createSignal, For, Show } from "solid-js"
import type { Project, SessionInfo } from "../api"
import { navigate, newSession, pathname, removeProject, routeSession, state } from "../state"
import { openFolderPicker } from "./path-picker"
import { ChevronIcon, FolderPlusIcon, Mark, MoreIcon, PenIcon, SearchIcon } from "./icons"

export function relativeTime(ns: number): string {
  const s = Math.max(0, (Date.now() - ns / 1e6) / 1000)
  if (s < 60) return "now"
  if (s < 3600) return `${Math.floor(s / 60)}m`
  if (s < 86400) return `${Math.floor(s / 3600)}h`
  if (s < 86400 * 30) return `${Math.floor(s / 86400)}d`
  return new Date(ns / 1e6).toLocaleDateString(undefined, { month: "short", day: "numeric" })
}

/** Sessions shown per project before "Show more". */
const PREVIEW = 6

// Collapsed projects, remembered in this browser.
function readCollapsed(): Record<string, boolean> {
  try {
    return JSON.parse(localStorage.getItem("oi.collapsed") ?? "{}")
  } catch {
    return {}
  }
}
const [collapsed, setCollapsed] = createSignal<Record<string, boolean>>(readCollapsed())
function setProjectOpen(path: string, open: boolean) {
  setCollapsed((c) => {
    const next = { ...c }
    if (open) delete next[path]
    else next[path] = true
    try {
      localStorage.setItem("oi.collapsed", JSON.stringify(next))
    } catch {}
    return next
  })
}

/**
 * Opens the group that owns `id` and scrolls its row into view. A folded panel
 * animates its height, so its rows have no final box yet: measure after the
 * fold settles, and only once the route has rendered the row.
 */
function revealSession(id: string) {
  const session = state.sessions.find((s) => s.id === id)
  if (!session) return
  const folded = !!collapsed()[session.cwd]
  setProjectOpen(session.cwd, true)
  setTimeout(
    () => {
      const row = [...document.querySelectorAll<HTMLElement>(".session-link")].find((el) => el.dataset.sessionId === id)
      row?.scrollIntoView({ block: "nearest" })
    },
    folded ? 200 : 0,
  )
}

export function Sidebar(props: { open: boolean; onClose: () => void }) {
  const [findOpen, setFindOpen] = createSignal(false)
  const groups = createMemo(() => {
    const byCwd = new Map<string, SessionInfo[]>()
    for (const s of state.sessions) {
      const list = byCwd.get(s.cwd)
      if (list) list.push(s)
      else byCwd.set(s.cwd, [s])
    }
    return state.projects.map((p) => ({ project: p, sessions: byCwd.get(p.path) ?? [] }))
  })

  return (
    <>
      <Show when={props.open}>
        <div class="backdrop" style={{ "z-index": 19 }} onClick={() => props.onClose()} />
      </Show>
      <nav class="sidebar" data-open={props.open ? "" : undefined} aria-label="Sessions">
        <div class="sidebar-head">
          <a
            href="/"
            class="brand"
            onClick={(e) => {
              e.preventDefault()
              navigate("/")
            }}
          >
            <span class="app-icon">
              <Mark />
            </span>
            oi
          </a>
        </div>
        <div class="sidebar-actions">
          <button class="btn sidebar-new" onClick={() => newSession()}>
            <PenIcon /> New session
          </button>
          <button
            class="btn sidebar-new"
            onClick={() => {
              setFindOpen(true)
              props.onClose()
            }}
          >
            <SearchIcon /> Find session
          </button>
        </div>
        <div class="session-list">
          <div class="section-head">
            <span class="label">Projects</span>
            <button class="btn btn-icon btn-quiet" aria-label="Add project" title="Add project" onClick={openFolderPicker}>
              <FolderPlusIcon />
            </button>
          </div>
          <For
            each={groups()}
            keyed={(g) => g.project.path}
            fallback={
              <p class="note sidebar-empty">
                No projects yet.{" "}
                <button class="link" onClick={openFolderPicker}>
                  Add a project
                </button>
              </p>
            }
          >
            {(g) => <ProjectGroup project={g().project} sessions={g().sessions} />}
          </For>
        </div>
        <div class="sidebar-foot">
          <span class={["dot", state.live ? "dot-ok" : "dot-off"]} />
          <span class="label">{state.live ? "connected" : "reconnecting"}</span>
          <Show when={state.open}>
            <span
              class="label no-token"
              title="oi serve runs without a token: any program or user on this machine can use it to run commands as you. Start it with --token to require one."
            >
              no token
            </span>
          </Show>
          <span class="label" style={{ "margin-left": "auto" }}>
            {state.version}
          </span>
        </div>
      </nav>
      <SessionFinder open={findOpen()} onOpenChange={(open) => setFindOpen(open)} />
    </>
  )
}

/**
 * The recent sessions, newest first, from the list the sidebar already holds.
 * Typing narrows by title or directory; choosing one follows the same route
 * as the sidebar's session links, so the transcript loads the usual way.
 */
function SessionFinder(props: { open: boolean; onOpenChange: (open: boolean) => void }) {
  const [query, setQuery] = createSignal("")
  const current = () => routeSession(pathname())
  const sessions = createMemo(() => {
    const q = query().trim().toLowerCase()
    return state.sessions
      .filter((s) => {
        if (!q) return true
        const title = (s.title || "Untitled").toLowerCase()
        return title.includes(q) || s.cwd.toLowerCase().includes(q)
      })
      .slice()
      .sort((a, b) => b.created_ns - a.created_ns)
  })
  const choose = (id: string) => {
    props.onOpenChange(false)
    revealSession(id)
    navigate(`/s/${encodeURIComponent(id)}`)
  }

  return (
    <Dialog
      open={props.open}
      onOpenChange={(open) => {
        props.onOpenChange(open)
        if (open) setQuery("")
      }}
    >
      <DialogBackdrop class="backdrop" />
      <DialogContent
        class="dialog picker find-session"
        onKeyDown={(e) => {
          // the command list would first clear its search; here Escape always closes
          if (e.key === "Escape") {
            e.preventDefault()
            props.onOpenChange(false)
          }
        }}
      >
        <DialogTitle class="visually-hidden">Find session</DialogTitle>
        <DialogDescription class="visually-hidden">
          Recent sessions, newest first. Type to filter by title or directory. Use the arrow keys to move, Enter to open, and
          Escape to close.
        </DialogDescription>
        <Command
          query={query()}
          onQueryChange={(q) => setQuery(q)}
          filter={false}
          autoHighlight
          onAction={(id) => {
            if (id) choose(id)
          }}
        >
          <div class="picker-input">
            <SearchIcon class="icon" />
            <CommandInput
              aria-label="Search sessions"
              placeholder="Search by title or directory"
              spellcheck={false}
              autocomplete="off"
            />
          </div>
          <CommandEmpty class="picker-status">No sessions match that title or directory.</CommandEmpty>
          <CommandList class="picker-list">
            <For each={sessions()}>
              {(s) => {
                const active = () => current() === s.id
                const title = () => s.title || "Untitled"
                return (
                  <CommandItem
                    class="popup-item find-session-row"
                    value={s.id}
                    aria-current={active() ? "true" : undefined}
                    aria-label={`${title()}, ${s.cwd}, ${relativeTime(s.created_ns)}${active() ? ", current session" : ""}`}
                  >
                    <span class="find-session-text">
                      <span class="find-session-title">{title()}</span>
                      <span class="find-session-meta">
                        <span class="find-session-cwd" title={s.cwd}>
                          {s.cwd}
                        </span>
                        <span class="find-session-age">{relativeTime(s.created_ns)}</span>
                      </span>
                    </span>
                    <Show when={active()}>
                      <span class="find-session-current">Current</span>
                    </Show>
                  </CommandItem>
                )
              }}
            </For>
          </CommandList>
          <div class="picker-foot">
            <span>
              <kbd>Up</kbd>
              <kbd>Down</kbd> move
            </span>
            <span>
              <kbd>Enter</kbd> open
            </span>
            <span>
              <kbd>Esc</kbd> close
            </span>
          </div>
        </Command>
      </DialogContent>
    </Dialog>
  )
}

function ProjectGroup(props: { project: Project; sessions: SessionInfo[] }) {
  const current = () => routeSession(pathname())
  const [showAll, setShowAll] = createSignal(false)
  const open = () => !collapsed()[props.project.path]
  const needsApproval = () => state.permissions.some((p) => props.sessions.some((s) => s.id === p.rootId))
  // the open session stays visible past the preview
  const visible = createMemo(() => {
    if (showAll() || props.sessions.length <= PREVIEW) return props.sessions
    const head = props.sessions.slice(0, PREVIEW)
    const active = props.sessions.find((s) => s.id === current())
    return active && !head.includes(active) ? [...head, active] : head
  })
  const hidden = () => props.sessions.length - PREVIEW

  return (
    <Collapsible class="project" open={open()} onOpenChange={(o) => setProjectOpen(props.project.path, o)}>
      <div class="project-row">
        <CollapsibleTrigger class="project-trigger" title={props.project.path}>
          <ChevronIcon class="icon chev" />
          <span class="project-name">{props.project.name || props.project.path}</span>
          <Show when={!open() && needsApproval()}>
            <span class="dot dot-warn" title="Waiting for approval" />
          </Show>
          <Show when={!open() && props.sessions.length}>
            <span class="project-count">{props.sessions.length}</span>
          </Show>
        </CollapsibleTrigger>
        <div class="project-actions">
          <button
            class="btn btn-icon btn-quiet"
            aria-label={`New session in ${props.project.name}`}
            title={`New session in ${props.project.name}`}
            onClick={() => newSession(props.project.path)}
          >
            <PenIcon />
          </button>
          <Menu
            onAction={(value) => {
              if (value === "new") newSession(props.project.path)
              else if (value === "copy") navigator.clipboard?.writeText(props.project.path)
              else if (value === "remove") removeProject(props.project.path)
            }}
          >
            <MenuTrigger class="btn btn-icon btn-quiet" aria-label={`${props.project.name} actions`}>
              <MoreIcon />
            </MenuTrigger>
            <MenuContent class="popup" side="bottom" align="start">
              <MenuItem class="popup-item" value="new">
                New session
              </MenuItem>
              <MenuItem class="popup-item" value="copy">
                Copy path
              </MenuItem>
              <MenuItem class="popup-item popup-danger" value="remove">
                Remove from list
              </MenuItem>
            </MenuContent>
          </Menu>
        </div>
      </div>
      <CollapsiblePanel class="fold-panel">
        <div class="project-sessions">
          <For each={visible()} fallback={<p class="project-empty">No sessions</p>}>
            {(s) => <SessionLink session={s} active={current() === s.id} />}
          </For>
          <Show when={props.sessions.length > PREVIEW}>
            <button class="show-more" onClick={() => setShowAll((v) => !v)}>
              {showAll() ? "Show less" : `Show ${hidden()} more`}
            </button>
          </Show>
        </div>
      </CollapsiblePanel>
    </Collapsible>
  )
}

function SessionLink(props: { session: SessionInfo; active: boolean }) {
  const needsApproval = () => state.permissions.some((p) => p.rootId === props.session.id)
  const href = () => `/s/${encodeURIComponent(props.session.id)}`
  return (
    <a
      href={href()}
      data-session-id={props.session.id}
      class="session-link"
      aria-current={props.active ? "page" : undefined}
      onClick={(e) => {
        if (e.metaKey || e.ctrlKey || e.shiftKey) return
        e.preventDefault()
        navigate(href())
      }}
    >
      <span class="session-title">{props.session.title || "Untitled"}</span>
      <Show
        when={needsApproval()}
        fallback={
          <Show when={state.running[props.session.id]} fallback={<span class="session-time">{relativeTime(props.session.created_ns)}</span>}>
            <span class="dot dot-busy" title="Running" />
          </Show>
        }
      >
        <span class="dot dot-warn" title="Waiting for approval" />
      </Show>
    </a>
  )
}
