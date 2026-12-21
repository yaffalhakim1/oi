// App state for the oi web client: the HTTP API and the /events stream feed one
// store. Components subscribe with `useOi(selector)`.

import { create } from "zustand"
import { immer } from "zustand/middleware/immer"
import type {
  Agent,
  Artifact,
  ArtifactComment,
  ArtifactVersion,
  Command,
  ImageInput,
  JobInfo,
  Model,
  Project,
  SessionInfo,
} from "./api"
import type { SubAgent } from "./subagents"
import type { Item } from "./timeline"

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
  /** Context tokens of the latest assistant step, and the session cost in USD. */
  contextTokens: number
  costUsd: number
  loading: boolean
  error: string
}

/** A prompt waiting on the server: a steer for the next step, or the queue. */
export interface Queued {
  id: string
  text: string
  images: ImageInput[]
  delivery: "steer" | "queue"
}

/** Decoded bytes of the artifact version on screen. */
export interface ArtifactContentState {
  artifactId: string
  version: number
  kind: string
  mediaType: string
  text: string
  /** Blob URL for image artifacts; revoked when it is replaced or closed. */
  url: string
  loading: boolean
  error: string
}

/** The artifacts drawer: the session list, the open artifact, and its data. */
export interface ArtifactsState {
  /** The session the list belongs to. */
  sessionId: string
  list: Artifact[]
  panel: boolean
  openId: string
  versions: ArtifactVersion[]
  version: number
  comments: ArtifactComment[]
  content: ArtifactContentState | null
  loading: boolean
  error: string
}

export function emptyArtifacts(): ArtifactsState {
  return {
    sessionId: "",
    list: [],
    panel: false,
    openId: "",
    versions: [],
    version: 0,
    comments: [],
    content: null,
    loading: false,
    error: "",
  }
}

export interface OiState {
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
  /** Artifacts of the current session and the drawer state. */
  artifacts: ArtifactsState
  /** Checked-out branch per directory, for the header. */
  branches: Record<string, string>
  banner: string
  /** Composer text: Edit from here fills it. */
  draft: string
  pathname: string
}

function readPref(key: string): string | null {
  try {
    return localStorage.getItem(key)
  } catch {
    return null
  }
}

export function writeLocal(key: string, value: string) {
  try {
    localStorage.setItem(key, value)
  } catch {
    // A private window can refuse storage: preferences are not critical.
  }
}

const initial: OiState = {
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
  artifacts: emptyArtifacts(),
  branches: {},
  banner: "",
  draft: "",
  pathname: typeof location === "undefined" ? "/" : location.pathname,
}

export const useOi = create<OiState>()(immer(() => ({ ...initial })))

export function openRoute(path: string) {
  if (path !== location.pathname) {
    history.pushState(null, "", path)
    useOi.setState({ pathname: path })
  }
}

export function routeSession(path: string): string | null {
  const m = /^\/s\/([^/]+)/.exec(path)
  return m ? decodeURIComponent(m[1]) : null
}

if (typeof window !== "undefined") {
  window.addEventListener("popstate", () => {
    useOi.setState({ pathname: location.pathname })
  })
}

export function setDraft(text: string) {
  useOi.setState({ draft: text })
}

export function showBanner(message: string) {
  useOi.setState({ banner: message })
}

export function dismissBanner() {
  useOi.setState({ banner: "" })
}

