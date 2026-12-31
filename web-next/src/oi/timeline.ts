// A session's conversation as display items: built from its stored branch,
// then extended live from /events while a turn runs.

import { artifactItem, artifactMeta, type ArtifactMeta } from "../artifacts/meta"
import type { FileReference } from "../files/reference"
import { userFiles } from "../files/user-files"
import type { ImageInput, StoredEvent, Update } from "./api"
import { toolPreview } from "./tool-preview"

export interface Selection {
  model?: string
  effort?: string
  fast?: boolean
}

/** "Switched model to …" / "Switched variant to …", or "" when nothing changed. */
export function switchLabel(cur: Selection, prev: Selection | undefined): string {
  if (!prev) return ""
  if ((cur.model ?? "") !== (prev.model ?? "")) return cur.model ? `Switched model to ${cur.model}` : ""
  if ((cur.effort ?? "") !== (prev.effort ?? "")) return `Switched variant to ${cur.effort || "default"}`
  if (!!cur.fast !== !!prev.fast) return cur.fast ? "Fast mode on" : "Fast mode off"
  return ""
}

export interface UserItem {
  type: "user"
  id: string
  text: string
  images: ImageInput[]
  /** Files attached to or mentioned in the message. */
  files?: FileReference[]
  /** What the turn ran with: model ref, effort, fast. */
  selection?: Selection
  /** The stored user event (absent until the turn starts). */
  eventId?: string
  /** The event before it: rewinding there takes this message back. */
  parentId?: string
  steer?: boolean
}

/** The image blocks of a stored user or steer event, as client image inputs. */
function blockImages(blocks: any): ImageInput[] {
  if (!Array.isArray(blocks)) return []
  const out: ImageInput[] = []
  for (const b of blocks) {
    if (b?.type !== "image" || typeof b.source?.data !== "string") continue
    out.push({ media_type: b.source.media_type || "image/png", data: b.source.data })
  }
  return out
}

export interface AssistantItem {
  type: "assistant"
  id: string
  text: string
  thinking: string
  /** Still receiving deltas. */
  open?: boolean
}

export interface ToolItem {
  type: "tool"
  /** The tool_use id. */
  id: string
  name: string
  title: string
  input: any
  output?: string
  isError?: boolean
  done: boolean
  /** A sub-agent's session. */
  child?: string
  /** A sub-agent's latest progress line. */
  activity?: string
}

export interface NoteItem {
  type: "note"
  id: string
  text: string
  tone: "info" | "error"
}

/** A sub-agent's delivered report: JSON as fields, prose as Markdown. */
export interface ReportItem {
  type: "report"
  id: string
  agent: string
  status: string
  text: string
}

export interface ArtifactItem {
  type: "artifact"
  id: string
  artifactId: string
  kind: string
  title: string
  version: number
  status: string
  summary: string
}

function upsertArtifact(items: Item[], id: string, meta: ArtifactMeta): void {
  for (const item of items) {
    if (item.type !== "artifact" || item.artifactId !== meta.artifact_id) continue
    item.kind = meta.kind
    item.title = meta.title
    item.version = meta.version
    item.status = meta.status
    item.summary = meta.summary
    return
  }
  items.push(artifactItem(id, meta))
}

export interface SwitchItem {
  type: "switch"
  id: string
  text: string
}

export interface TurnItem {
  type: "turn"
  id: string
  stopReason: string
  tokensIn: number
  tokensOut: number
  costUsd?: number
  /** The model that ran this turn, when an assistant event named it. */
  model?: string
}

export type Item = UserItem | AssistantItem | ToolItem | NoteItem | TurnItem | SwitchItem | ReportItem | ArtifactItem

const TAINT_OPEN = '<untrusted-data source="'
const TAINT_CLOSE = "</untrusted-data>"

/** A tool result without the frame oi wraps untrusted output in. */
export function stripTaint(s: string): string {
  if (!s.startsWith(TAINT_OPEN)) return s
  const nl = s.indexOf("\n")
  if (nl < 0) return s
  const end = s.lastIndexOf(TAINT_CLOSE)
  let body = end > nl ? s.slice(nl + 1, end) : s.slice(nl + 1)
  if (body.endsWith("\n")) body = body.slice(0, -1)
  const after = end > nl ? s.slice(end + TAINT_CLOSE.length) : ""
  return body + after
}

/** The model of one assistant event, in the same "provider/model" shape as lastModel. */
function eventModel(ev: StoredEvent): string {
  const src: string = ev.payload?.src ?? ""
  const bar = src.indexOf("|")
  if (bar >= 0) return src.slice(bar + 1)
  if (ev.payload?.model) return `anthropic/${ev.payload.model}`
  return ""
}

/** The model a session last used ("provider/model"), from its assistant events. */
export function lastModel(path: StoredEvent[]): string {
  for (let i = path.length - 1; i >= 0; i--) {
    const ev = path[i]
    if (ev.kind !== "assistant") continue
    return eventModel(ev)
  }
  return ""
}

/** Display items for a stored branch (root to head). */
export function fromHistory(path: StoredEvent[], running = false): Item[] {
  const items: Item[] = []
  const tools = new Map<string, ToolItem>()
  let tokensIn = 0
  let tokensOut = 0
  let turnModel = ""
  let inTurn = false
  let prevSel: Selection | undefined
  const closeTurn = (id: string) => {
    if (!inTurn) return
    items.push({
      type: "turn",
      id: `turn:${id}`,
      stopReason: "",
      tokensIn,
      tokensOut,
      model: turnModel || undefined,
    })
    inTurn = false
    tokensIn = 0
    tokensOut = 0
    turnModel = ""
  }
  path.forEach((ev, idx) => {
    const v = ev.payload ?? {}
    switch (ev.kind) {
      case "user": {
        closeTurn(ev.id)
        inTurn = true
        const selection: Selection = {
          model: typeof v.model === "string" ? v.model : undefined,
          effort: typeof v.effort === "string" ? v.effort : undefined,
          fast: typeof v.fast === "boolean" ? v.fast : undefined,
        }
        const label = switchLabel(selection, prevSel)
        if (label) items.push({ type: "switch", id: `switch:${ev.id}`, text: label })
        prevSel = selection
        items.push({
          type: "user",
          id: ev.id,
          eventId: ev.id,
          parentId: idx > 0 ? path[idx - 1].id : undefined,
          text: v.text ?? "",
          images: blockImages(v.blocks),
          files: userFiles(v.files, v.text ?? ""),
          selection,
        })
        break
      }
      case "steer":
        items.push({
          type: "user",
          id: ev.id,
          eventId: ev.id,
          text: v.text ?? "",
          images: blockImages(v.blocks),
          files: userFiles(v.files, v.text ?? ""),
          steer: true,
        })
        break
      case "assistant": {
        tokensIn = ev.tokens_in || tokensIn
        tokensOut += ev.tokens_out || 0
        const model = eventModel(ev)
        if (model) turnModel = model
        let text = ""
        let thinking = ""
        for (const blk of v.content ?? []) {
          if (blk.type === "text") text += blk.text ?? ""
          else if (blk.type === "thinking") thinking += blk.thinking ?? ""
        }
        if (text || thinking) items.push({ type: "assistant", id: ev.id, text, thinking })
        for (const blk of v.content ?? []) {
          if (blk.type !== "tool_use") continue
          const t: ToolItem = {
            type: "tool",
            id: blk.id,
            name: blk.name,
            title: toolPreview(blk.name, blk.input),
            input: blk.input,
            done: false,
          }
          tools.set(blk.id, t)
          items.push(t)
        }
        if (v.stop_reason === "refusal") items.push({ type: "note", id: `${ev.id}:refusal`, text: "The model declined to answer.", tone: "error" })
        break
      }
      case "tool_result": {
        const t = tools.get(v.tool_use_id)
        if (!t) break
        t.output = stripTaint(v.content ?? "")
        t.isError = !!v.is_error
        t.done = true
        if (v.child) t.child = v.child
        break
      }
      case "artifact": {
        const meta = artifactMeta(v)
        if (meta) upsertArtifact(items, ev.id, meta)
        break
      }
      case "compaction":
        items.push({ type: "note", id: ev.id, text: "Earlier messages were summarized to free up context.", tone: "info" })
        break
      case "instructions":
        if (v.text) items.push({ type: "note", id: ev.id, text: v.text, tone: "info" })
        break
      case "agent_report":
        // the report is rendered, not flattened: a structured one is a JSON blob
        items.push({
          type: "report",
          id: ev.id,
          agent: String(v.agent ?? ""),
          status: String(v.status ?? ""),
          text: stripTaint(v.report ?? ""),
        })
        break
    }
  })
  if (inTurn) closeTurn("end")
  // A running turn has calls in flight: their results are still to come, so a
  // history read must not turn them into errors. Only a finished turn can say
  // that a call never got a result.
  if (!running) {
    for (const t of tools.values()) if (!t.done) Object.assign(t, { done: true, isError: true, output: "No result was recorded (interrupted)." })
  }
  return items
}

let seq = 0
const localId = (p: string) => `${p}:${++seq}`

function openAssistant(items: Item[]): AssistantItem {
  const last = items[items.length - 1]
  if (last?.type === "assistant" && last.open) return last
  const a: AssistantItem = { type: "assistant", id: localId("live"), text: "", thinking: "", open: true }
  items.push(a)
  return a
}

function closeAssistant(items: Item[]) {
  const last = items[items.length - 1]
  if (last?.type === "assistant" && last.open) last.open = false
}

function findTool(items: Item[], id: string): ToolItem | undefined {
  for (let i = items.length - 1; i >= 0; i--) {
    const it = items[i]
    if (it.type === "tool" && it.id === id) return it
  }
}

/** Applies an update for this session (or one of its sub-agents) to `items`. */
export function applyUpdate(items: Item[], sessionId: string, u: Update): void {
  if (u.session_id !== sessionId) {
    // a direct sub-agent's progress shows on the call that started it
    if (u.parent_session_id !== sessionId || !u.parent_tool_id) return
    const t = findTool(items, u.parent_tool_id)
    if (!t) return
    if (u.kind === "tool_call") t.activity = `${u.tool_name} ${u.text}`.trim()
    else if (u.kind === "agent_status") t.activity = u.text
    else if (u.kind === "agent_start") t.activity = "started"
    else if (u.kind === "agent_end") t.activity = u.text ? `finished (${u.text})` : "finished"
    return
  }
  switch (u.kind) {
    case "text":
      openAssistant(items).text += u.text
      break
    case "thinking":
      openAssistant(items).thinking += u.text
      break
    case "tool_call": {
      closeAssistant(items)
      let input: any = {}
      try {
        input = u.raw ? JSON.parse(u.raw) : {}
      } catch {}
      items.push({ type: "tool", id: u.tool_id || localId("tool"), name: u.tool_name, title: u.text, input, done: false })
      break
    }
    case "tool_result": {
      const t = findTool(items, u.tool_id)
      if (t) {
        t.output = stripTaint(u.text)
        t.isError = u.is_error
        t.done = true
      }
      break
    }
    case "agent_start": {
      // tool_id is the parent's agent call
      const t = findTool(items, u.tool_id)
      if (t) t.activity = "started"
      break
    }
    case "error":
      closeAssistant(items)
      items.push({ type: "note", id: localId("err"), text: u.text, tone: "error" })
      break
    case "notice":
      // permission requests are shown by the approvals panel
      if (u.tool_name === "artifact") break
      if (u.raw.includes('"permission_id"')) break
      closeAssistant(items)
      items.push({ type: "note", id: localId("note"), text: u.text, tone: u.is_error ? "error" : "info" })
      break
    case "artifact": {
      closeAssistant(items)
      const meta = artifactMeta(u.raw) ?? artifactMeta(u.text)
      if (meta) upsertArtifact(items, u.tool_id || localId("artifact"), meta)
      break
    }
    case "turn_end":
      closeAssistant(items)
      items.push({
        type: "turn",
        id: localId("turn"),
        stopReason: u.text,
        tokensIn: u.tokens_in,
        tokensOut: u.tokens_out,
        costUsd: u.cost_usd,
      })
      break
  }
}
