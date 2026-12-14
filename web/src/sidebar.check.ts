// Checks the sidebar's grouping rule: projects keep their order, and every other
// session directory becomes its own group after them. A session with no group is
// a session the finder can list but the sidebar cannot reveal.
// Run: bun run --cwd web check:sidebar

import type { Project, SessionInfo } from "./api"
import { folderName, sessionGroups } from "./sidebar-groups"

let failed = 0

function check(label: string, got: unknown, want: unknown): void {
  const ok = JSON.stringify(got) === JSON.stringify(want)
  if (!ok) failed++
  console.log(`${ok ? "ok  " : "FAIL"} ${label}: ${JSON.stringify(got)}${ok ? "" : ` (want ${JSON.stringify(want)})`}`)
}

const session = (id: string, cwd: string, created_ns = 1): SessionInfo => ({
  id,
  title: id,
  cwd,
  head: "",
  events: 0,
  created_ns,
  running: false,
})
const project = (path: string, name: string): Project => ({ path, name, sessions: 0, last_ns: 0 })

const projects = [project("Y:/Learn/Zig/oi", "oi"), project("Y:/Learn/Zig/site", "site")]
const groups = sessionGroups(
  [
    session("a1", "Y:/Learn/Zig/oi", 5),
    session("b1", "Y:/Learn/Zig/site", 4),
    session("n2", "Y:/Learn/Zig/scratch/deep/notes", 30),
    session("n1", "Y:/Learn/Zig/scratch/deep/notes", 20),
    session("t1", "Y:/Learn/Zig/other/tmp", 10),
  ],
  projects,
)

console.log("— a registered project keeps its place —")
check("group order", groups.map((g) => g.path), [
  "Y:/Learn/Zig/oi",
  "Y:/Learn/Zig/site",
  "Y:/Learn/Zig/scratch/deep/notes",
  "Y:/Learn/Zig/other/tmp",
])
check("a project keeps its folder name", groups[0].name, "oi")
check("a project is registered", groups.map((g) => g.registered), [true, true, false, false])

console.log("— an unregistered directory still gets a home —")
check("named by its last segment", groups[2].name, "notes")
check("its sessions are attached", groups[2].sessions.map((s) => s.id), ["n2", "n1"])
check("newest directory first, then the path", groups.slice(2).map((g) => g.name), ["notes", "tmp"])

console.log("— an empty project still shows, so it can be filled —")
const empty = sessionGroups([], projects)
check("both projects, no extras", empty.map((g) => [g.path, g.sessions.length]), [
  ["Y:/Learn/Zig/oi", 0],
  ["Y:/Learn/Zig/site", 0],
])

console.log("— a project without a name falls back to its last segment —")
check("folderName", folderName("Y:/Learn/Zig/oi/"), "oi")
check("folderName on Windows separators", folderName("Y:\\Learn\\Zig\\oi"), "oi")
check("an unnamed project", sessionGroups([session("x", "Y:/x/project")], [project("Y:/x/project", "")])[0].name, "project")

console.log("— the chosen session's cwd finds its group —")
const target = sessionGroups([session("n1", "Y:/Learn/Zig/scratch/deep/notes")], projects).find((g) =>
  g.sessions.some((s) => s.id === "n1"),
)
check("reveal target group", target?.path, "Y:/Learn/Zig/scratch/deep/notes")

if (failed > 0) {
  console.log(`\n${failed} check(s) failed`)
  process.exitCode = 1
} else console.log("\nall checks passed")
