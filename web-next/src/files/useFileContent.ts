// Loads the open file and reloads it when the server reports a change.
// Probing with the last ETag makes a reload after saving cost one request.

import { useEffect, useState } from "react"
import { fileWatchUrl, probeFile, type FileProbe } from "./api"
import { loadPreview, type PreviewData } from "./preview"
import { fileTarget } from "./target"
import type { OpenFile } from "./viewer-state"

export type FilePhase =
  | { status: "idle" }
  | { status: "loading" }
  | { status: "error"; message: string }
  | { status: "ready"; probe: FileProbe; preview: PreviewData }

const IDLE: FilePhase = { status: "idle" }
const NO_FOLDER = "This path has no folder on the server."

function isAbort(error: unknown): boolean {
  return error instanceof DOMException && error.name === "AbortError"
}

export function useFileContent(view: OpenFile | null, reloadKey: number): FilePhase {
  const key = view ? `${view.sessionId}:${view.cwd}:${view.ref.path}:${view.ref.line ?? 0}` : ""
  const [stored, setStored] = useState<{ key: string; phase: FilePhase }>({ key: "", phase: IDLE })

  useEffect(() => {
    if (!view) {
      setStored({ key: "", phase: IDLE })
      return
    }
    const target = fileTarget(view.ref.path, view.cwd, view.home)
    if (!target) {
      setStored({ key, phase: { status: "error", message: NO_FOLDER } })
      return
    }
    let cancelled = false
    let seq = 0
    let etag = ""
    const controller = new AbortController()
    const commit = (phase: FilePhase) => {
      if (!cancelled) setStored({ key, phase })
    }
    const run = async (previousEtag: string) => {
      const mine = ++seq
      try {
        const probe = await probeFile(target, { signal: controller.signal, etag: previousEtag || undefined })
        if (cancelled || mine !== seq) return
        if (probe.notModified) return
        const preview = await loadPreview(target, view.ref, probe, controller.signal)
        if (cancelled || mine !== seq) return
        etag = probe.etag
        commit({ status: "ready", probe, preview })
      } catch (error) {
        if (cancelled || mine !== seq || isAbort(error)) return
        const message = error instanceof Error ? error.message : String(error)
        commit({ status: "error", message })
      }
    }
    commit({ status: "loading" })
    void run("")
    const source = new EventSource(fileWatchUrl(target))
    let timer: number | undefined
    source.onmessage = (event) => {
      let kind = ""
      try {
        kind = JSON.parse(event.data)?.type ?? ""
      } catch {
        return
      }
      if (kind !== "fs.changed") return
      window.clearTimeout(timer)
      timer = window.setTimeout(() => void run(etag), 180)
    }
    return () => {
      cancelled = true
      controller.abort()
      source.close()
      window.clearTimeout(timer)
    }
  }, [view, reloadKey, key])

  if (!view) return IDLE
  if (stored.key !== key) return { status: "loading" }
  return stored.phase
}
