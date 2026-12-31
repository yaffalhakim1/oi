// OpenUI renders one placeholder assistant message per thread. The whole
// conversation comes from the store, so the placeholder prop is ignored.

import type { AssistantMessage } from "@openuidev/react-headless"
import { memo, useCallback, useEffect, useMemo, useRef, useState } from "react"
import { removeQueued, requeuePending, rewindTo } from "../oi/actions"
import { useShowTokenCounts, useShowTokenUsage } from "../oi/prefs"
import { setDraft, useOi } from "../oi/store"
import { useQueued } from "../oi/select"
import type { AssistantItem, Item, ReportItem, TurnItem, UserItem } from "../oi/timeline"
import { Markdown } from "./Markdown"
import { CopyButton } from "./CopyButton"
import { ImageThumb, imageDataUrl } from "./ImageThumb"
import { parseReportJson, Report } from "./Report"
import { RewindDialog } from "./RewindDialog"
import { ToolCall } from "./ToolCall"
import { ArtifactCard } from "../artifacts/ArtifactCard"
import { FileChips } from "../files/FileChips"
import { userFiles } from "../files/user-files"
import logoUrl from "../assets/oi-logo.svg"
import "./chat.css"

const NO_ITEMS: Item[] = []
const NEAR_BOTTOM_PX = 120
const fmt = new Intl.NumberFormat(undefined, { notation: "compact", maximumFractionDigits: 1 })

function scrollerOf(root: HTMLElement | null): HTMLElement | null {
  return (root?.closest(".openui-agent-thread-scroll-area") as HTMLElement | null) ?? null
}

function scrollToBottom(el: HTMLElement) {
  el.scrollTop = el.scrollHeight
}

function UserMessage({ item, onEdit }: { item: UserItem; onEdit: (item: UserItem) => void }) {
  const files = useMemo(
    () => (item.files?.length ? item.files : userFiles(undefined, item.text)),
    [item],
  )
  return (
    <div className="oi-user">
      <div className="oi-user__text">{item.text}</div>
      {item.images.length > 0 && (
        <div className="oi-user__images">
          {item.images.map((img, i) => (
            <ImageThumb
              key={i}
              src={imageDataUrl(img)}
              alt={`Attached image ${i + 1}`}
              className="oi-user__image"
            />
          ))}
        </div>
      )}
      <FileChips files={files} />
      <div className="oi-user__actions">
        <CopyButton text={item.text} label="Copy" ariaLabel="Copy message" />
        {!item.steer && item.parentId && (
          <button type="button" className="oi-text-btn" onClick={() => onEdit(item)}>
            Edit from here
          </button>
        )}
      </div>
    </div>
  )
}

function AssistantMessageView({ item }: { item: AssistantItem }) {
  const report = useMemo(() => parseReportJson(item.text), [item.text])
  // Some reasoning models emit empty JSON object lines in their thought text.
  const thinking = useMemo(
    () =>
      item.thinking
        .split("\n")
        .filter((line) => !/^\s*\{\s*\}\s*$/.test(line))
        .join("\n"),
    [item.thinking],
  )
  if (!item.thinking && !item.text) return null
  const streaming = !!item.open && !item.text

  return (
    <div className="oi-assistant">
      {thinking && (
        <details className="oi-thinking">
          <summary className="oi-thinking__head">
            <span className="oi-chev" aria-hidden="true">
              ›
            </span>
            <span className="oi-label">{streaming ? "Thinking…" : "Thought"}</span>
          </summary>
          <div className="oi-thinking__body">{thinking}</div>
        </details>
      )}
      {item.text &&
        (report !== null ? (
          <div className="oi-report">
            <Report text={item.text} />
          </div>
        ) : (
          <Markdown text={item.text} />
        ))}
      {item.text && (
        <div className="oi-assistant__actions">
          <CopyButton text={item.text} label="Copy" ariaLabel="Copy assistant message" />
        </div>
      )}
    </div>
  )
}

// The body has no sender or outcome, so name both above it.
function AgentReport({ item }: { item: ReportItem }) {
  const agent = item.agent || "agent"
  const status = item.status ? item.status.replace(/_/g, " ") : "finished"
  return (
    <section className="oi-report-item" aria-label="Sub-agent report">
      <p className="oi-note oi-report-item__head">{`Background agent ${agent} · ${status}`}</p>
      <div className="oi-report">
        <Report text={item.text} />
      </div>
    </section>
  )
}

function TurnFoot({ item, model, showUsage, showCounts }: { item: TurnItem; model: string; showUsage: boolean; showCounts: boolean }) {
  const reason =
    item.stopReason && item.stopReason !== "end_turn" && item.stopReason !== "tool_use"
      ? item.stopReason.replace(/_/g, " ")
      : ""
  const label = item.model || model
  const counts = showUsage && showCounts && !!(item.tokensIn || item.tokensOut)
  const cost = showUsage && !!item.costUsd
  if (!label && !counts && !cost && !reason) return null

  return (
    <div className="oi-turn">
      {label && <span className="oi-turn__model">{label}</span>}
      {reason && <span className="oi-turn__reason">{reason}</span>}
      {counts && item.tokensIn > 0 && <span>{fmt.format(item.tokensIn)} in</span>}
      {counts && item.tokensOut > 0 && <span>{fmt.format(item.tokensOut)} out</span>}
      {cost && item.costUsd !== undefined && <span>${item.costUsd.toFixed(4)}</span>}
    </div>
  )
}

// Memo keeps a long transcript cheap: while one message streams, immer keeps
// the other item objects identical, so only the live item re-renders.
const ItemView = memo(function ItemView({
  item,
  model,
  showUsage,
  showCounts,
  onEdit,
}: {
  item: Item
  model: string
  showUsage: boolean
  showCounts: boolean
  onEdit: (item: UserItem) => void
}) {
  switch (item.type) {
    case "user":
      return <UserMessage item={item} onEdit={onEdit} />
    case "assistant":
      return <AssistantMessageView item={item} />
    case "tool":
      return <ToolCall item={item} />
    case "note":
      return <p className={`oi-note${item.tone === "error" ? " oi-note--error" : ""}`}>{item.text}</p>
    case "report":
      return <AgentReport item={item} />
    case "artifact":
      return <ArtifactCard item={item} />
    case "switch":
      return (
        <div className="oi-switch" role="separator">
          <span>{item.text}</span>
        </div>
      )
    case "turn":
      return <TurnFoot item={item} model={model} showUsage={showUsage} showCounts={showCounts} />
  }
})

// Pending steers carry no stored file metadata yet, so parse mentions.
function PendingSteerFiles({ text }: { text: string }) {
  const files = useMemo(() => userFiles(undefined, text), [text])
  return <FileChips files={files} />
}

export function OiTimeline({ message, isStreaming }: { message: AssistantMessage; isStreaming?: boolean }) {
  void message
  void isStreaming
  const current = useOi((s) => s.current)
  const models = useOi((s) => s.models)
  const sessionId = current?.id ?? ""
  const running = useOi((s) => !!s.running[sessionId])
  const [showUsage] = useShowTokenUsage()
  const [showCounts] = useShowTokenCounts()
  const [editing, setEditing] = useState<UserItem | null>(null)
  const editingRef = useRef<UserItem | null>(null)
  const rootRef = useRef<HTMLDivElement>(null)
  const nearBottomRef = useRef(true)

  const items = current?.items ?? NO_ITEMS
  const queued = useQueued(sessionId)
  const pendingSteers = useMemo(() => queued.filter((q) => q.delivery === "steer"), [queued])
  const modelId = current?.lastModel ?? ""
  const modelName = modelId ? (models.find((m) => m.id === modelId)?.name ?? modelId) : ""

  // Resolve the scroller from the DOM on every use: OpenUI can replace the
  // scroll area without remounting this component.
  const scrollerNow = () => scrollerOf(rootRef.current)

  // Track whether the reader is at the end, so new tokens never yank them back.
  useEffect(() => {
    const scroller = scrollerNow()
    if (!scroller) return
    const onScroll = () => {
      nearBottomRef.current = scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight <= NEAR_BOTTOM_PX
    }
    onScroll()
    scroller.addEventListener("scroll", onScroll, { passive: true })
    return () => scroller.removeEventListener("scroll", onScroll)
  }, [])

  // Diagrams and images land after their item. Without this the view stops a
  // few lines short of the end while a turn streams.
  useEffect(() => {
    const scroller = scrollerNow()
    const content = rootRef.current
    if (!scroller || !content || typeof ResizeObserver === "undefined") return
    const observer = new ResizeObserver(() => {
      if (!nearBottomRef.current) return
      const el = scrollerNow()
      if (el) scrollToBottom(el)
    })
    observer.observe(content)
    return () => observer.disconnect()
  }, [])

  // A session switch starts at the end, whatever the previous scroll position.
  useEffect(() => {
    nearBottomRef.current = true
    const scroller = scrollerNow()
    if (!scroller) return
    const frame = requestAnimationFrame(() => scrollToBottom(scroller))
    return () => cancelAnimationFrame(frame)
  }, [sessionId])

  useEffect(() => {
    if (!nearBottomRef.current) return
    const scroller = scrollerNow()
    if (!scroller) return
    // The frame lets the new item lay out before the height is read.
    const frame = requestAnimationFrame(() => scrollToBottom(scroller))
    return () => cancelAnimationFrame(frame)
  }, [items, pendingSteers])

  const last = items[items.length - 1]
  const lastIsLive = !!last && ((last.type === "assistant" && !!last.open) || (last.type === "tool" && !last.done))
  const showWorking = running && !lastIsLive

  const openEdit = useCallback((item: UserItem) => {
    editingRef.current = item
    setEditing(item)
  }, [])

  return (
    <div
      ref={rootRef}
      className="oi-timeline"
      role="log"
      aria-label="Conversation"
      aria-busy={running ? "true" : "false"}
    >
      {!current ? null : (
        <>
          {current.loading && (
            <div className="oi-loading" role="status">
              <span className="oi-spinner" aria-hidden="true" />
              <span>Loading conversation…</span>
            </div>
          )}
          {current.error && <p className="oi-note oi-note--error">{current.error}</p>}
          {!current.loading && !current.error && items.length === 0 && (
            <p className="oi-note">Nothing here yet. Send the first message below.</p>
          )}
          {items.map((item) => (
            <ItemView
              key={item.id}
              item={item}
              model={modelName}
              showUsage={showUsage}
              showCounts={showCounts}
              onEdit={openEdit}
            />
          ))}
          {pendingSteers.map((q) => (
            <div key={q.id} className="oi-user oi-user--steer oi-user--pending" aria-label="Pending steer">
              <div className="oi-user__text">{q.text}</div>
              <PendingSteerFiles text={q.text} />
              {q.images.length > 0 && (
                <div className="oi-user__images">
                  {q.images.map((img, i) => (
                    <ImageThumb
                      key={i}
                      src={imageDataUrl(img)}
                      alt={`Attached image ${i + 1}`}
                      className="oi-user__image"
                    />
                  ))}
                </div>
              )}
              <div className="oi-user__meta">
                <span className="oi-label oi-user__pending">Pending</span>
              </div>
              <div className="oi-user__actions">
                <button type="button" className="oi-text-btn" onClick={() => void requeuePending(sessionId, q.id)}>
                  Queue
                </button>
                <button type="button" className="oi-text-btn" onClick={() => removeQueued(sessionId, q.id)}>
                  Cancel
                </button>
              </div>
            </div>
          ))}
          {showWorking && (
            <div className="oi-working" role="status" aria-live="polite">
              <img src={logoUrl} alt="" className="oi-working__logo" />
              <span>Thinking</span>
            </div>
          )}
        </>
      )}
      <RewindDialog
        open={!!editing}
        onOpenChange={(open) => {
          if (!open) setEditing(null)
        }}
        onConfirm={(files) => {
          const item = editingRef.current
          if (!item?.parentId || !sessionId) return
          void rewindTo(sessionId, item.parentId, files).then((ok) => {
            if (ok) setDraft(item.text)
          })
        }}
      />
    </div>
  )
}
