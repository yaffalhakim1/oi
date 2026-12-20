// How the sidebar groups sessions. Project mode keeps registered projects and
// puts every other cwd under its own folder. Updated mode buckets sessions by
// their last activity time. Both modes put the most recently updated first.

import type { Project, SessionInfo } from "./api"

export type GroupMode = "project" | "updated"

export interface SessionGroup {
  /** The cwd every session in the group shares, or the time bucket key. */
  path: string
  /** A project's folder name, the last segment of a directory, or a time label. */
  name: string
  /** Whether the server lists this directory as a project. */
  registered: boolean
  /** Which mode produced the group. */
  kind: GroupMode
  sessions: SessionInfo[]
}

/** The time a session last changed; older servers only send created_ns. */
function updatedAt(session: SessionInfo): number {
  return (session.updated_ns ?? session.created_ns) / 1e6
}

/** The last segment of a path, for naming a folder: "C:\\a\\b" -> "b". */
export function folderName(path: string): string {
  return path.split(/[\\/]/).filter(Boolean).pop() ?? path
}

function newest(sessions: SessionInfo[]): number {
  return sessions.reduce((latest, s) => Math.max(latest, updatedAt(s)), 0)
}

function recentFirst(sessions: SessionInfo[]): SessionInfo[] {
  return [...sessions].sort((a, b) => updatedAt(b) - updatedAt(a) || a.id.localeCompare(b.id))
}

function projectGroups(sessions: SessionInfo[], projects: Project[]): SessionGroup[] {
  const byCwd = new Map<string, SessionInfo[]>()
  for (const s of sessions) {
    const list = byCwd.get(s.cwd)
    if (list) list.push(s)
    else byCwd.set(s.cwd, [s])
  }
  const groups: SessionGroup[] = projects.map((p) => ({
    path: p.path,
    name: p.name || folderName(p.path),
    registered: true,
    kind: "project",
    sessions: recentFirst(byCwd.get(p.path) ?? []),
  }))
  const known = new Set(projects.map((p) => p.path))
  for (const cwd of byCwd.keys()) {
    if (known.has(cwd)) continue
    groups.push({ path: cwd, name: folderName(cwd), registered: false, kind: "project", sessions: recentFirst(byCwd.get(cwd)!) })
  }
  // The project used last comes first; empty projects keep server order at the end.
  groups.sort((a, b) => newest(b.sessions) - newest(a.sessions))
  return groups
}

const DAY_MS = 24 * 60 * 60 * 1000

const BUCKETS: { key: string; name: string; before: number }[] = [
  { key: "week", name: "Previous 7 days", before: 7 },
  { key: "month", name: "Previous 30 days", before: 30 },
]

function timeGroups(sessions: SessionInfo[]): SessionGroup[] {
  const now = new Date()
  const midnight = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime()
  const dayStart = (daysAgo: number) => new Date(midnight - daysAgo * DAY_MS).getTime()
  const bounds: { key: string; name: string; min: number }[] = [
    { key: "today", name: "Today", min: dayStart(0) },
    { key: "yesterday", name: "Yesterday", min: dayStart(1) },
    ...BUCKETS.map((b) => ({ key: b.key, name: b.name, min: dayStart(b.before) })),
    { key: "older", name: "Older", min: 0 },
  ]
  const lists = new Map<string, SessionInfo[]>(bounds.map((b) => [b.key, []]))
  for (const s of recentFirst(sessions)) {
    const at = updatedAt(s)
    const bucket = bounds.find((b) => at >= b.min) ?? bounds[bounds.length - 1]
    lists.get(bucket.key)!.push(s)
  }
  return bounds
    .filter((b) => lists.get(b.key)!.length > 0)
    .map((b) => ({
      path: `updated:${b.key}`,
      name: b.name,
      registered: false,
      kind: "updated" as const,
      sessions: lists.get(b.key)!,
    }))
}

export function sessionGroups(
  sessions: SessionInfo[],
  projects: Project[],
  mode: GroupMode = "project",
): SessionGroup[] {
  return mode === "updated" ? timeGroups(sessions) : projectGroups(sessions, projects)
}
