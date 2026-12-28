// User actions: prompts, queue, approvals, projects and history operations.

import { api, ApiError, type ImageInput } from "./api"
import { showError } from "./errors"
import { loadSession, refreshInbox, refreshSessions } from "./live"
import { openRoute, useOi, writeLocal, setDraft, type Queued } from "./store"
import { switchLabel, type Selection } from "./timeline"

export function chosenModel(sessionId: string): string {
  const s = useOi.getState()
  return s.modelChoice[sessionId] || (s.current?.id === sessionId ? s.current.lastModel : "") || s.defaultModel
}

export function chosenAgent(sessionId: string): string {
  return useOi.getState().agentChoice[sessionId] ?? ""
}

export function chooseAgent(sessionId: string, name: string) {
  useOi.setState((s) => {
    if (name) s.agentChoice[sessionId] = name
    else delete s.agentChoice[sessionId]
  })
}

export function chooseModel(sessionId: string, model: string) {
  useOi.setState((s) => {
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
  const s = useOi.getState()
  return s.effortChoice[sessionId] || s.defaultEffort
}

export function chooseEffort(sessionId: string, effort: string) {
  useOi.setState((s) => {
    s.effortChoice[sessionId] = effort
  })
}

export function chosenFast(sessionId: string): boolean {
  const s = useOi.getState()
  return s.fastChoice[sessionId] ?? s.defaultFast
}

export function chooseFast(sessionId: string, on: boolean) {
  useOi.setState((s) => {
    s.fastChoice[sessionId] = on
  })
}

function addQueued(sessionId: string, item: Queued) {
  useOi.setState((s) => {
    const list = s.queued[sessionId] ?? []
    const idx = list.findIndex((q) => q.id === item.id)
    if (idx >= 0) {
      list[idx] = { ...list[idx], ...item, images: item.images.length ? item.images : list[idx].images }
    } else {
      s.queued[sessionId] = [...list, item]
    }
  })
}

function dropQueued(sessionId: string, id: string) {
  useOi.setState((s) => {
    const list = (s.queued[sessionId] ?? []).filter((q) => q.id !== id)
    if (list.length) s.queued[sessionId] = list
    else delete s.queued[sessionId]
  })
}

/** Puts failed text back, unless the user already started another message. */
function restoreDraft(text: string) {
  if (!useOi.getState().draft.trim()) setDraft(text)
}

export async function sendPrompt(sessionId: string, text: string, images: ImageInput[] = []) {
  // A turn is running: the text steers it rather than waiting behind it.
  if (useOi.getState().running[sessionId]) return steerPrompt(sessionId, text, images)
  return startTurn(sessionId, text, images)
}

/** Starts a turn with the text, whatever else is running. */
async function startTurn(sessionId: string, text: string, images: ImageInput[]) {
  const st = useOi.getState()
  const model = st.modelChoice[sessionId]
  const effort = st.effortChoice[sessionId]
  const fast = st.fastChoice[sessionId]
  const agent = st.agentChoice[sessionId]
  const localId = `local:${Date.now()}`
  useOi.setState((s) => {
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
      items.push({ type: "user", id: localId, text, images, selection })
    }
  })
  try {
    const reply = await api.prompt(sessionId, text, { model, effort, fast, agent, images })
    if (reply.queued && reply.prompt_id) {
      // The server already had a turn running: this message waits in the queue.
      useOi.setState((s) => {
        s.running[sessionId] = true
        if (s.current?.id === sessionId) {
          const i = s.current.items.findIndex((x) => x.type === "user" && x.id === localId)
          if (i >= 0) s.current.items.splice(i, 1)
        }
      })
      addQueued(sessionId, { id: reply.prompt_id, text, images, delivery: "queue" })
      void refreshSessions()
    }
  } catch (e) {
    const busy = e instanceof ApiError && e.status === 409
    useOi.setState((s) => {
      if (!busy) delete s.running[sessionId]
      if (s.current?.id === sessionId) {
        const i = s.current.items.findIndex((x) => x.type === "user" && x.id === localId)
        if (i >= 0) s.current.items.splice(i, 1)
      }
    })
    restoreDraft(text)
    showError(busy ? new Error("A turn is already running in this session. Stop it or wait.") : e)
  }
}

/**
 * Queues the text on the server for the turn that runs. The server starts it
 * when that turn ends, and the inbox outlives a reload.
 */
export async function queuePrompt(sessionId: string, text: string, images: ImageInput[] = []) {
  const st = useOi.getState()
  try {
    const reply = await api.prompt(sessionId, text, {
      model: st.modelChoice[sessionId],
      effort: st.effortChoice[sessionId],
      fast: st.fastChoice[sessionId],
      agent: st.agentChoice[sessionId],
      images,
      delivery: "queue",
    })
    if (reply.queued && reply.prompt_id) {
      addQueued(sessionId, { id: reply.prompt_id, text, images, delivery: "queue" })
    } else if (reply.status === "running") {
      useOi.setState((s) => {
        s.running[sessionId] = true
      })
    }
  } catch (e) {
    restoreDraft(text)
    showError(e)
  }
}

/**
 * Adds the text to the turn that is running. While the turn runs, the server
 * keeps it in the inbox for the next step boundary; the web UI shows it as a
 * pending steer until the inbox delivers it back as a user message.
 */
export async function steerPrompt(sessionId: string, text: string, images: ImageInput[] = []) {
  try {
    const reply = await api.prompt(sessionId, text, { delivery: "steer", images })
    if (reply.steered && reply.prompt_id) {
      useOi.setState((s) => {
        s.running[sessionId] = true
      })
      addQueued(sessionId, { id: reply.prompt_id, text, images, delivery: "steer" })
    } else if (reply.queued && reply.prompt_id) {
      addQueued(sessionId, { id: reply.prompt_id, text, images, delivery: "queue" })
    } else if (reply.status === "running") {
      useOi.setState((s) => {
        s.running[sessionId] = true
      })
    }
  } catch (e) {
    restoreDraft(text)
    showError(e)
  }
}

export function queuedFor(sessionId: string) {
  return useOi.getState().queued[sessionId] ?? []
}

/** Cancels a queued prompt on the server and drops its row. */
async function takeQueued(sessionId: string, id: string) {
  const item = (useOi.getState().queued[sessionId] ?? []).find((q) => q.id === id) ?? null
  dropQueued(sessionId, id)
  try {
    await api.dequeue(sessionId, id)
    return item
  } catch (e) {
    if (e instanceof ApiError && e.status === 404) return null
    showError(e)
    if (item) addQueued(sessionId, item)
    return null
  }
}

export function removeQueued(sessionId: string, id: string) {
  void takeQueued(sessionId, id)
}

/** Turns a queued prompt into a pending steer; wakes a turn when the session is idle. */
export async function sendQueued(sessionId: string, id: string) {
  const item = (useOi.getState().queued[sessionId] ?? []).find((q) => q.id === id)
  if (!item) return
  const prev = item.delivery
  useOi.setState((s) => {
    const it = (s.queued[sessionId] ?? []).find((q) => q.id === id)
    if (it) it.delivery = "steer"
  })
  try {
    const reply = await api.steerQueued(sessionId, id)
    if (reply.status === "running" || !reply.pending) dropQueued(sessionId, id)
    else useOi.setState((s) => {
      s.running[sessionId] = true
    })
  } catch (e) {
    if (e instanceof ApiError && e.status === 404) {
      dropQueued(sessionId, id)
    } else {
      showError(e)
      useOi.setState((s) => {
        const it = (s.queued[sessionId] ?? []).find((q) => q.id === id)
        if (it) it.delivery = prev
      })
    }
  }
  void refreshInbox(sessionId)
}

/** Leaves a pending steer in the queue for the turn's end. */
export async function requeuePending(sessionId: string, id: string) {
  const item = (useOi.getState().queued[sessionId] ?? []).find((q) => q.id === id)
  if (!item) return
  useOi.setState((s) => {
    const it = (s.queued[sessionId] ?? []).find((q) => q.id === id)
    if (it) it.delivery = "queue"
  })
  try {
    await api.queuePending(sessionId, id)
  } catch (e) {
    if (e instanceof ApiError && e.status === 404) {
      dropQueued(sessionId, id)
    } else {
      showError(e)
      useOi.setState((s) => {
        const it = (s.queued[sessionId] ?? []).find((q) => q.id === id)
        if (it) it.delivery = "steer"
      })
    }
  }
  void refreshInbox(sessionId)
}

/** Takes a queued prompt back into the composer. */
export async function takeBackQueued(sessionId: string, id: string) {
  const item = await takeQueued(sessionId, id)
  if (item) setDraft(item.text)
}

/** The project the home page starts in: last picked, else most recent, else serve dir. */
export function homeProject(): string {
  const s = useOi.getState()
  const p = s.project
  if (p && (p === s.defaultCwd || s.projects.some((x) => x.path === p))) return p
  return s.projects[0]?.path ?? s.defaultCwd
}

export function chooseProject(path: string) {
  writeLocal("oi.project", path)
  useOi.setState({ project: path })
}

export interface AddProjectResult {
  ok: boolean
  /** Why the server refused the path, when it did. */
  error: string
}

/** Adds a directory as a project and makes it the home page's choice. */
export async function addProject(path: string): Promise<AddProjectResult> {
  try {
    const r = await api.addProject(path)
    chooseProject(r.path)
    await refreshSessions()
    return { ok: true, error: "" }
  } catch (e) {
    showError(e)
    return { ok: false, error: e instanceof Error ? e.message : String(e) }
  }
}

/** Hides a project from the sidebar; its sessions are kept. */
export async function removeProject(path: string) {
  try {
    await api.removeProject(path)
    await refreshSessions()
    if (useOi.getState().current?.cwd === path) openRoute("/")
  } catch (e) {
    showError(e)
  }
}

/** Opens the home page to start a session, in `project` when given. */
export function newSession(project?: string) {
  if (project) chooseProject(project)
  openRoute("/")
}

/** Opens a sub-agent's session. */
export function openSubagent(child: string) {
  if (!child) return
  openRoute(`/s/${encodeURIComponent(child)}`)
}

export async function startSession(text: string, images: ImageInput[], cwd = homeProject()) {
  try {
    const { id } = await api.createSession(cwd)
    const st = useOi.getState()
    if (st.modelChoice[""]) chooseModel(id, st.modelChoice[""])
    if (st.effortChoice[""]) chooseEffort(id, st.effortChoice[""])
    if (st.agentChoice[""]) chooseAgent(id, st.agentChoice[""])
    if (st.fastChoice[""] !== undefined) chooseFast(id, st.fastChoice[""])
    await loadSession(id)
    void refreshSessions()
    openRoute(`/s/${encodeURIComponent(id)}`)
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
    if (!(e instanceof ApiError && e.status === 409)) showError(e)
    useOi.setState((s) => {
      delete s.running[sessionId]
    })
  }
  void refreshInbox(sessionId)
}

export async function answerPermission(id: string, decision: "allow" | "always" | "reject") {
  useOi.setState((s) => {
    s.permissions = s.permissions.filter((p) => p.id !== id)
  })
  try {
    await api.answer(id, decision)
  } catch (e) {
    if (!(e instanceof ApiError && e.status === 404)) showError(e)
  }
}

/** Sends the answers (one list per question) and clears the request. */
export async function answerQuestion(id: string, answers: string[][]) {
  useOi.setState((s) => {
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
  useOi.setState((s) => {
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

