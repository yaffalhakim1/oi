// Splits a written path into the `cwd` and `path` values one `/v1/fs/read`
// request uses. The server never reads outside the folder it is given, so a
// path outside the session folder starts its own location at the file's parent.

import type { FileTarget } from "./reference"

// Callers name the result type from this module, next to the function.
export type { FileTarget }

const WINDOWS_ABSOLUTE = /^[A-Za-z]:[\\/]/

/**
 * Turns a written path into the location and relative path one read uses.
 * `home` is the server's home folder when the caller knows it; a `~/` path
 * falls back to the home folder guessed from the session folder.
 */
export function fileTarget(rawPath: string, sessionCwd: string, home?: string): FileTarget | null {
  const raw = normalizeSeparators(rawPath.trim())
  if (raw === "" || raw === "~") return null
  const dir = sessionCwd.trim() !== "" ? normalizeSeparators(sessionCwd) : null
  if (isWindowsAbsolute(raw) || (dir !== null && isWindowsAbsolute(dir))) {
    return windowsTarget(raw, sessionCwd, dir, home)
  }
  return posixTarget(raw, dir, home)
}

function posixTarget(raw: string, dir: string | null, home: string | undefined): FileTarget | null {
  let input = raw
  if (input.startsWith("~/")) {
    const resolved = posixHome(home, dir)
    if (!resolved) return null
    input = resolved + input.slice(1)
  }
  if (!input.startsWith("/")) {
    if (!dir || !dir.startsWith("/")) return null
    input = `${dir.replace(/\/+$/, "")}/${input}`
  }
  const absolute = normalizeAbsolute(input)
  if (!absolute || absolute === "/") return null
  const base = dir ? normalizeAbsolute(dir) : null
  if (base && base !== "/" && absolute.startsWith(`${base}/`)) {
    return { cwd: base, path: absolute.slice(base.length + 1), name: leafOf(absolute) }
  }
  const slash = absolute.lastIndexOf("/")
  const parent = slash <= 0 ? "/" : absolute.slice(0, slash)
  const leaf = absolute.slice(slash + 1)
  if (leaf === "") return null
  return { cwd: parent, path: leaf, name: leaf }
}

function windowsTarget(
  raw: string,
  directory: string,
  dir: string | null,
  home: string | undefined,
): FileTarget | null {
  const base = dir ? normalizeWindows(dir) : null
  let input = raw
  if (input.startsWith("~/")) {
    const resolved = windowsHome(home, dir)
    if (!resolved) return null
    input = resolved + input.slice(1)
  } else if (input.startsWith("/") && base) {
    // "/tmp/a.log" on a Windows session sits on the session's drive.
    input = base.slice(0, 2) + input
  }
  if (!isWindowsAbsolute(input)) {
    if (!base) return null
    input = `${base}/${input}`
  }
  const absolute = normalizeWindows(input)
  if (!absolute) return null
  const leaf = afterLastSlash(absolute)
  if (leaf === "") return null
  if (base) {
    const prefix = base.endsWith("/") ? base : `${base}/`
    if (absolute.toLowerCase().startsWith(prefix.toLowerCase())) {
      return { cwd: directory, path: absolute.slice(prefix.length), name: leaf }
    }
  }
  const cut = absolute.lastIndexOf("/")
  let parent = cut < 0 ? "" : absolute.slice(0, cut)
  if (parent.length === 2 && parent[1] === ":") parent += "/"
  return { cwd: parent, path: leaf, name: leaf }
}

/** The home folder for a `~/` path: the caller's when usable, else a guess. */
function posixHome(explicit: string | undefined, dir: string | null): string | null {
  const given = explicit ? normalizeSeparators(explicit) : ""
  if (given.startsWith("/")) return given
  return guessHome(dir)
}

function windowsHome(explicit: string | undefined, dir: string | null): string | null {
  const given = explicit ? normalizeSeparators(explicit) : ""
  const normalized = given ? normalizeWindows(given) : null
  if (normalized) return normalized
  return guessWindowsHome(dir)
}

/** `/home/me/project` -> `/home/me`, `/Users/kit/app` -> `/Users/kit`. */
function guessHome(dir: string | null): string | null {
  if (!dir) return null
  const parts = dir.split("/").filter((part) => part !== "")
  if (parts.length < 2 || (parts[0] !== "Users" && parts[0] !== "home")) return null
  return `/${parts[0]}/${parts[1]}`
}

function guessWindowsHome(dir: string | null): string | null {
  if (!dir) return null
  const normalized = normalizeWindows(dir)
  if (!normalized) return null
  const parts = normalized.split("/").filter((part) => part !== "")
  if (parts.length < 3 || parts[1].toLowerCase() !== "users") return null
  return `${parts[0]}/${parts[1]}/${parts[2]}`
}

function normalizeSeparators(raw: string): string {
  return raw.replace(/\\/g, "/")
}

function isWindowsAbsolute(path: string): boolean {
  return WINDOWS_ABSOLUTE.test(path)
}

/** Collapses `.` and `..` for an absolute POSIX path. */
function normalizeAbsolute(path: string): string | null {
  if (!path.startsWith("/")) return null
  const stack: string[] = []
  for (const part of path.split("/")) {
    if (part === "" || part === ".") continue
    if (part === "..") stack.pop()
    else stack.push(part)
  }
  return `/${stack.join("/")}`
}

/** `C:/Users/kit/../x` -> `C:/Users/x`: forward slashes and an upper-case drive. */
function normalizeWindows(path: string): string | null {
  const slashed = normalizeSeparators(path)
  if (!isWindowsAbsolute(slashed)) return null
  const drive = slashed.slice(0, 2).toUpperCase()
  const rest = normalizeAbsolute(slashed.slice(2))
  if (!rest) return null
  return drive + rest
}

function leafOf(path: string): string {
  const trimmed = path.replace(/\/+$/, "")
  const leaf = afterLastSlash(trimmed)
  return leaf || path
}

function afterLastSlash(path: string): string {
  const at = path.lastIndexOf("/")
  return at < 0 ? path : path.slice(at + 1)
}
