import { useEffect, useRef, useState } from "react"
import { IconButton } from "@openuidev/react-ui"
import { Check, Copy, Download, PanelRight, RefreshCw } from "lucide-react"
import { downloadCheckpoint, homeProject } from "../oi/actions"
import { loadSession, refreshBranch } from "../oi/live"
import { routeSession, useOi } from "../oi/store"
import { toggleArtifacts } from "../artifacts/useArtifacts"
import "./header.css"

export function OiThreadHeader() {
  const pathname = useOi((s) => s.pathname)
  const current = useOi((s) => s.current)
  const homeCwd = useOi(() => homeProject())

  const sessionId = routeSession(pathname)
  const cur = current && current.id === sessionId ? current : null
  const running = useOi((s) => (sessionId ? !!s.running[sessionId] : false))
  const waiting = useOi((s) => (sessionId ? s.permissions.some((p) => p.rootId === sessionId) : false))
  // A session route before its load finishes has no cwd yet; the home route uses the home project.
  const cwd = cur?.cwd || (sessionId ? "" : homeCwd)
  const branch = useOi((s) => (cwd ? (s.branches[cwd] ?? "") : ""))
  const loading = !!cur?.loading

  // A failed lookup writes nothing, so a retry only follows a real cwd change.
  useEffect(() => {
    if (cwd) void refreshBranch(cwd)
  }, [cwd])

  const title = cur ? cur.title || (cur.loading ? "" : "Untitled") : sessionId ? "" : "New session"

  return (
    <div className="oi-thread-head">
      <h1 className="oi-thread-head__title" title={title}>
        {title}
      </h1>
      {waiting ? (
        <span className="oi-status-chip oi-status-chip--wait">
          <span className="oi-status-chip__icon" aria-hidden="true" />
          Needs approval
        </span>
      ) : running ? (
        <span className="oi-status-chip oi-status-chip--busy" role="status">
          <span className="oi-spinner oi-status-chip__spinner" aria-hidden="true" />
          Working
        </span>
      ) : null}
      <div className="oi-thread-head__meta">
        {cwd && (
          <span className="oi-thread-head__cwd" title={cwd}>
            {cwd}
          </span>
        )}
        {branch && (
          <span className="oi-thread-head__branch" title={`On branch ${branch}`}>
            {branch}
          </span>
        )}
      </div>
      {cur && sessionId && (
        <div className="oi-thread-actions">
          <IconButton
            variant="tertiary"
            size="small"
            shape="circle"
            icon={<PanelRight size="1em" aria-hidden="true" />}
            onClick={() => toggleArtifacts()}
            aria-label="Artifacts"
            title="Artifacts"
          />
          <IconButton
            variant="tertiary"
            size="small"
            shape="circle"
            icon={<RefreshCw size="1em" className={loading ? "oi-spin" : undefined} aria-hidden="true" />}
            onClick={() => void loadSession(sessionId)}
            aria-label="Reload session"
            title="Reload session"
          />
          <IconButton
            variant="tertiary"
            size="small"
            shape="circle"
            icon={<Download size="1em" aria-hidden="true" />}
            onClick={() => void downloadCheckpoint(sessionId)}
            aria-label="Export checkpoint"
            title="Export checkpoint"
          />
          <CopyIdButton id={sessionId} />
        </div>
      )}
    </div>
  )
}

function CopyIdButton({ id }: { id: string }) {
  const [copied, setCopied] = useState(false)
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null)

  useEffect(
    () => () => {
      if (timer.current) clearTimeout(timer.current)
    },
    [],
  )

  const copy = async () => {
    try {
      if (!navigator.clipboard) return
      await navigator.clipboard.writeText(id)
      setCopied(true)
      if (timer.current) clearTimeout(timer.current)
      timer.current = setTimeout(() => setCopied(false), 1200)
    } catch {
      // The clipboard can be blocked: the id is still in the address bar.
    }
  }

  const label = copied ? "Copied" : "Copy session id"
  return (
    <IconButton
      variant="tertiary"
      size="small"
      shape="circle"
      icon={
        copied ? <Check size="1em" aria-hidden="true" /> : <Copy size="1em" aria-hidden="true" />
      }
      onClick={() => void copy()}
      aria-label={label}
      title={label}
    />
  )
}
