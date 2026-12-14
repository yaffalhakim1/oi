// How the sidebar groups sessions. A registered project keeps its order and its
// folder name. A session whose cwd is not a registered project still needs a
// home, or choosing it in Find session reveals no row: every other cwd becomes
// its own group, after the registered ones.

import type { Project, SessionInfo } from "./api"

export interface SessionGroup {
  /** The cwd every session in the group shares. */
  path: string
  /** A project's folder name, or the last segment of a directory. */
  name: string
  /** Whether the server lists this directory as a project. */
  registered: boolean
  sessions: SessionInfo[]
}

/** The last segment of a path, for naming a folder: "C:\\a\\b" -> "b". */
export function folderName(path: string): string {
  return path.split(/[\\/]/).filter(Boolean).pop() ?? path
}

function newest(sessions: SessionInfo[]): number {
  return sessions.reduce((latest, s) => Math.max(latest, s.created_ns), 0)
}

export function sessionGroups(sessions: SessionInfo[], projects: Project[]): SessionGroup[] {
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
    sessions: byCwd.get(p.path) ?? [],
  }))
  const known = new Set(projects.map((p) => p.path))
  const extra = [...byCwd.keys()].filter((cwd) => !known.has(cwd))
  // newest first, like the project list; the path keeps ties stable across reloads
  extra.sort((a, b) => newest(byCwd.get(b)!) - newest(byCwd.get(a)!) || a.localeCompare(b))
  for (const cwd of extra) groups.push({ path: cwd, name: folderName(cwd), registered: false, sessions: byCwd.get(cwd)! })
  return groups
}
