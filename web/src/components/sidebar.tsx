import { Collapsible, CollapsiblePanel, CollapsibleTrigger } from "@ui-sdk/solid/collapsible"
import { Menu, MenuContent, MenuItem, MenuTrigger } from "@ui-sdk/solid/menu"
import { createMemo, createSignal, For, onCleanup, Show } from "solid-js"
import type { SessionInfo } from "../api"
import { sessionGroups, type SessionGroup } from "../sidebar-groups"
import { navigate, newSession, pathname, removeProject, routeSession, state } from "../state"
import { relativeTime } from "../time"
import { openFolderPicker } from "./path-picker"
import { ChevronIcon, FolderPlusIcon, Mark, MoreIcon, PenIcon, SearchIcon } from "./icons"
import { SessionFinder } from "./session-finder"

/** How long the reveal waits for a folded group to settle before it stops. */
const REVEAL_MS = 1200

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
 * The session the finder chose, kept past the preview so its row exists even
 * before the route marks it current.
 */
const [focus, setFocus] = createSignal("")

function rowFor(id: string): HTMLElement | null {
  return document.querySelector<HTMLElement>(`.session-link[data-session-id="${CSS.escape(id)}"]`)
}

/**
 * Brings the chosen session's row into view. The group must open and the preview
 * cap must lift first, and a folded panel has no final row box until its height
 * transition ends: poll for that instead of guessing a delay, and give up after
 * a short deadline. The route marks the row current, so the highlight is only a
 * cue that fades.
 */
function revealSession(id: string) {
  const session = state.sessions.find((s) => s.id === id)
  if (!session) return
  setFocus(id)
  setProjectOpen(session.cwd, true)
  const deadline = performance.now() + REVEAL_MS
  let lastHeight = -1
  const settle = (row: HTMLElement) => {
    row.scrollIntoView({ block: "nearest" })
    flash(row)
    setFocus("")
  }
  const retry = () => {
    if (performance.now() < deadline) return requestAnimationFrame(step)
    // the row may exist inside a panel that never settled: show it anyway
    const row = rowFor(id)
    if (row) settle(row)
    else setFocus("")
  }
  const step = () => {
    const row = rowFor(id)
    if (!row) return retry()
    const panel = row.closest<HTMLElement>(".fold-panel")
    if (panel?.matches("[data-starting-style], [data-ending-style]")) return retry()
    // a folded panel reports 0, and a moving one reports a new height each frame
    const height = panel?.clientHeight ?? 0
    if (panel && (height === 0 || height !== lastHeight)) {
      lastHeight = height
      return retry()
    }
    settle(row)
  }
  requestAnimationFrame(step)
}

/** A background that fades once, so the eye lands on the row the finder chose. */
function flash(row: HTMLElement) {
  delete row.dataset.flash
  void row.offsetWidth
  row.dataset.flash = ""
  const clear = () => delete row.dataset.flash
  row.addEventListener("animationend", clear, { once: true })
  // reduced motion skips the animation, so its end never fires
  setTimeout(clear, 1600)
}

export function Sidebar(props: { open: boolean; onClose: () => void }) {
  // A phone keeps the drawer in the DOM while it is off screen; inert removes
  // it from the tab order and the accessibility tree. On a wide screen the
  // sidebar is always visible, so it must stay live.
  const m = window.matchMedia("(max-width: 760px)")
  // the initial read seeds the signal: writing it during render is a Solid error
  const [narrow, setNarrow] = createSignal(m.matches)
  const sync = () => setNarrow(m.matches)
  m.addEventListener("change", sync)
  const onKey = (e: KeyboardEvent) => {
    if (e.key !== "Escape" || !props.open || !m.matches) return
    props.onClose()
    document.querySelector<HTMLElement>(".menu-toggle")?.focus()
  }
  document.addEventListener("keydown", onKey)
  onCleanup(() => {
    m.removeEventListener("change", sync)
    document.removeEventListener("keydown", onKey)
  })
  const [findOpen, setFindOpen] = createSignal(false)
  const groups = createMemo(() => sessionGroups(state.sessions, state.projects))

  return (
    <>
      <Show when={props.open}>
        <div class="backdrop" style={{ "z-index": 19 }} onClick={() => props.onClose()} />
      </Show>
      <nav
        class="sidebar"
        data-open={props.open ? "" : undefined}
        aria-label="Sessions"
        {...(narrow() && !props.open ? { inert: "" } : {})}
      >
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
            keyed={(g) => g.path}
            fallback={
              <p class="note sidebar-empty">
                No projects yet.{" "}
                <button class="link" onClick={openFolderPicker}>
                  Add a project
                </button>
              </p>
            }
          >
            {(g) => <ProjectGroup group={g()} />}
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
      <SessionFinder open={findOpen()} onOpenChange={(open) => setFindOpen(open)} onReveal={revealSession} />
    </>
  )
}

function ProjectGroup(props: { group: SessionGroup }) {
  const current = () => routeSession(pathname())
  const [showAll, setShowAll] = createSignal(false)
  const open = () => !collapsed()[props.group.path]
  const needsApproval = () => state.permissions.some((p) => props.group.sessions.some((s) => s.id === p.rootId))
  // the open session and the finder's choice stay visible past the preview
  const visible = createMemo(() => {
    const sessions = props.group.sessions
    if (showAll() || sessions.length <= PREVIEW) return sessions
    const head = sessions.slice(0, PREVIEW)
    const pinned = sessions.filter((s) => !head.includes(s) && (s.id === current() || s.id === focus()))
    return pinned.length ? [...head, ...pinned] : head
  })
  const hidden = () => props.group.sessions.length - PREVIEW

  return (
    <Collapsible class="project" open={open()} onOpenChange={(o) => setProjectOpen(props.group.path, o)}>
      <div class="project-row">
        <CollapsibleTrigger class="project-trigger" title={props.group.path}>
          <ChevronIcon class="icon chev" />
          <span class="project-name">{props.group.name}</span>
          <Show when={!open() && needsApproval()}>
            <span class="dot dot-warn" title="Waiting for approval" />
          </Show>
          <Show when={!open() && props.group.sessions.length}>
            <span class="project-count">{props.group.sessions.length}</span>
          </Show>
        </CollapsibleTrigger>
        <div class="project-actions">
          <button
            class="btn btn-icon btn-quiet"
            aria-label={`New session in ${props.group.name}`}
            title={`New session in ${props.group.name}`}
            onClick={() => newSession(props.group.path)}
          >
            <PenIcon />
          </button>
          <Menu
            onAction={(value) => {
              if (value === "new") newSession(props.group.path)
              else if (value === "copy") navigator.clipboard?.writeText(props.group.path)
              else if (value === "remove") removeProject(props.group.path)
            }}
          >
            <MenuTrigger class="btn btn-icon btn-quiet" aria-label={`${props.group.name} actions`}>
              <MoreIcon />
            </MenuTrigger>
            <MenuContent class="popup" side="bottom" align="start">
              <MenuItem class="popup-item" value="new">
                New session
              </MenuItem>
              <MenuItem class="popup-item" value="copy">
                Copy path
              </MenuItem>
              <Show when={props.group.registered}>
                <MenuItem class="popup-item popup-danger" value="remove">
                  Remove from list
                </MenuItem>
              </Show>
            </MenuContent>
          </Menu>
        </div>
      </div>
      <CollapsiblePanel class="fold-panel">
        <div class="project-sessions">
          <For each={visible()} fallback={<p class="project-empty">No sessions</p>}>
            {(s) => <SessionLink session={s} active={current() === s.id} />}
          </For>
          <Show when={props.group.sessions.length > PREVIEW}>
            <button
              class="show-more"
              onClick={() => {
                setShowAll((v) => !v)
                setFocus("")
              }}
            >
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
      title={props.session.title || "Untitled"}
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
