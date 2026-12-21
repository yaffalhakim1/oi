// Connection, routing and the live /events stream.

import { api, ApiError, claimPendingToken, subscribe, type Project, type ProjectList, type SessionInfo, type Update } from "./api"
import { useOi, type Current } from "./store"
import { parsePermission, parseQuestion, refreshPermissions, refreshQuestions } from "./requests"
import { applyUpdate, fromHistory, lastModel } from "./timeline"
import { sessionUsage } from "./usage"
import { applySubAgentUpdate, subagentsFromHistory } from "./subagents"
import { showError } from "./errors"
import { handleArtifactEvent, handleArtifactNotice, refreshArtifacts, resetArtifacts } from "../artifacts/useArtifacts"

let unsubscribe: (() => void) | null = null
let opened = false
let listening = false
let hiddenAt = 0
let loadSeq = 0

/** Running flags from a fresh session list (the stream keeps them current). */
function runningFrom(sessions: SessionInfo[]): Record<string, boolean> {
  return Object.fromEntries(sessions.filter((x) => x.running).map((x) => [x.id, true]))
}

/** Exchanges a link token, then loads everything and starts the event stream. */
export async function connect() {
  try {
    await claimPendingToken()
    const [sessions, models] = await Promise.all([api.sessions(), api.models()])
    const projects = await loadProjects(sessions)
    const health = await api.health()
    useOi.setState((s) => {
      s.auth = "ok"
      s.version = health.version
      s.open = health.token === false
      s.sessions = sessions
      s.projects = projects.projects
      s.defaultCwd = projects.default
      s.home = projects.home
      s.running = runningFrom(sessions)
      s.models = models.models
      s.defaultModel = models.current
      if (models.effort) s.defaultEffort = models.effort
      s.defaultFast = !!models.fast
    })
  } catch (e) {
    if (e instanceof ApiError && e.status === 401) {
      useOi.setState({ auth: "needed" })
    } else {
      useOi.setState({
        auth: "ok",
        banner: `Cannot reach oi serve: ${e instanceof Error ? e.message : e}`,
      })
    }
    return
  }
  api.agents().then(
    (agents) => useOi.setState({ agents }),
    () => {},
  )
  api.commands().then(
    (commands) => useOi.setState({ commands }),
    () => {},
  )
  openStream()
  installLifecycle()
}

/** Opens the event stream, replacing one that may have died while the page was away. */
function openStream() {
  unsubscribe?.()
  unsubscribe = subscribe(onUpdate, onStreamOpen, onStreamError)
}

function onStreamOpen() {
  const reconnect = opened
  opened = true
  useOi.setState({ live: true })
  // after subscribing, so none falls between the list and the stream
  void refreshPermissions()
  void refreshQuestions()
  // catch up on what happened while the stream was down
  if (reconnect) {
    void refreshSessions()
    const id = useOi.getState().current?.id
    if (id) {
      void loadSession(id, { quiet: true })
      void refreshInbox(id)
      void refreshJobs(id)
    }
  }
}

function onStreamError() {
  useOi.setState({ live: false })
}

/**
 * A phone freezes the page when the app goes to the background. The event
 * stream can be dead on return while the page still shows the old timeline,
 * so a return after a moment away reopens the stream.
 */
function installLifecycle() {
  if (listening) return
  listening = true
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState !== "visible") {
      hiddenAt = Date.now()
      return
    }
    const away = hiddenAt ? Date.now() - hiddenAt : Number.MAX_SAFE_INTEGER
    hiddenAt = 0
    if (away < 3000) return
    resume()
  })
  window.addEventListener("pageshow", (e) => {
    if (e.persisted) resume()
  })
  window.addEventListener("online", () => resume())
}

/** Reconnects and catches up. Safe to call on every return to the page. */
export function resume() {
  const s = useOi.getState()
  if (document.visibilityState !== "visible" || s.auth !== "ok") return
  void refreshPermissions()
  void refreshQuestions()
  const id = s.current?.id
  if (id) {
    void refreshInbox(id)
    void refreshJobs(id)
    void refreshArtifacts(id)
  }
  openStream()
}

/**
 * The project list. An oi serve from before projects has no /project: then
 * the directories of its sessions are the projects.
 */
async function loadProjects(sessions: SessionInfo[]): Promise<ProjectList> {
  try {
    return await api.projects()
  } catch (e) {
    if (e instanceof ApiError && e.status === 401) throw e
    const byCwd = new Map<string, Project>()
    for (const x of sessions) {
      const p = byCwd.get(x.cwd)
      if (p) {
        p.sessions++
        p.last_ns = Math.max(p.last_ns, x.created_ns)
      } else {
        byCwd.set(x.cwd, {
          path: x.cwd,
          name: x.cwd.split(/[\\/]/).filter(Boolean).pop() ?? x.cwd,
          sessions: 1,
          last_ns: x.created_ns,
        })
      }
    }
    return { default: "", home: "", projects: [...byCwd.values()].sort((a, b) => b.last_ns - a.last_ns) }
  }
}

export async function refreshSessions() {
  try {
    const sessions = await api.sessions()
    const projects = await loadProjects(sessions)
    const st = useOi.getState()
    const known = new Set(sessions.map((x) => x.id))
    useOi.setState((s) => {
      s.projects = projects.projects
      s.sessions = sessions
      const next: Record<string, boolean> = runningFrom(sessions)
      for (const [id, on] of Object.entries(st.running)) {
        if (!known.has(id)) next[id] = on
      }
      s.running = next
    })
  } catch (e) {
    showError(e)
  }
}

export async function loadSession(id: string, opts: { quiet?: boolean } = {}) {
  const seq = ++loadSeq
  const known = useOi.getState().sessions.find((x) => x.id === id)
  if (!opts.quiet || useOi.getState().current?.id !== id) {
    resetArtifacts()
    const next: Current = { id, title: known?.title ?? "", cwd: known?.cwd ?? "", items: [], lastModel: "", contextTokens: 0, costUsd: 0, loading: true, error: "" }
    useOi.setState((s) => {
      s.current = next
      s.jobs = []
    })
  }
  try {
    const d = await api.session(id)
    if (seq !== loadSeq) return
    const items = fromHistory(d.path, d.running)
    const last = lastModel(d.path)
    const usage = sessionUsage(d.path)
    const subs = subagentsFromHistory(d.path)
    void refreshInbox(d.id)
    void refreshJobs(d.id)
    void refreshArtifacts(d.id)
    useOi.setState((s) => {
      s.current = { id: d.id, title: d.title, cwd: d.cwd, items, lastModel: last, contextTokens: usage.contextTokens, costUsd: usage.costUsd, loading: false, error: "" }
      s.subagents = subs
      if (d.running) s.running[d.id] = true
      else delete s.running[d.id]
    })
  } catch (e) {
    if (seq !== loadSeq) return
    if (e instanceof ApiError && e.status === 401) return showError(e)
    useOi.setState((s) => {
      if (s.current) {
        s.current.loading = false
        s.current.error = e instanceof Error ? e.message : String(e)
      }
    })
  }
}

/** Clears the open session (the new-chat / home view). */
export function clearSession() {
  loadSeq++
  resetArtifacts()
  useOi.setState((s) => {
    s.current = null
    s.subagents = []
    s.jobs = []
  })
}

interface DeliveredItem {
  id?: string
  event_id?: string
  text?: string
  images?: number
}

/** A delivered steer becomes a visible user message; other changes resync. */
function onInbox(u: Update) {
  const sid = u.session_id
  if (!sid) return
  let raw: { op?: string; items?: DeliveredItem[] } | null = null
  try {
    raw = u.raw ? JSON.parse(u.raw) : null
  } catch {
    raw = null
  }
  if (raw?.op === "delivered" && Array.isArray(raw.items) && raw.items.length > 0) {
    const ids = new Set(raw.items.map((x) => x.id ?? ""))
    const items = raw.items
    useOi.setState((s) => {
      const list = (s.queued[sid] ?? []).filter((q) => !ids.has(q.id))
      if (list.length) s.queued[sid] = list
      else delete s.queued[sid]
      if (s.current?.id !== sid) return
      for (const it of items) {
        const eid = it.event_id || it.id || ""
        if (!eid) continue
        if (s.current.items.some((x) => x.type === "user" && (x.eventId === eid || x.id === eid))) continue
        s.current.items.push({
          type: "user",
          id: eid,
          eventId: it.event_id,
          text: it.text ?? "",
          images: [],
          steer: true,
        })
      }
    })
    return
  }
  void refreshInbox(sid)
}

function onUpdate(u: Update) {
  const st = useOi.getState()
  const root = u.root_session_id || u.session_id
  const isRoot = !u.parent_session_id
  const cur = st.current

  if (u.kind === "inbox") {
    onInbox(u)
    return
  }

  if (u.kind === "notice") {
    if (u.tool_name === "artifact" && handleArtifactNotice(u)) return
    const p = parsePermission(u)
    if (p) {
      useOi.setState((s) => {
        if (!s.permissions.some((x) => x.id === p.id)) s.permissions.push(p)
      })
      return
    }
    const q = parseQuestion(u)
    if (q) {
      useOi.setState((s) => {
        if (!s.questions.some((x) => x.id === q.id)) s.questions.push(q)
      })
      return
    }
  }
  // Sub-agent chips follow the stream: a status line, a stop, a report.
  if (cur) {
    useOi.setState((s) => {
      if (s.subagents) applySubAgentUpdate(s.subagents, cur.id, u)
    })
  }
  if (u.kind === "artifact") handleArtifactEvent(u)
  if (u.kind === "title" && isRoot) {
    const known = st.sessions.some((x) => x.id === u.session_id)
    useOi.setState((s) => {
      for (const x of s.sessions) if (x.id === u.session_id) x.title = u.text
      if (s.current?.id === u.session_id) s.current.title = u.text
    })
    if (!known) void refreshSessions()
    return
  }
  if (u.kind === "turn_start" && isRoot) {
    useOi.setState((s) => {
      s.running[u.session_id] = true
    })
    void refreshInbox(u.session_id)
    if (cur?.id === u.session_id) void refreshJobs(u.session_id)
    if (cur?.id === u.session_id && !cur.loading) {
      const pending = cur.items.findLast((it) => it.type === "user" && !it.eventId)
      if (pending && u.text) {
        useOi.setState((s) => {
          const it = s.current?.items.findLast((x) => x.type === "user" && !x.eventId)
          if (it && it.type === "user") it.eventId = u.text
        })
      } else if (!pending) {
        void loadSession(u.session_id, { quiet: true })
      }
    }
    return
  }
  if (u.kind === "turn_end" && isRoot) {
    useOi.setState((s) => {
      delete s.running[u.session_id]
      s.permissions = s.permissions.filter((p) => p.rootId !== u.session_id)
      s.questions = s.questions.filter((q) => q.rootId !== u.session_id)
    })
    void refreshInbox(u.session_id)
    if (cur?.id === u.session_id) void refreshJobs(u.session_id)
    void refreshSessions()
  }
  const now = useOi.getState()
  if (now.current && !now.current.loading && (u.session_id === now.current.id || root === now.current.id)) {
    useOi.setState((s) => {
      if (s.current) applyUpdate(s.current.items, s.current.id, u)
    })
    if (u.kind === "turn_end" && isRoot && u.session_id === now.current.id) {
      void loadSession(now.current.id, { quiet: true })
    }
  }
}

/** Reads the background shells of the open session, for its chip row. */
export async function refreshJobs(sessionId: string) {
  if (!sessionId || useOi.getState().current?.id !== sessionId) return
  try {
    const jobs = await api.jobs(sessionId)
    if (useOi.getState().current?.id === sessionId) useOi.setState({ jobs })
  } catch {
    // Jobs are a status row: a failure only hides it.
  }
}

/** Reads the server's inbox: the queue that survives a reload. */
export async function refreshInbox(sessionId: string) {
  if (!sessionId) return
  try {
    const items = await api.inbox(sessionId)
    useOi.setState((s) => {
      const images = new Map((s.queued[sessionId] ?? []).map((q) => [q.id, q.images]))
      if (items.length) {
        s.queued[sessionId] = items.map((i) => ({
          id: i.prompt_id,
          text: i.text,
          images: images.get(i.prompt_id) ?? [],
          delivery: i.delivery,
        }))
      } else delete s.queued[sessionId]
    })
  } catch {
    // An older server has no inbox: the queue panel stays empty.
  }
}

/** Reads the checked-out branch for a directory, for the top bar. */
export async function refreshBranch(path: string) {
  if (!path) return
  try {
    const { branch } = await api.branch(path)
    useOi.setState((s) => {
      s.branches[path] = branch
    })
  } catch {
    // Outside a repository there is no branch: the header shows none.
  }
}
