// Client for the `oi serve` HTTP API (see GET /openapi.json).

export interface SessionInfo {
  id: string
  title: string
  cwd: string
  head: string
  events: number
  created_ns: number
  running: boolean
}

export interface StoredEvent {
  id: string
  kind: string
  ts_ns: number
  tokens_in: number
  tokens_out: number
  tainted: boolean
  payload: any
}

export interface SessionDetail extends Omit<SessionInfo, "events" | "created_ns"> {
  path: StoredEvent[]
}

export interface Project {
  path: string
  name: string
  sessions: number
  last_ns: number
}

export interface ProjectList {
  /** Where a session starts when no project is given (oi serve's directory). */
  default: string
  home: string
  projects: Project[]
}

export interface DirListing {
  path: string
  parent: string
  home: string
  sep: string
  dirs: string[]
  /** With `files`: the other entries. */
  files?: string[]
}

export interface Model {
  id: string
  name: string
  provider: string
  /** The provider's display name, when the server sends one. */
  provider_name?: string
  connected: boolean
  /** Effort levels it accepts: [] = it does not reason, null = any level. */
  efforts?: string[] | null
  /** Fast mode: faster output at premium pricing. */
  fast?: boolean
}

export interface Agent {
  name: string
  description: string
  model: string
  effort: string
  mode: string
  spawn: boolean
  background: boolean
  worktree: boolean
  context: string
}

export interface Command {
  name: string
  description: string
  argument_hint: string
  source: string
}

/** The data of every /events message. */
export interface Update {
  kind: string
  session_id: string
  text: string
  tool_id: string
  tool_name: string
  is_error: boolean
  parent_session_id: string
  parent_tool_id: string
  root_session_id: string
  agent: string
  depth: number
  tokens_in: number
  tokens_out: number
  cost_usd: number
  raw: string
}

/** A background shell still running for a session. */
export interface JobInfo {
  id: string
  kind: string
  status: string
  summary: string
  started_ns: number
}

export interface ImageInput {
  media_type: string
  data: string
}

/** How a `question` tool call is answered. */
export interface QuestionReply {
  /** One string list per question; [] means the user did not answer it. */
  answers?: string[][]
  /** Dismiss the questions instead of answering them. */
  dismiss?: boolean
  /** With `dismiss`: feedback the model reads; without it the dismissal ends the step. */
  message?: string
}

/** How `POST /session/{id}/prompt` answered. */
export interface PromptReply {
  session_id: string
  model?: string
  /** "running": the turn was started. */
  status?: string
  /** The text was added to the turn that was running. */
  steered?: boolean
  /** A steer waits in the inbox for the turn's next step boundary. */
  pending?: boolean
  /** The turn ended first, so the text went to the inbox. */
  queued?: boolean
  prompt_id?: string
}

/** How `PATCH /session/{id}/inbox/{prompt_id}` answered. */
export interface InboxReply {
  session_id?: string
  prompt_id?: string
  delivery?: "steer" | "queue"
  pending?: boolean
  status?: string
}

export class ApiError extends Error {
  constructor(
    readonly status: number,
    message: string,
  ) {
    super(message)
  }
}

const TOKEN_KEY = "oi.token"
/** A token from the URL fragment or an old build, held only until exchange. */
let pendingToken = ""

function storage(): Storage | null {
  try {
    return window.localStorage
  } catch {
    return null
  }
}

/**
 * Reads `#token=` from the link `oi serve --web` printed, then hides it. The
 * token stays in memory until `claimPendingToken` exchanges it for the
 * HttpOnly session cookie. An old localStorage token is migrated the same way
 * and removed; the browser never stores the raw token again.
 */
export function takeTokenFromUrl(): void {
  const m = /(?:^#|&)token=([^&]+)/.exec(location.hash)
  if (m) {
    try {
      pendingToken = decodeURIComponent(m[1])
    } catch {
      pendingToken = ""
    }
    history.replaceState(history.state, "", location.pathname + location.search)
  }
  const old = storage()?.getItem(TOKEN_KEY) ?? ""
  storage()?.removeItem(TOKEN_KEY)
  if (!pendingToken && old) pendingToken = old
}

/** Sends a token once; the server answers with an HttpOnly session cookie. */
export async function exchangeToken(token: string): Promise<void> {
  const res = await fetch("/auth/session", {
    method: "POST",
    credentials: "same-origin",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ token }),
  })
  const data = await res.json().catch(() => null)
  if (!res.ok) {
    const message =
      res.status === 401 ? "That token was not accepted." : (data?.error?.message ?? data?.error ?? `token refused (${res.status})`)
    throw new ApiError(res.status, message)
  }
}

/**
 * Exchanges a token captured from the URL or old localStorage, if any. A bad
 * token is ignored here: the next API call decides between the cookie and the
 * TokenGate. The TokenGate itself reports a bad paste directly.
 */
export async function claimPendingToken(): Promise<void> {
  const token = pendingToken
  pendingToken = ""
  if (!token) return
  try {
    await exchangeToken(token)
  } catch {
    // A stale old token must not hide a valid session cookie.
  }
}

async function request<T>(method: string, path: string, body?: unknown): Promise<T> {
  const res = await fetch(path, {
    method,
    credentials: "same-origin",
    headers: body === undefined ? undefined : { "content-type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  })
  const text = await res.text()
  let data: any = null
  try {
    data = text ? JSON.parse(text) : null
  } catch {
    data = text
  }
  if (!res.ok) throw new ApiError(res.status, data?.error ?? (typeof data === "string" && data) ?? res.statusText)
  // every route answers JSON: anything else (a dev server's index.html) is not oi
  if (typeof data !== "object" || data === null) throw new ApiError(502, `${path}: unexpected response (is this oi serve, and up to date?)`)
  return data as T
}

export const api = {
  /** `token`: whether the server asks for one. */
  health: () => request<{ ok: boolean; version: string; token?: boolean }>("GET", "/health"),
  sessions: () => request<{ sessions: SessionInfo[] }>("GET", "/session?limit=1000").then((r) => r.sessions),
  projects: () => request<ProjectList>("GET", "/project"),
  addProject: (path: string) => request<{ path: string }>("POST", "/project", { path }),
  removeProject: (path: string) => request<{ path: string }>("DELETE", "/project", { path }),
  /** Saves a file from this device on oi's machine; mention the path to attach it. */
  upload: async (file: File) => {
    const res = await fetch(`/upload?name=${encodeURIComponent(file.name)}`, {
      method: "POST",
      credentials: "same-origin",
      headers: { "content-type": "application/octet-stream" },
      body: file,
    })
    const data = await res.json().catch(() => null)
    if (!res.ok || !data?.path) throw new ApiError(res.status, data?.error ?? `upload failed (${res.status})`)
    return data as { path: string; name: string; size: number }
  },
  listDir: (path: string, files = false) =>
    request<DirListing>("GET", `/fs?path=${encodeURIComponent(path)}${files ? "&files=1" : ""}`),
  session: (id: string) => request<SessionDetail>("GET", `/session/${encodeURIComponent(id)}`),
  createSession: (cwd?: string) => request<{ id: string }>("POST", "/session", cwd ? { cwd } : {}),
  renameSession: (id: string, title: string) =>
    request<{ ok: boolean }>("PATCH", `/session/${encodeURIComponent(id)}`, { title }),
  deleteSession: (id: string) =>
    request<{ deleted: number }>("DELETE", `/session/${encodeURIComponent(id)}`),
  prompt: (
    id: string,
    text: string,
    opts: { model?: string; effort?: string; fast?: boolean; agent?: string; images?: ImageInput[]; delivery?: "steer" | "queue" } = {},
  ) =>
    request<PromptReply>("POST", `/session/${encodeURIComponent(id)}/prompt`, {
      text,
      ...(opts.model ? { model: opts.model } : {}),
      ...(opts.effort ? { effort: opts.effort } : {}),
      ...(opts.fast !== undefined ? { fast: opts.fast } : {}),
      ...(opts.agent ? { agent: opts.agent } : {}),
      ...(opts.images?.length ? { images: opts.images } : {}),
      ...(opts.delivery ? { delivery: opts.delivery } : {}),
      ...(opts.delivery === "steer" ? { steer: true } : {}),
    }),
  cancel: (id: string) => request<unknown>("POST", `/session/${encodeURIComponent(id)}/cancel`),
  rewind: (id: string, eventId: string, files = true) =>
    request<{ head: string; restored: string[]; conflicts: string[]; failed: string[] }>(
      "POST",
      `/session/${encodeURIComponent(id)}/rewind`,
      { event_id: eventId, files },
    ),
  checkpoint: (id: string) => request<unknown>("GET", `/session/${encodeURIComponent(id)}/checkpoint`),
  /** `effort` and `fast`: the configured defaults. */
  agents: () => request<{ agents: Agent[] }>("GET", "/agents").then((r) => r.agents),
  models: () => request<{ current: string; effort?: string; fast?: boolean; models: Model[] }>("GET", "/models"),
  commands: () => request<{ commands: Command[] }>("GET", "/commands").then((r) => r.commands),
  permissions: () => request<{ permissions: Update[] }>("GET", "/permission").then((r) => r.permissions.map((u) => ({ ...u, kind: "notice" }))),
  answer: (permissionId: string, decision: "allow" | "always" | "reject") =>
    request<unknown>("POST", `/permission/${encodeURIComponent(permissionId)}`, { decision }),
  questions: () => request<{ questions: Update[] }>("GET", "/question").then((r) => r.questions.map((u) => ({ ...u, kind: "notice" }))),
  /** The server-side queue: prompts waiting for the running turn. */
  inbox: (id: string) =>
    request<{ inbox: { prompt_id: string; text: string; model: string; effort: string; delivery: "steer" | "queue" }[] }>(
      "GET",
      `/session/${encodeURIComponent(id)}/inbox`,
    ).then((r) => r.inbox),
  /** Background shells still running for a session and its sub-agents. */
  jobs: (id: string) => request<{ jobs: JobInfo[] }>("GET", `/session/${encodeURIComponent(id)}/jobs`).then((r) => r.jobs),
  /** The checked-out branch for a directory; 404 outside a repository. */
  branch: (path: string) => request<{ branch: string }>("GET", `/branch?path=${encodeURIComponent(path)}`),
  /** Removes a queued prompt; 404 means the turn ended and it already started. */
  dequeue: (id: string, promptId: string) =>
    request<unknown>("DELETE", `/session/${encodeURIComponent(id)}/inbox/${encodeURIComponent(promptId)}`),
  /** Moves a pending prompt to steer delivery; wakes a turn when the session is idle. */
  steerQueued: (id: string, promptId: string) =>
    request<InboxReply>("PATCH", `/session/${encodeURIComponent(id)}/inbox/${encodeURIComponent(promptId)}`, { delivery: "steer" }),
  /** Leaves a pending steer in the queue for the end of the turn. */
  queuePending: (id: string, promptId: string) =>
    request<InboxReply>("PATCH", `/session/${encodeURIComponent(id)}/inbox/${encodeURIComponent(promptId)}`, { delivery: "queue" }),
  answerQuestion: (questionId: string, reply: QuestionReply) =>
    request<unknown>("POST", `/question/${encodeURIComponent(questionId)}`, reply),
}

const KINDS = [
  "text",
  "thinking",
  "tool_call",
  "tool_result",
  "notice",
  "error",
  "turn_start",
  "turn_end",
  "agent_start",
  "agent_end",
  "agent_status",
  "title",
  "inbox",
]

/**
 * Subscribes to every session's updates. EventSource reconnects on its own;
 * `onOpen` runs after each (re)connect so callers can catch up.
 */
export function subscribe(onUpdate: (u: Update) => void, onOpen: () => void, onError: () => void): () => void {
  // Same-origin EventSource sends the HttpOnly session cookie automatically.
  const es = new EventSource("/events")
  for (const kind of KINDS) {
    es.addEventListener(kind, (e) => {
      try {
        onUpdate({ ...JSON.parse((e as MessageEvent).data), kind })
      } catch {
        // a malformed message: skip it
      }
    })
  }
  es.addEventListener("open", onOpen)
  es.addEventListener("error", (e) => {
    // oi also sends an update named `error` (a failed turn): it carries data,
    // a stream fault does not. Without this the badge says "reconnecting"
    // while the stream is fine.
    if ((e as MessageEvent).data !== undefined) return
    onError()
  })
  return () => es.close()
}
