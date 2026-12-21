import { useMemo, useState } from "react"
import {
  AgentInterface,
  IconButton,
  Input,
  SidebarItem,
} from "@openuidev/react-ui"
import { ChevronRight, Search, Settings, SquarePen } from "lucide-react"
import type { SessionInfo } from "../oi/api"
import { routeSession, useOi } from "../oi/store"
import { sessionGroups, type GroupMode, type SessionGroup } from "../oi/sidebar-groups"
import logoUrl from "../assets/oi-logo.svg"
import { SessionFinder } from "./SessionFinder"
import { SettingsDialog } from "./SettingsDialog"
import "./sidebar.css"

/** Sessions shown per project before the "Show more" row. */
const PREVIEW = 6
/** The two sidebar grouping modes, in toggle order. */
const GROUP_MODES: { value: GroupMode; label: string }[] = [
  { value: "project", label: "Project" },
  { value: "updated", label: "Updated" },
]
/** Collapsed projects, kept in this browser like the old client. */
const COLLAPSED_KEY = "oi.collapsed"
/** Sidebar grouping mode, project or activity time. */
const GROUP_MODE_KEY = "oi.sidebar-group"

function readGroupMode(): GroupMode {
  try {
    return localStorage.getItem(GROUP_MODE_KEY) === "updated" ? "updated" : "project"
  } catch {
    return "project"
  }
}

function saveGroupMode(mode: GroupMode) {
  try {
    localStorage.setItem(GROUP_MODE_KEY, mode)
  } catch {
    // A private window can refuse storage: the mode still holds for this visit.
  }
}

function readCollapsed(): Record<string, boolean> {
  try {
    const raw = JSON.parse(localStorage.getItem(COLLAPSED_KEY) ?? "{}")
    return raw && typeof raw === "object" ? (raw as Record<string, boolean>) : {}
  } catch {
    return {}
  }
}

function saveCollapsed(path: string, open: boolean) {
  const map = readCollapsed()
  if (open) delete map[path]
  else map[path] = true
  try {
    localStorage.setItem(COLLAPSED_KEY, JSON.stringify(map))
  } catch {
    // A private window can refuse storage: the fold still holds for this visit.
  }
}

export function OiSidebar() {
  const sessions = useOi((s) => s.sessions)
  const projects = useOi((s) => s.projects)
  const running = useOi((s) => s.running)
  const permissions = useOi((s) => s.permissions)
  const pathname = useOi((s) => s.pathname)
  const [filter, setFilter] = useState("")
  const [groupMode, setGroupMode] = useState<GroupMode>(readGroupMode)
  const [findOpen, setFindOpen] = useState(false)
  const [settingsOpen, setSettingsOpen] = useState(false)

  const currentId = routeSession(pathname)
  const approvals = useMemo(() => new Set(permissions.map((p) => p.rootId)), [permissions])
  const needle = filter.trim().toLowerCase()

  const chooseGroupMode = (mode: GroupMode) => {
    setGroupMode(mode)
    saveGroupMode(mode)
  }

  const groups = useMemo(() => sessionGroups(sessions, projects, groupMode), [sessions, projects, groupMode])
  const shown = useMemo(() => {
    if (!needle) return groups
    const out: SessionGroup[] = []
    for (const g of groups) {
      // A path hit keeps the whole project, like a folder match in a file tree.
      const hit =
        g.kind === "project" &&
        (g.name.toLowerCase().includes(needle) || g.path.toLowerCase().includes(needle))
      const list = hit ? g.sessions : g.sessions.filter((s) => (s.title || "Untitled").toLowerCase().includes(needle))
      if (list.length) out.push({ ...g, sessions: list })
    }
    return out
  }, [groups, needle])

  const empty = shown.length === 0 && needle === ""
  const noMatch = shown.length === 0 && needle !== ""

  return (
    <div className="oi-sidebar">
      <div className="openui-agent-sidebar-actions">
        <AgentInterface.SidebarHeader
          logo={<img src={logoUrl} alt="" className="openui-agent-sidebar-header__logo oi-brand__logo" />}
          agentName={<SidebarBrand />}
        />
        <div className="oi-sidebar-actions">
          <SidebarItem
            className="oi-new-chat oi-sidebar-action"
            path="/"
            selected={false}
            icon={<SquarePen size="1em" aria-hidden="true" />}
          >
            <span className="oi-new-chat__label">New Chat</span>
          </SidebarItem>
          <SidebarItem
            className="oi-find oi-sidebar-action"
            onClick={() => setFindOpen(true)}
            icon={<Search size="1em" aria-hidden="true" />}
          >
            <span className="oi-find__label">Find session</span>
          </SidebarItem>
        </div>
      </div>
      <AgentInterface.SidebarContent className="oi-sidebar-body">
        <div className="oi-sidebar-filter">
          <Search className="oi-sidebar-filter__icon" size="1em" aria-hidden="true" />
          <Input
            size="small"
            value={filter}
            onChange={(e) => setFilter(e.currentTarget.value)}
            placeholder="Filter sessions"
            aria-label="Filter sessions"
            spellCheck={false}
            autoComplete="off"
          />
        </div>
        <div className="oi-sidebar-groupby" role="group" aria-label="Group sessions by">
          {GROUP_MODES.map((choice) => (
            <button
              key={choice.value}
              type="button"
              className="oi-groupby__btn"
              aria-pressed={groupMode === choice.value}
              onClick={() => chooseGroupMode(choice.value)}
            >
              {choice.label}
            </button>
          ))}
        </div>
        <nav className="oi-sidebar-list" aria-label="Sessions">
          {empty && <p className="oi-sidebar-empty">No sessions yet. Send a message to start one.</p>}
          {noMatch && <p className="oi-sidebar-empty">No sessions match.</p>}
          {shown.map((g) => (
            <ProjectGroup
              key={g.path}
              group={g}
              currentId={currentId}
              running={running}
              approvals={approvals}
              filtering={needle !== ""}
            />
          ))}
        </nav>
      </AgentInterface.SidebarContent>
      <AgentInterface.SidebarFooter className="oi-sidebar-foot">
        <div className="oi-sidebar-foot__row">
          <IconButton
            variant="tertiary"
            size="small"
            shape="circle"
            icon={<Settings size="1em" aria-hidden="true" />}
            onClick={() => setSettingsOpen(true)}
            aria-label="Settings"
            title="Settings"
          />
          <SidebarStatus />
        </div>
      </AgentInterface.SidebarFooter>
      <SessionFinder open={findOpen} onOpenChange={setFindOpen} />
      <SettingsDialog open={settingsOpen} onOpenChange={setSettingsOpen} />
    </div>
  )
}

function SidebarBrand() {
  const live = useOi((s) => s.live)
  const label = live ? "Live" : "Reconnecting"
  // The OpenUI agent-name class carries the flex growth and the hide-when-collapsed rule.
  return (
    <div className="oi-brand openui-agent-sidebar-header__agent-name">
      <img src={logoUrl} alt="" className="oi-brand__logo" />
      <span
        className={`oi-dot ${live ? "oi-dot--ok" : "oi-dot--off"}`}
        role="img"
        aria-label={label}
        title={label}
      />
    </div>
  )
}

function SidebarStatus() {
  const live = useOi((s) => s.live)
  const version = useOi((s) => s.version)
  return (
    <span
      className={`oi-sidebar-foot__status${live ? "" : " oi-sidebar-foot__status--off"}`}
      title={live ? "Live" : "Reconnecting"}
    >
      {version ? `v${version}` : live ? "Live" : "Reconnecting"}
    </span>
  )
}


function ProjectGroup(props: {
  group: SessionGroup
  currentId: string | null
  running: Record<string, boolean>
  approvals: Set<string>
  filtering: boolean
}) {
  const { group, currentId, running, approvals, filtering } = props
  const [open, setOpen] = useState(() => readCollapsed()[group.path] !== true)
  const [showAll, setShowAll] = useState(false)
  const expanded = filtering || open

  const toggle = () => {
    const next = !open
    setOpen(next)
    saveCollapsed(group.path, next)
  }

  // The open session stays in sight past the preview cap.
  const head = filtering || showAll ? group.sessions : group.sessions.slice(0, PREVIEW)
  const pinned =
    filtering || showAll || !currentId || head.some((s) => s.id === currentId)
      ? []
      : group.sessions.filter((s) => s.id === currentId)
  const visible = pinned.length ? [...head, ...pinned] : head
  const hidden = group.sessions.length - visible.length

  return (
    <div className="oi-group">
      <button
        type="button"
        className="oi-group__head"
        onClick={toggle}
        aria-expanded={expanded}
        title={group.kind === "project" ? group.path : group.name}
      >
        <ChevronRight
          className={`oi-chev${expanded ? " oi-chev--open" : ""}`}
          size="1em"
          aria-hidden="true"
        />
        <span className="oi-group__name">{group.name}</span>
        {group.sessions.length > 0 && <span className="oi-group__count">{group.sessions.length}</span>}
      </button>
      {expanded && (
        <div className="oi-group__rows">
          {visible.length === 0 && <p className="oi-sidebar-empty">No sessions</p>}
          {visible.map((s) => (
            <SessionRow
              key={s.id}
              session={s}
              current={s.id === currentId}
              running={!!running[s.id] || s.running}
              approval={approvals.has(s.id)}
            />
          ))}
          {!filtering && group.sessions.length > PREVIEW && (showAll || hidden > 0) && (
            <button type="button" className="oi-group__more" onClick={() => setShowAll((v) => !v)}>
              {showAll ? "Show less" : `Show ${hidden} more`}
            </button>
          )}
        </div>
      )}
    </div>
  )
}

function SessionRow(props: { session: SessionInfo; current: boolean; running: boolean; approval: boolean }) {
  const { session, current, running, approval } = props
  const title = session.title || "Untitled"
  const trailing = approval ? (
    <span className="oi-dot oi-dot--wait" title="Waiting for approval" role="img" aria-label="Waiting for approval" />
  ) : running ? (
    <span className="oi-dot oi-dot--busy" title="Running" role="img" aria-label="Running" />
  ) : undefined

  return (
    <SidebarItem
      className="oi-session-row"
      path={`/s/${encodeURIComponent(session.id)}`}
      selected={current}
      aria-current={current ? "page" : undefined}
      title={title}
      trailing={trailing}
    >
      {title}
    </SidebarItem>
  )
}
