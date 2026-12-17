// Approval and question requests: the ones announced before this page
// connected, and the parsers the live stream shares.

import { api, type Update } from "./api"
import { useOi, type Permission, type QuestionRequest } from "./store"

/** Approval requests announced before this page connected. */
export async function refreshPermissions() {
  try {
    const list = (await api.permissions()).map(parsePermission).filter((p): p is Permission => !!p)
    useOi.setState((s) => {
      s.permissions = list
    })
  } catch {
    // The approval panel is best effort: the stream also carries new requests.
  }
}

/** Questions announced before this page connected. */
export async function refreshQuestions() {
  try {
    const list = (await api.questions()).map(parseQuestion).filter((q): q is QuestionRequest => !!q)
    useOi.setState((s) => {
      s.questions = list
    })
  } catch {
    // Same as approvals: the stream carries new questions.
  }
}

export function parsePermission(u: Update): Permission | null {
  let raw: any
  try {
    raw = JSON.parse(u.raw)
  } catch {
    return null
  }
  if (!raw?.permission_id) return null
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

export function parseQuestion(u: Update): QuestionRequest | null {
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
