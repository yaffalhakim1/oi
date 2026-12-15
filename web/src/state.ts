// App state: one store for the page, fed by the HTTP API and the /events stream.
// The app renders only in the browser, so the store lives at module scope.

import { createSignal, createStore, reconcile } from "solid-js"
import { api, ApiError, subscribe, type Agent, type Command, type ImageInput, type JobInfo, type Model, type Project, type ProjectList, type QuestionReply, type SessionInfo, type Update } from "./api"
import { applySubAgentUpdate, subagentsFromHistory, type SubAgent } from "./subagents"
import { applyUpdate, fromHistory, lastModel, switchLabel, type Item, type Selection } from "./timeline"

export interface Permission {
  id: string
  sessionId: string
  rootId: string
  agent: string
  tool: string
  summary: string
  command: string
  diff: string
  rules: string[]
}

/** One question of a `question` tool call. */
export interface QuestionItem {
  header: string
  question: string
  options: { label: string; description: string }[]
  multiple: boolean
}

/** A `question` tool call waiting for answers, from this session or a sub-agent's. */
export interface QuestionRequest {
  id: string
  sessionId: string
  rootId: string
  agent: string
  questions: QuestionItem[]
}

export interface Current {
  id: string
  title: string
  cwd: string
  items: Item[]
  lastModel: string
  loading: boolean
  error: string
}

/** A prompt the user sent while a turn was running. */
export interface Queued {
  id: string
  text: string
  images: ImageInput[]
}

interface State {
  auth: "checking" | "ok" | "needed"
  version: string
  /** The server runs without a token (anyone on this machine can use it). */
  open: boolean
  live: boolean
  sessions: SessionInfo[]
  projects: Project[]
  /** oi serve's directory: where sessions start without a project. */
  defaultCwd: string
  home: string
  /** The project the home page starts its session in. */
  project: string
  running: Record<string, boolean>
  /** Prompts waiting for the running turn to end, per session. */
  queued: Record<string, Queued[]>
  permissions: Permission[]
  questions: QuestionRequest[]
  models: Model[]
  /** Agent profiles the server loaded (builtins, files, plugins). */
  agents: Agent[]
  defaultModel: string
  defaultEffort: string
  defaultFast: boolean
  /** Effort and fast mode picked per session ("" = the home page's new session). */
  effortChoice: Record<string, string>
  fastChoice: Record<string, boolean>
  commands: Command[]
  /** Model picked per session ("" = the home page's new session). */
  modelChoice: Record<string, string>
  /** Agent picked per session ("" = the root agent's default). */
  agentChoice: Record<string, string>
  current: Current | null
  /** The sub-agents the current session started, for its chip group. */
  subagents: SubAgent[]
  /** Background shells still running for the current session. */
  jobs: JobInfo[]
  /** Checked-out branch per directory, for the header. */
  branches: Record<string, string>
  banner: string
}

export const [state, setState] = createStore<State>({
  auth: "checking",
  version: "",
  open: false,
  live: false,
  sessions: [],
  projects: [],
  defaultCwd: "",
  home: "",
  project: readPref("oi.project") ?? "",
  running: {},
  queued: {},
  permissions: [],
  questions: [],
  models: [],
  agents: [],
  defaultModel: "",
  defaultEffort: "high",
  defaultFast: false,
  effortChoice: {},
  fastChoice: {},
  commands: [],
  modelChoice: {},
  agentChoice: {},
  current: null,
  subagents: [],
  jobs: [],
  branches: {},
  banner: "",
})

// ---- per-browser preferences --------------------------------------------------

function readPref(key: string): string | null {
  try {
    return localStorage.getItem(key)
  } catch {
    return null
  }
}

function writePref(key: string, value: string) {
  try {
    localStorage.setItem(key, value)
  } catch {}
}

// ---- routing ------------------------------------------------------------------

const [pathname, setPathname] = createSignal(location.pathname)
export { pathname }

export function routeSession(path: string): string | null {
  const m = /^\/s\/([^/]+)/.exec(path)
  return m ? decodeURIComponent(m[1]) : null
}

/** Loads the session the URL names, or clears it on the home page. */
function syncRoute(): Promise<void> {
  const id = routeSession(location.pathname)
  if (id) return state.current?.id === id ? Promise.resolve() : loadSession(id)
  if (state.current)
    setState((s) => {
      s.current = null
      s.subagents = []
      s.jobs = []
    })
  return Promise.resolve()
}

export function navigate(path: string): Promise<void> {
  if (path !== location.pathname) {
    history.pushState(null, "", path)
    setPathname(path)
  }
  return syncRoute()
}

window.addEventListener("popstate", () => {
  setPathname(location.pathname)
  syncRoute()
})

// ---- composer draft (Edit from here fills it) -----------------------------------

export const [draft, setDraft] = createSignal("")

// ---- loading ----------------------------------------------------------------------

/** Running flags from a fresh session list (the stream keeps them current). */
function runningFrom(sessions: SessionInfo[]): Record<string, boolean> {
  return Object.fromEntries(sessions.filter((x) => x.running).map((x) => [x.id, true]))
}

function showError(e: unknown) {
  if (e instanceof ApiError && e.status === 401) {
    setState((s) => {
      s.auth = "needed"
    })
    return
  }
  setState((s) => {
    s.banner = e instanceof Error ? e.message : String(e)
  })
}

export function showBanner(message: string) {
  setState((s) => {
    s.banner = message
  })
}

export function dismissBanner() {
  setState((s) => {
    s.banner = ""
  })
}

let unsubscribe: (() => void) | null = null
let opened = false

/** Checks the token, then loads everything and starts the event stream. */
export async function connect() {
  try {
    const [sessions, models] = await Promise.all([api.sessions(), api.models()])
    const projects = await loadProjects(sessions)
    const health = await api.health()
    setState((s) => {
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
      setState((s) => {
        s.auth = "needed"
      })
    } else {
      setState((s) => {
        s.auth = "ok"
        s.banner = `Cannot reach oi serve: ${e instanceof Error ? e.message : e}`
      })
    }
    return
  }
  syncRoute()
  api.agents().then(
    (agents) => setState((s) => void (s.agents = agents)),
    () => {},
  )
  api.commands().then(
    (commands) => setState((s) => void (s.commands = commands)),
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
  setState((s) => {
    s.live = true
  })
  // after subscribing, so none falls between the list and the stream
  refreshPermissions()
  refreshQuestions()
  // catch up on what happened while the stream was down
  if (reconnect) {
    refreshSessions()
    const id = state.current?.id
    if (id) {
      void loadSession(id, { quiet: true })
      void refreshInbox(id)
      void refreshJobs(id)
    }
  }
}

function onStreamError() {
  setState((s) => {
    s.live = false
  })
}

let hiddenAt = 0
let listening = false

/**
 * A phone freezes the page when the app goes to the background. The event
 * stream can be dead on return while the page still shows the old timeline,
 * so a return after a moment away reopens the stream. Its open handler
 * reloads the session, the queue and the background shells.
 */
function installLifecycle() {
  if (listening) return
  listening = true
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState !== "visible") {
      hiddenAt = Date.now()
      return
    }
    // a quick app switch keeps the socket; anything longer may have lost it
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
  if (document.visibilityState !== "visible" || state.auth !== "ok") return
  refreshPermissions()
  refreshQuestions()
  const id = state.current?.id
  if (id) {
    void refreshInbox(id)
    void refreshJobs(id)
  }
  openStream()
}

/** Approval requests announced before this page connected. */
async function refreshPermissions() {
  try {
    const list = (await api.permissions()).map(parsePermission).filter((p): p is Permission => !!p)
    setState((s) => {
      s.permissions = list
    })
  } catch {}
}

/** Questions announced before this page connected. */
async function refreshQuestions() {
  try {
    const list = (await api.questions()).map(parseQuestion).filter((q): q is QuestionRequest => !!q)
    setState((s) => {
      s.questions = list
    })
  } catch {}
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
      } else byCwd.set(x.cwd, { path: x.cwd, name: x.cwd.split(/[\\/]/).filter(Boolean).pop() ?? x.cwd, sessions: 1, last_ns: x.created_ns })
    }
    return { default: "", home: "", projects: [...byCwd.values()].sort((a, b) => b.last_ns - a.last_ns) }
  }
}

export async function refreshSessions() {
  try {
    const sessions = await api.sessions()
    const projects = await loadProjects(sessions)
    setState((s) => {
      reconcile(projects.projects, "path")(s.projects)
      reconcile(sessions, "id")(s.sessions)
      s.running = { ...runningFrom(sessions), ...pick(s.running, (id) => !sessions.some((x) => x.id === id)) }
    })
  } catch (e) {
    showError(e)
  }
}

function pick(r: Record<string, boolean>, keep: (id: string) => boolean): Record<string, boolean> {
  return Object.fromEntries(Object.entries(r).filter(([id]) => keep(id)))
}

let loadSeq = 0

export async function loadSession(id: string, opts: { quiet?: boolean } = {}) {
  const seq = ++loadSeq
  if (!opts.quiet || state.current?.id !== id) {
    // the list already knows the title and directory: the header stays put while the rest loads
    const known = state.sessions.find((x) => x.id === id)
    setState((s) => {
      s.current = { id, title: known?.title ?? "", cwd: known?.cwd ?? "", items: [], lastModel: "", loading: true, error: "" }
      s.jobs = []
    })
  }
  try {
    const d = await api.session(id)
    if (seq !== loadSeq) return
    const next: Current = { id: d.id, title: d.title, cwd: d.cwd, items: fromHistory(d.path, d.running), lastModel: lastModel(d.path), loading: false, error: "" }
    const subs = subagentsFromHistory(d.path)
    void refreshInbox(d.id)
    void refreshJobs(d.id)
    setState((s) => {
      // same session: merge, so unchanged items keep their DOM (open tool calls stay open)
      if (s.current?.id === d.id) reconcile(next, "id")(s.current)
      else s.current = next
      s.subagents = subs
      if (d.running) s.running[d.id] = true
      else delete s.running[d.id]
    })
  } catch (e) {
    if (seq !== loadSeq) return
    if (e instanceof ApiError && e.status === 401) return showError(e)
    setState((s) => {
      if (s.current) {
        s.current.loading = false
        s.current.error = e instanceof Error ? e.message : String(e)
      }
    })
  }
}

// ---- live updates ---------------------------------------------------------------------

function parsePermission(u: Update): Permission | null {
  let raw: any
  try {
    raw = JSON.parse(u.raw)
  } catch {
    return null
  }
  if (!raw?.permission_id) return null
  // "permission p3: [label] summary (POST /permission/p3 ...)"
  let summary = u.text.replace(/^permission \S+: /, "")
  const post = summary.lastIndexOf(" (POST /permission/")
  if (post >= 0) summary = summary.slice(0, post)
  return {
    id: raw.permission_id,
    sessionId: u.session_id,
    rootId: u.root_session_id || u.session_id,
    agent: u.agent,
    tool: u.tool_name,
    summary,
    command: raw.command ?? "",
    diff: raw.diff ?? "",
    rules: Array.isArray(raw.rules) ? raw.rules.map(String) : [],
  }
}

function parseQuestion(u: Update): QuestionRequest | null {
  let raw: any
  try {
    raw = JSON.parse(u.raw)
  } catch {
    return null
  }
  if (!raw?.question_id || !Array.isArray(raw.questions)) return null
  return {
    id: raw.question_id,
    sessionId: u.session_id,
    rootId: u.root_session_id || u.session_id,
    agent: u.agent,
    questions: raw.questions.map((q: any) => ({
      header: String(q.header ?? ""),
      question: String(q.question ?? ""),
      options: Array.isArray(q.options)
        ? q.options.map((o: any) => ({ label: String(o.label ?? ""), description: String(o.description ?? "") }))
        : [],
      multiple: q.multiple === true,
    })),
  }
}

function onUpdate(u: Update) {
  const root = u.root_session_id || u.session_id
  const isRoot = !u.parent_session_id
  const cur = state.current

  if (u.kind === "notice") {
    const p = parsePermission(u)
    if (p) {
      setState((s) => {
        if (!s.permissions.some((x) => x.id === p.id)) s.permissions.push(p)
      })
      return
    }
    const q = parseQuestion(u)
    if (q) {
      setState((s) => {
        if (!s.questions.some((x) => x.id === q.id)) s.questions.push(q)
      })
      return
    }
  }
  // Sub-agent chips follow the stream: a status line, a stop, a report.
  if (cur) setState((s) => applySubAgentUpdate(s.subagents, cur.id, u))
  if (u.kind === "title" && isRoot) {
    const known = state.sessions.some((x) => x.id === u.session_id)
    setState((s) => {
      for (const x of s.sessions) if (x.id === u.session_id) x.title = u.text
      if (s.current?.id === u.session_id) s.current.title = u.text
    })
    if (!known) refreshSessions()
    return
  }
  if (u.kind === "turn_start" && isRoot) {
    setState((s) => {
      s.running[u.session_id] = true
    })
    // the server starts one queued prompt at every turn end: its row is gone
    void refreshInbox(u.session_id)
    if (cur?.id === u.session_id) void refreshJobs(u.session_id)
    if (cur?.id === u.session_id && !cur.loading) {
      // our own prompt: the stored event id arrives now; another client's: fetch it
      const pending = cur.items.findLast((it) => it.type === "user" && !it.eventId)
      if (pending && u.text) {
        setState((s) => {
          const it = s.current!.items.findLast((x) => x.type === "user" && !x.eventId)
          if (it && it.type === "user") it.eventId = u.text
        })
      } else if (!pending) {
        loadSession(u.session_id, { quiet: true })
      }
    }
    return
  }
  if (u.kind === "turn_end" && isRoot) {
    setState((s) => {
      delete s.running[u.session_id]
      // a finished turn answers nothing more
      s.permissions = s.permissions.filter((p) => p.rootId !== u.session_id)
      s.questions = s.questions.filter((q) => q.rootId !== u.session_id)
    })
    // The server starts one queued prompt at every turn end, so a stop is
    // enough to run the queue. Read it back instead of sending it from here.
    void refreshInbox(u.session_id)
    if (cur?.id === u.session_id) void refreshJobs(u.session_id)
    refreshSessions()
  }
  if (cur && !cur.loading && (u.session_id === cur.id || root === cur.id)) {
    setState((s) => {
      if (s.current) applyUpdate(s.current.items, s.current.id, u)
    })
    if (u.kind === "turn_end" && isRoot && u.session_id === cur.id) {
      // the stored branch is the source of truth: event ids for rewinding
      loadSession(cur.id, { quiet: true })
    }
  }
}

// ---- actions ----------------------------------------------------------------------------

export function chosenModel(sessionId: string): string {
  return state.modelChoice[sessionId] || (state.current?.id === sessionId ? state.current.lastModel : "") || state.defaultModel
}

export function chosenAgent(sessionId: string): string {
  return state.agentChoice[sessionId] ?? ""
}

export function chooseAgent(sessionId: string, name: string) {
  setState((s) => {
    if (name) s.agentChoice[sessionId] = name
    else delete s.agentChoice[sessionId]
  })
}

export function chooseModel(sessionId: string, model: string) {
  setState((s) => {
    s.modelChoice[sessionId] = model
  })
}

const EFFORT_ORDER = ["none", "minimal", "low", "medium", "high", "xhigh", "max"]

/** The effort a model runs at: the wanted level, or the nearest one below it that the model accepts (as oi clamps it). */
export function clampEffort(want: string, efforts: string[] | null | undefined): string {
  if (!efforts) return want
  if (efforts.length === 0 || efforts.includes(want)) return efforts.length ? want : ""
  const w = EFFORT_ORDER.indexOf(want)
  let best = ""
  for (const e of efforts) if (EFFORT_ORDER.indexOf(e) <= w && EFFORT_ORDER.indexOf(e) > EFFORT_ORDER.indexOf(best)) best = e
  return best || efforts[0]
}

export function chosenEffort(sessionId: string): string {
  return state.effortChoice[sessionId] || state.defaultEffort
}

export function chooseEffort(sessionId: string, effort: string) {
  setState((s) => {
    s.effortChoice[sessionId] = effort
  })
}

export function chosenFast(sessionId: string): boolean {
  return state.fastChoice[sessionId] ?? state.defaultFast
}

export function chooseFast(sessionId: string, on: boolean) {
  setState((s) => {
    s.fastChoice[sessionId] = on
  })
}

export async function sendPrompt(sessionId: string, text: string, images: ImageInput[] = []) {
  // A turn is running: the text steers it rather than waiting behind it, so
  // the model gets it at its next step and the user never has to wait.
  if (state.running[sessionId]) return steerPrompt(sessionId, text, images)
  return startTurn(sessionId, text, images)
}

/** Starts a turn with the text, whatever else is running. */
async function startTurn(sessionId: string, text: string, images: ImageInput[]) {
  const model = state.modelChoice[sessionId]
  // what the composer shows is what is sent (the server clamps effort per model)
  const effort = state.effortChoice[sessionId]
  const fast = state.fastChoice[sessionId]
  const agent = state.agentChoice[sessionId]
  setState((s) => {
    s.running[sessionId] = true
    if (s.current?.id === sessionId) {
      const items = s.current.items
      const selection = { model, effort, fast }
      let prev: Selection | undefined
      for (let i = items.length - 1; i >= 0; i--) {
        const it = items[i]
        if (it.type === "user") {
          prev = it.selection
          break
        }
      }
      const label = switchLabel(selection, prev)
      if (label) items.push({ type: "switch", id: `switch:${Date.now()}`, text: label })
      items.push({ type: "user", id: `local:${Date.now()}`, text, images: images.length, selection })
    }
  })
  try {
    await api.prompt(sessionId, text, { model, effort, fast, agent, images })
  } catch (e) {
    const busy = e instanceof ApiError && e.status === 409
    setState((s) => {
      if (!busy) delete s.running[sessionId]
      if (s.current?.id === sessionId) {
        // take the message back so it can be sent again
        const i = s.current.items.findLastIndex((x) => x.type === "user" && !x.eventId)
        if (i >= 0) s.current.items.splice(i, 1)
      }
    })
    setDraft(text)
    showError(busy ? new Error("A turn is already running in this session. Stop it or wait.") : e)
  }
}

/**
 * Queues the text on the server for the turn that runs, the way Enter does
 * not: the server starts it when that turn ends, and the inbox outlives a
 * reload. A reply without "queued" means the turn ended first, and the server
 * started the text as a turn of its own.
 */
export async function queuePrompt(sessionId: string, text: string, images: ImageInput[] = []) {
  try {
    const reply = await api.prompt(sessionId, text, {
      model: state.modelChoice[sessionId],
      effort: state.effortChoice[sessionId],
      fast: state.fastChoice[sessionId],
      agent: state.agentChoice[sessionId],
      images,
    })
    if (!reply.queued || !reply.prompt_id) return
    const id = reply.prompt_id
    setState((s) => {
      const list = s.queued[sessionId] ?? []
      s.queued[sessionId] = [...list, { id, text, images }]
    })
  } catch (e) {
    setDraft(text)
    showError(e)
  }
}

/** Reads the checked-out branch for a directory, for the top bar. */
export async function refreshBranch(path: string) {
  if (!path) return
  try {
    const { branch } = await api.branch(path)
    setState((s) => {
      s.branches[path] = branch
    })
  } catch {}
}

/** Reads the background shells of the open session, for its chip row. */
export async function refreshJobs(sessionId: string) {
  if (!sessionId || state.current?.id !== sessionId) return
  try {
    const jobs = await api.jobs(sessionId)
    if (state.current?.id === sessionId) {
      setState((s) => {
        s.jobs = jobs
      })
    }
  } catch {}
}

/** Reads the server's inbox: the queue that survives a reload. */
export async function refreshInbox(sessionId: string) {
  if (!sessionId) return
  try {
    const items = await api.inbox(sessionId)
    setState((s) => {
      const images = new Map((s.queued[sessionId] ?? []).map((q) => [q.id, q.images]))
      if (items.length) {
        s.queued[sessionId] = items.map((i) => ({
          id: i.prompt_id,
          text: i.text,
          images: images.get(i.prompt_id) ?? [],
        }))
      } else delete s.queued[sessionId]
    })
  } catch {}
}

/**
 * Adds the text to the turn that is running. If that turn ends first, the
 * server queues it like any other prompt and the reply says so.
 */
export async function steerPrompt(sessionId: string, text: string, images: ImageInput[] = []) {
  const id = `steer:${Date.now()}:${Math.random().toString(36).slice(2, 7)}`
  setState((s) => {
    if (s.current?.id === sessionId) {
      s.current.items.push({ type: "user", id, text, images: images.length, steer: true, pending: true })
    }
  })
  try {
    const reply = await api.prompt(sessionId, text, { steer: true, images })
    if (reply.queued) showBanner("The turn ended; the message is queued for the next one.")
  } catch (e) {
    // take it back so it can be sent again
    setState((s) => {
      if (s.current?.id !== sessionId) return
      const i = s.current.items.findIndex((x) => x.type === "user" && x.id === id)
      if (i >= 0) s.current.items.splice(i, 1)
    })
    setDraft(text)
    showError(e)
  }
}

export function queuedFor(sessionId: string): Queued[] {
  return state.queued[sessionId] ?? []
}

/**
 * Cancels a queued prompt on the server and drops its row. False when the
 * server says it already started: the turn ended, so the text runs anyway.
 */
async function takeQueued(sessionId: string, id: string): Promise<Queued | null> {
  const item = (state.queued[sessionId] ?? []).find((q) => q.id === id) ?? null
  setState((s) => {
    const list = (s.queued[sessionId] ?? []).filter((q) => q.id !== id)
    if (list.length) s.queued[sessionId] = list
    else delete s.queued[sessionId]
  })
  try {
    await api.dequeue(sessionId, id)
    return item
  } catch (e) {
    if (e instanceof ApiError && e.status === 404) return null
    showError(e)
    if (item) {
      setState((s) => {
        s.queued[sessionId] = [...(s.queued[sessionId] ?? []), item]
      })
    }
    return null
  }
}

export function removeQueued(sessionId: string, id: string) {
  void takeQueued(sessionId, id)
}

/** Sends a queued prompt now: the server steers the turn, or starts one. */
export async function sendQueued(sessionId: string, id: string) {
  const item = (state.queued[sessionId] ?? []).find((q) => q.id === id)
  if (!item) return
  setState((s) => {
    const list = (s.queued[sessionId] ?? []).filter((q) => q.id !== id)
    if (list.length) s.queued[sessionId] = list
    else delete s.queued[sessionId]
  })
  try {
    await api.steerQueued(sessionId, id)
  } catch (e) {
    // 404 means the turn ended and the prompt already started.
    if (!(e instanceof ApiError && e.status === 404)) {
      showError(e)
      if (item) setState((s) => { s.queued[sessionId] = [...(s.queued[sessionId] ?? []), item] })
    }
  }
  void refreshInbox(sessionId)
}

/** Takes a queued prompt back into the composer. */
export async function takeBackQueued(sessionId: string, id: string) {
  const item = await takeQueued(sessionId, id)
  if (item) setDraft(item.text)
}

/**
 * The project the home page starts in: the one picked last if it is still
 * listed, else the most recently used one, else oi serve's directory.
 */
export function homeProject(): string {
  const p = state.project
  if (p && (p === state.defaultCwd || state.projects.some((x) => x.path === p))) return p
  return state.projects[0]?.path ?? state.defaultCwd
}

export function chooseProject(path: string) {
  writePref("oi.project", path)
  setState((s) => {
    s.project = path
  })
}

/** Adds a directory as a project and makes it the home page's choice. */
export async function addProject(path: string): Promise<boolean> {
  try {
    const r = await api.addProject(path)
    chooseProject(r.path)
    await refreshSessions()
    return true
  } catch (e) {
    showError(e)
    return false
  }
}

/** Hides a project from the sidebar; its sessions are kept. */
export async function removeProject(path: string) {
  try {
    await api.removeProject(path)
    await refreshSessions()
    if (state.current?.cwd === path) navigate("/")
  } catch (e) {
    showError(e)
  }
}

/** Opens the home page to start a session, in `project` when given. */
export function newSession(project?: string) {
  if (project) chooseProject(project)
  navigate("/")
}

/**
 * Opens a sub-agent's session. The session list leaves child sessions out, so
 * `loadSession` fetches it by id: the same route as any other session.
 */
export function openSubagent(child: string): Promise<void> {
  if (!child) return Promise.resolve()
  return navigate(`/s/${encodeURIComponent(child)}`)
}

export async function startSession(text: string, images: ImageInput[], cwd = homeProject()) {
  try {
    const { id } = await api.createSession(cwd)
    const model = state.modelChoice[""]
    if (model) chooseModel(id, model)
    if (state.effortChoice[""]) chooseEffort(id, state.effortChoice[""])
    if (state.agentChoice[""]) chooseAgent(id, state.agentChoice[""])
    if (state.fastChoice[""] !== undefined) chooseFast(id, state.fastChoice[""])
    await navigate(`/s/${encodeURIComponent(id)}`)
    refreshSessions()
    if (text) await sendPrompt(id, text, images)
  } catch (e) {
    setDraft(text)
    showError(e)
  }
}

export async function cancelTurn(sessionId: string) {
  try {
    await api.cancel(sessionId)
  } catch (e) {
    // 409: it already ended
    if (!(e instanceof ApiError && e.status === 409)) showError(e)
    setState((s) => {
      delete s.running[sessionId]
    })
  }
  // The cancelled turn ends like any other, and the server then starts the
  // next queued prompt. Read the inbox back so its row leaves the panel.
  void refreshInbox(sessionId)
}

export async function answerPermission(id: string, decision: "allow" | "always" | "reject") {
  setState((s) => {
    s.permissions = s.permissions.filter((p) => p.id !== id)
  })
  try {
    await api.answer(id, decision)
  } catch (e) {
    // 404: answered elsewhere, expired or cancelled
    if (!(e instanceof ApiError && e.status === 404)) showError(e)
  }
}

/** Sends the answers (one list per question) and clears the request. */
export async function answerQuestion(id: string, answers: string[][]) {
  setState((s) => {
    s.questions = s.questions.filter((q) => q.id !== id)
  })
  try {
    await api.answerQuestion(id, { answers })
  } catch (e) {
    if (!(e instanceof ApiError && e.status === 404)) showError(e)
  }
}

/** Dismisses the questions; `message` (optional) is feedback the model reads. */
export async function dismissQuestion(id: string, message = "") {
  setState((s) => {
    s.questions = s.questions.filter((q) => q.id !== id)
  })
  try {
    await api.answerQuestion(id, message ? { dismiss: true, message } : { dismiss: true })
  } catch (e) {
    if (!(e instanceof ApiError && e.status === 404)) showError(e)
  }
}

/** Moves the head back so `item` and everything after it is undone. */
export async function rewindTo(sessionId: string, eventId: string, files: boolean) {
  try {
    const r = await api.rewind(sessionId, eventId, files)
    await loadSession(sessionId, { quiet: true })
    const problems = [...r.conflicts.map((f) => `${f} (changed since oi wrote it)`), ...r.failed]
    if (problems.length) showError(new Error(`Rewound, but these files were left alone: ${problems.join(", ")}`))
    return true
  } catch (e) {
    showError(e)
    return false
  }
}

export async function downloadCheckpoint(sessionId: string) {
  try {
    const data = await api.checkpoint(sessionId)
    const blob = new Blob([JSON.stringify(data, null, 2)], { type: "application/json" })
    const a = document.createElement("a")
    a.href = URL.createObjectURL(blob)
    a.download = `oi-${sessionId}.json`
    a.click()
    setTimeout(() => URL.revokeObjectURL(a.href), 1000)
  } catch (e) {
    showError(e)
  }
}

