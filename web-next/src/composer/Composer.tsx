// The oi composer: textarea, trigger lists, attachments and the picker row.
// It drives the oi store directly so it can steer the running turn.

import { useLayoutEffect, useRef, useState } from "react"
import { ArrowUp, Square } from "lucide-react"
import { api, type Command } from "../oi/api"
import { cancelTurn, homeProject, queuePrompt, sendPrompt, startSession } from "../oi/actions"
import { useRunning } from "../oi/select"
import { setDraft, showBanner, useOi } from "../oi/store"
import { AttachmentStrip, MAX_IMAGES, isImageFile, readImage, type Attachment } from "./Attachments"
import { AttachButtons } from "./AttachButtons"
import { AgentPicker, EffortPicker, FastButton, ModelPicker } from "./Pickers"
import { ContextMeter } from "./ContextMeter"
import { Queue } from "./Queue"
import { Shells } from "./Shells"
import { Subagents } from "./Subagents"
import { CommandList, MentionList } from "./Triggers"
import { findMention, mentionFor, mentionInsert, type MentionItem } from "./mention"
import { HomeHero } from "./HomeHero"
import { HomeStarters } from "./Starters"
import { useComposerHeight } from "./useComposerHeight"
import { useTriggers } from "./useTriggers"
import "./chips.css"
import "./composer.css"

/** Phones and tablets: Enter inserts a newline, the button sends. */
const coarse = typeof matchMedia !== "undefined" && matchMedia("(pointer: coarse)").matches

/** The folder new mentions list: the open session's, else the home project. */
function liveCwd(): string {
  const s = useOi.getState()
  return s.current?.cwd || s.project || s.projects[0]?.path || s.defaultCwd
}

export function OiComposer() {
  const draft = useOi((s) => s.draft)
  const activeId = useOi((s) => s.current?.id ?? "")
  const currentCwd = useOi((s) => s.current?.cwd ?? "")
  const project = useOi((s) => {
    const p = s.project
    if (p && (p === s.defaultCwd || s.projects.some((x) => x.path === p))) return p
    return s.projects[0]?.path ?? s.defaultCwd
  })
  const home = useOi((s) => s.home)
  const commands = useOi((s) => s.commands)
  const cwd = currentCwd || project
  const running = useRunning(activeId)

  const [images, setImages] = useState<Attachment[]>([])
  const [uploading, setUploading] = useState<string[]>([])
  const [caret, setCaret] = useState(0)
  const caretRef = useRef(0)
  const rootRef = useRef<HTMLDivElement>(null)
  const taRef = useRef<HTMLTextAreaElement>(null)
  useComposerHeight(rootRef)
  const trig = useTriggers(draft, caret, cwd, home, commands)

  useLayoutEffect(() => {
    const el = taRef.current
    if (!el) return
    // Reset to 0 so scrollHeight reflects content, not the old height.
    el.style.height = "0px"
    el.style.height = `${Math.max(el.scrollHeight, 32)}px`
  }, [draft])

  const focusAt = (pos: number) => {
    requestAnimationFrame(() => {
      const el = taRef.current
      if (!el) return
      el.focus()
      el.setSelectionRange(pos, pos)
      caretRef.current = pos
      setCaret(pos)
    })
  }

  const syncCaret = () => {
    const el = taRef.current
    if (!el) return
    caretRef.current = el.selectionStart
    setCaret(el.selectionStart)
  }

  const replaceRange = (start: number, end: number, text: string) => {
    const value = useOi.getState().draft
    const a = Math.max(0, Math.min(start, value.length))
    const b = Math.max(a, Math.min(end, value.length))
    setDraft(value.slice(0, a) + text + value.slice(b))
    focusAt(a + text.length)
  }

  const pickSlash = (c: Command) => {
    const next = `/${c.name} `
    setDraft(next)
    focusAt(next.length)
  }

  const pickMention = (item: MentionItem, drill = false) => {
    const el = taRef.current
    const live = useOi.getState().draft
    const end = el && document.activeElement === el ? el.selectionStart : Math.min(caretRef.current, live.length)
    const liveToken = findMention(live, end)
    if (!liveToken) return
    const home = useOi.getState().home
    // Enter on a folder opens it so its files can be picked from the list.
    if (drill && item.dir) {
      const dir = mentionFor(item.value, liveCwd(), home) + "/"
      // An escaped space would break findMention, so a folder with spaces is inserted as a finished mention.
      if (!/[\s"]/.test(dir)) {
        replaceRange(liveToken.start, end, dir)
        return
      }
    }
    replaceRange(liveToken.start, end, mentionInsert(item, liveCwd(), home))
  }

  /** Puts `@path` at the caret; oi attaches the file when the message is sent. */
  const attachPath = (path: string) => {
    const el = taRef.current
    const state = useOi.getState()
    const value = state.draft
    const at = el && document.activeElement === el ? el.selectionStart : Math.min(caretRef.current, value.length)
    const before = value.slice(0, at)
    const after = value.slice(at)
    const mention = mentionFor(path, liveCwd(), state.home)
    const lead = before && !/\s$/.test(before) ? " " : ""
    const trail = after.startsWith(" ") ? "" : " "
    const next = before + lead + mention + trail + after
    setDraft(next)
    focusAt((before + lead + mention + trail).length)
  }

  const addImages = async (files: File[]) => {
    const read = await Promise.all(files.map(readImage))
    const ok = read.filter((x): x is Attachment => !!x)
    if (ok.length) setImages((prev) => [...prev, ...ok].slice(0, MAX_IMAGES))
  }

  const uploadFiles = async (files: File[]) => {
    for (const f of files) {
      setUploading((u) => [...u, f.name])
      try {
        const r = await api.upload(f)
        attachPath(r.path)
      } catch (e) {
        showBanner(`Could not upload ${f.name}: ${e instanceof Error ? e.message : e}`)
      } finally {
        setUploading((u) => {
          const i = u.indexOf(f.name)
          return i < 0 ? u : [...u.slice(0, i), ...u.slice(i + 1)]
        })
      }
    }
  }

  const dropFiles = (files: File[]) => {
    if (files.length === 0) return
    const imgs = files.filter(isImageFile)
    const rest = files.filter((f) => !imgs.includes(f))
    if (imgs.length) void addImages(imgs)
    if (rest.length) void uploadFiles(rest)
  }

  // A new session starts from text: startSession drops images without a prompt.
  const canSend = draft.trim().length > 0 || (!!activeId && images.length > 0)
  const imagesOnlyOnHome = !activeId && draft.trim().length === 0 && images.length > 0

  const clearComposer = () => {
    setDraft("")
    setImages([])
    caretRef.current = 0
    setCaret(0)
  }

  const send = () => {
    if (!canSend) return
    const text = draft.trim()
    const imgs = images.map(({ media_type, data }) => ({ media_type, data }))
    clearComposer()
    if (activeId) void sendPrompt(activeId, text, imgs)
    else void startSession(text, imgs, homeProject())
    if (!coarse) taRef.current?.focus()
  }

  const queue = () => {
    if (!canSend || !activeId) return
    const text = draft.trim()
    const imgs = images.map(({ media_type, data }) => ({ media_type, data }))
    clearComposer()
    void queuePrompt(activeId, text, imgs)
    if (!coarse) taRef.current?.focus()
  }

  const onKeyDown = (e: React.KeyboardEvent<HTMLTextAreaElement>) => {
    if ((e.nativeEvent as KeyboardEvent).isComposing || e.keyCode === 229) return
    if (e.key === "Escape") {
      if (trig.slashOpen) {
        e.preventDefault()
        trig.closeSlash()
      } else if (trig.mentionOpen) {
        e.preventDefault()
        trig.closeMention()
      }
      return
    }
    if (trig.trigger && !e.metaKey && !e.ctrlKey) {
      const slash = trig.trigger === "slash"
      const count = slash ? trig.slashItems.length : trig.mentionItems.length
      if (e.key === "ArrowDown") {
        e.preventDefault()
        if (slash) trig.setSlashIndex((trig.activeSlash + 1) % count)
        else trig.setMentionIndex((trig.activeMention + 1) % count)
        return
      }
      if (e.key === "ArrowUp") {
        e.preventDefault()
        if (slash) trig.setSlashIndex((trig.activeSlash - 1 + count) % count)
        else trig.setMentionIndex((trig.activeMention - 1 + count) % count)
        return
      }
      if ((e.key === "Enter" && !e.shiftKey) || e.key === "Tab") {
        e.preventDefault()
        if (slash) {
          const c = trig.slashItems[trig.activeSlash]
          if (c) pickSlash(c)
        } else {
          const it = trig.mentionItems[trig.activeMention]
          if (it) pickMention(it, e.key === "Enter")
        }
        return
      }
    }
    if (e.key !== "Enter") return
    if (e.metaKey || e.ctrlKey) {
      if (e.altKey || e.shiftKey) return
      e.preventDefault()
      if (running && activeId) queue()
      else send()
      return
    }
    if (e.shiftKey || e.altKey || coarse) return
    e.preventDefault()
    send()
  }

  const hint = coarse
    ? "Tap send to steer · / commands · @ files"
    : running
      ? "Enter steers · Ctrl+Enter queues · Shift+Enter for a new line"
      : "Enter to send · Shift+Enter for a new line · / commands · @ files"

  return (
    <>
      <HomeHero />
      <div className="oi-composer" ref={rootRef}>
      {trig.trigger === "slash" && (
        <CommandList
          items={trig.slashItems}
          active={trig.activeSlash}
          onActive={trig.setSlashIndex}
          onPick={pickSlash}
        />
      )}
      {trig.trigger === "mention" && (
        <MentionList
          items={trig.mentionItems}
          active={trig.activeMention}
          onActive={trig.setMentionIndex}
          onPick={pickMention}
        />
      )}
      <Shells />
      <Subagents />
      {activeId && <Queue sessionId={activeId} onFocusComposer={() => focusAt(useOi.getState().draft.length)} />}
      <div
        className="oi-composer__card"
        onDragOver={(e) => {
          if (e.dataTransfer?.types.includes("Files")) e.preventDefault()
        }}
        onDrop={(e) => {
          const files = [...(e.dataTransfer?.files ?? [])]
          if (files.length === 0) return
          e.preventDefault()
          dropFiles(files)
        }}
      >
        <AttachmentStrip
          images={images}
          uploading={uploading}
          onRemove={(i) => setImages((prev) => prev.filter((_, j) => j !== i))}
        />
        <div className="oi-composer__row">
          <textarea
            ref={taRef}
            className="oi-composer__input"
            aria-label="Message"
            aria-autocomplete="list"
            aria-expanded={trig.trigger !== null}
            aria-controls={trig.trigger ? "oi-composer-triggers" : undefined}
            aria-activedescendant={trig.trigger ? `oi-trigger-option-${trig.activeIndex}` : undefined}
            placeholder="Ask anything..."
            autoFocus={!coarse}
            rows={1}
            value={draft}
            onChange={(e) => {
              setDraft(e.target.value)
              syncCaret()
            }}
            onKeyDown={onKeyDown}
            onKeyUp={syncCaret}
            onClick={syncCaret}
            onSelect={syncCaret}
            onPaste={(e) => {
              const files = [...(e.clipboardData?.files ?? [])]
              if (files.length === 0) return
              e.preventDefault()
              dropFiles(files)
            }}
          />
          <div className="oi-composer__actions">
            <AttachButtons onImages={(files) => void addImages(files)} onUpload={(files) => void uploadFiles(files)} />
            {running && activeId && (
              <button
                type="button"
                className="oi-icon-button oi-stop-button"
                aria-label="Stop this turn"
                title="Stop this turn"
                onClick={() => void cancelTurn(activeId)}
              >
                <Square size={12} fill="currentColor" aria-hidden />
              </button>
            )}
            <button
              type="button"
              className="oi-send-button"
              aria-label={running ? "Steer this turn" : "Send"}
              title={
                imagesOnlyOnHome
                  ? "Type a message to start a session"
                  : running
                    ? "Steer this turn (read at its next step)"
                    : coarse
                      ? "Send"
                      : "Send (Enter)"
              }
              disabled={!canSend}
              onMouseDown={(e) => e.preventDefault()}
              onClick={send}
            >
              <ArrowUp size={17} aria-hidden />
            </button>
          </div>
        </div>
      </div>
      <div className="oi-composer__bar">
        <div className="oi-composer__pickers">
          <AgentPicker sessionId={activeId} />
          <ModelPicker sessionId={activeId} />
          <EffortPicker sessionId={activeId} />
          <FastButton sessionId={activeId} />
        </div>
        <ContextMeter sessionId={activeId} />
      </div>
        <p className="oi-composer__hint">{hint}</p>
      </div>
      {!activeId && (
        <HomeStarters
          onPick={(prompt) => {
            setDraft(prompt)
            focusAt(prompt.length)
          }}
        />
      )}
    </>
  )
}
