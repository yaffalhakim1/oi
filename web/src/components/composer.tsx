import { Textarea } from "@ui-sdk/solid/textarea"
import {
  createTriggerMenuController,
  TriggerMenu,
  TriggerMenuContent,
  TriggerMenuEmpty,
  TriggerMenuInput,
  TriggerMenuItem,
  TriggerMenuList,
  TriggerMenuStatus,
  type TriggerMenuDataItem,
} from "@ui-sdk/solid/trigger-menu"
import { createMemo, createSignal, For, Show } from "solid-js"
import type { ImageInput } from "../api"
import { draft, queuePrompt, queuedFor, removeQueued, setDraft, showBanner, state, type Queued } from "../state"
import { Menu, MenuContent, MenuItem, MenuTrigger } from "@ui-sdk/solid/menu"
import { api } from "../api"
import { CloseIcon, FolderIcon, PlusIcon, SendIcon, StopIcon, UploadIcon } from "./icons"
import { openFilePicker } from "./path-picker"
import { MentionRows, mentionFor, mentionTrigger } from "./mention-picker"
import { AgentPicker } from "./agent-picker"
import { ModelPicker } from "./model-picker"

interface Attachment extends ImageInput {
  url: string
}

const IMAGE_TYPES = ["image/png", "image/jpeg", "image/gif", "image/webp"]
const MAX_IMAGE = 5 * 1024 * 1024

/** Phones and tablets: Enter inserts a newline, the button sends. */
const coarse_pointer = typeof matchMedia !== "undefined" && matchMedia("(pointer: coarse)").matches

function readImage(file: File): Promise<Attachment | null> {
  if (!IMAGE_TYPES.includes(file.type) || file.size > MAX_IMAGE) return Promise.resolve(null)
  return new Promise((resolve) => {
    const r = new FileReader()
    r.onload = () => {
      const url = String(r.result)
      resolve({ media_type: file.type, data: url.slice(url.indexOf(",") + 1), url })
    }
    r.onerror = () => resolve(null)
    r.readAsDataURL(file)
  })
}

/**
 * The composer: one card holding the field and its actions. Send sits at the
 * card's bottom right and only takes color once there is something to send.
 */
export function Composer(props: {
  sessionId: string
  /** The project: attached files are named relative to it. */
  cwd: string
  running: boolean
  placeholder?: string
  onSend: (text: string, images: ImageInput[]) => void
  onStop?: () => void
}) {
  const [images, setImages] = createSignal<Attachment[]>([])
  let box: HTMLDivElement | undefined
  let fileInput: HTMLInputElement | undefined
  // files on their way to oi's machine
  const [uploading, setUploading] = createSignal<string[]>([])
  const menu = createTriggerMenuController()

  const field = () => box?.querySelector<HTMLTextAreaElement>("textarea")

  /** Moves the caret once the field holds the new value. */
  const careAt = (at: number) => {
    requestAnimationFrame(() => {
      const el = field()
      if (!el) return
      el.focus()
      el.setSelectionRange(at, at)
    })
  }

  /** Writes `text` at the caret, keeping the rest of the draft. */
  const typeAt = (text: string) => {
    const value = draft()
    const el = field()
    const at = el && document.activeElement === el ? el.selectionStart : value.length
    setDraft(value.slice(0, at) + text + value.slice(at))
    careAt(at + text.length)
  }

  /** Uploads files from this device, then mentions each by its path on oi's machine. */
  const uploadFiles = async (files: File[]) => {
    for (const f of files) {
      setUploading((u) => [...u, f.name])
      try {
        const r = await api.upload(f)
        attach(r.path)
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

  /** Puts `@path` at the caret (oi attaches the file when the message is sent). */
  const attach = (path: string) => {
    const text = draft()
    const ta = field()
    const at = ta && document.activeElement === ta ? ta.selectionStart : text.length
    const before = text.slice(0, at)
    const after = text.slice(at)
    const mention = mentionFor(path, props.cwd, state.home)
    const lead = before && !/\s$/.test(before) ? " " : ""
    const trail = after.startsWith(" ") ? "" : " "
    setDraft(before + lead + mention + trail + after)
    careAt((before + lead + mention + trail).length)
  }

  const commands = createMemo<TriggerMenuDataItem[]>(() =>
    state.commands.map((c) => ({ value: c.name, label: c.name })),
  )
  const mentions = mentionTrigger({ cwd: () => props.cwd, home: () => state.home })

  const canSend = () => draft().trim().length > 0 || images().length > 0

  const send = () => {
    if (!canSend()) return
    const text = draft().trim()
    const imgs = images().map(({ media_type, data }) => ({ media_type, data }))
    setDraft("")
    setImages([])
    // A running turn queues by default: the text is added when that turn ends.
    // Nothing typed is lost, and nothing reaches the model by accident.
    if (props.running) queuePrompt(props.sessionId, text, imgs)
    else props.onSend(text, imgs)
  }

  /** Ctrl+Enter (or Cmd+Enter) while a turn runs: put it into that turn now. */
  const steer = () => {
    if (!props.running || !canSend()) return
    const text = draft().trim()
    const imgs = images().map(({ media_type, data }) => ({ media_type, data }))
    setDraft("")
    setImages([])
    props.onSend(text, imgs)
  }

  /** A queued message sent before the turn ends: it steers that turn. */
  const sendQueued = (q: Queued) => {
    removeQueued(props.sessionId, q.id)
    props.onSend(q.text, q.images)
  }

  /**
   * Types a trigger at the caret so its list opens. A command starts a message,
   * so it is refused over a draft rather than replacing it.
   */
  const open = (char: "/" | "@") => {
    const el = field()
    el?.focus()
    if (char === "/" && draft().trim() && !draft().startsWith("/")) {
      showBanner("Commands start a message: send or clear this draft first.")
      return
    }
    if (char === "/") el?.setSelectionRange(0, 0)
    void menu.open({ trigger: char })
  }

  const addFiles = async (files: Iterable<File>) => {
    const read = await Promise.all([...files].map(readImage))
    const ok = read.filter((x): x is Attachment => !!x)
    if (ok.length) setImages((prev) => [...prev, ...ok].slice(0, 8))
  }

  return (
    <div class="composer">
      <Show when={queuedFor(props.sessionId).length}>
        <div class="queue" aria-label="Queued messages">
          <For each={queuedFor(props.sessionId)}>
            {(q) => (
              <div class="queue-row">
                <span class="queue-text" title={q.text}>
                  {q.text}
                </span>
                <button type="button" class="btn queue-send" onClick={() => sendQueued(q)}>
                  Send now
                </button>
                <button
                  type="button"
                  class="btn btn-icon"
                  aria-label="Remove queued message"
                  onClick={() => removeQueued(props.sessionId, q.id)}
                >
                  <CloseIcon />
                </button>
              </div>
            )}
          </For>
        </div>
      </Show>
      <div
        class="composer-box"
        ref={box}
        onKeyDown={(e: KeyboardEvent) => {
          // The textarea's own shortcut handles Enter; this is the other one.
          if (e.key === "Enter" && (e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey) {
            if (!props.running) return
            e.preventDefault()
            steer()
          }
        }}
        onDragOver={(e: DragEvent) => {
          if (e.dataTransfer?.types.includes("Files")) e.preventDefault()
        }}
        onDrop={(e: DragEvent) => {
          const files = [...(e.dataTransfer?.files ?? [])]
          if (!files.length) return
          e.preventDefault()
          const imgs = files.filter((f) => IMAGE_TYPES.includes(f.type) && f.size <= MAX_IMAGE)
          const rest = files.filter((f) => !imgs.includes(f))
          if (imgs.length) addFiles(imgs)
          if (rest.length) uploadFiles(rest)
        }}
      >
        <Show when={uploading().length}>
          <div class="uploads" aria-live="polite">
            <For each={uploading()}>
              {(name) => (
                <span class="upload-chip">
                  <span class="dot dot-busy" /> Uploading {name}…
                </span>
              )}
            </For>
          </div>
        </Show>
        <Show when={images().length}>
          <div class="attachments">
            <For each={images()}>
              {(img, i) => (
                <div class="attachment">
                  <img src={img.url} alt="" />
                  <button
                    type="button"
                    aria-label="Remove image"
                    onClick={() => setImages((prev) => prev.filter((_, j) => j !== i()))}
                  >
                    <CloseIcon />
                  </button>
                </div>
              )}
            </For>
          </div>
        </Show>
        <TriggerMenu
          controller={menu}
          triggers={[
            { char: "/", boundary: "start", items: commands() },
            mentions,
          ]}
        >
          <TriggerMenuInput
            render={(p) => (
              <Textarea
                {...p}
                aria-label="Message"
                placeholder={props.placeholder ?? "Ask oi to do something… (/ for commands, @ for a file)"}
                autoResize
                submitShortcut={coarse_pointer ? "mod+enter" : "enter"}
                value={draft()}
                onValueChange={(v) => setDraft(v)}
                onSubmit={() => send()}
                onPaste={(e: ClipboardEvent) => {
                  const files = [...(e.clipboardData?.files ?? [])]
                  if (files.length) {
                    e.preventDefault()
                    const imgs = files.filter((f) => IMAGE_TYPES.includes(f.type) && f.size <= MAX_IMAGE)
                    const rest = files.filter((f) => !imgs.includes(f))
                    if (imgs.length) addFiles(imgs)
                    if (rest.length) uploadFiles(rest)
                  }
                }}
              />
            )}
          />
          <div class="visually-hidden">
            <TriggerMenuStatus />
          </div>
          <TriggerMenuContent class="popup popup-commands" side="top" align="start">
            <TriggerMenuEmpty class="popup-empty">No matching command or path</TriggerMenuEmpty>
            <TriggerMenuList class="popup-list">
              {(s) => (
                <Show
                  when={s.trigger === "@"}
                  fallback={<For each={s.items as TriggerMenuDataItem[]}>{(item) => <CommandRow item={item} />}</For>}
                >
                  <MentionRows items={s.items as TriggerMenuDataItem[]} />
                </Show>
              )}
            </TriggerMenuList>
          </TriggerMenuContent>
        </TriggerMenu>
        <div class="composer-bar">
          <div class="composer-pickers">
            <AgentPicker sessionId={props.sessionId} />
            <ModelPicker sessionId={props.sessionId} />
          </div>
          <div class="composer-actions">
            <Menu
              onAction={(value) => {
                // in the press itself, so the browser lets it open the chooser
                if (value === "device") fileInput?.click()
                else if (value === "server") openFilePicker(props.cwd, attach)
              }}
            >
              <MenuTrigger class="btn btn-icon" aria-label="Attach a file" title="Attach a file">
                <PlusIcon />
              </MenuTrigger>
              <MenuContent class="popup" side="top" align="start">
                <MenuItem class="popup-item" value="device">
                  <UploadIcon class="icon" /> From this device…
                </MenuItem>
                <MenuItem class="popup-item" value="server">
                  <FolderIcon class="icon" /> From oi's machine…
                </MenuItem>
              </MenuContent>
            </Menu>
            <input
              ref={fileInput}
              type="file"
              multiple
              hidden
              onChange={(e) => {
                uploadFiles([...(e.currentTarget.files ?? [])])
                e.currentTarget.value = ""
              }}
            />
            <button
              type="button"
              class="btn btn-icon composer-key"
              aria-label="Commands"
              title="Commands (/)"
              onClick={() => open("/")}
            >
              /
            </button>
            <button
              type="button"
              class="btn btn-icon composer-key"
              aria-label="Mention a file"
              title="Mention a file (@)"
              onClick={() => open("@")}
            >
              @
            </button>
            <button
              type="button"
              class="btn btn-icon composer-key"
              aria-label="Shell command"
              title="Shell command (runs in the oi terminal)"
              onClick={() => typeAt("!")}
            >
              !
            </button>
          </div>
          <div class="composer-send">
            <Show when={props.running && props.onStop}>
              <button
                type="button"
                class="btn btn-icon stop-btn"
                aria-label="Stop this turn"
                title="Stop this turn"
                onClick={() => props.onStop?.()}
              >
                <StopIcon />
              </button>
            </Show>
            <button
              type="button"
              class="btn btn-icon send-btn"
              data-active={canSend() ? "" : undefined}
              aria-label={props.running ? "Add to queue" : "Send"}
              title={props.running ? "Add to queue (read when this turn ends)" : coarse_pointer ? "Send" : "Send (Enter)"}
              disabled={!canSend()}
              onClick={send}
            >
              <SendIcon />
            </button>
          </div>
        </div>
      </div>
      <p class="composer-hint">
        {coarse_pointer
          ? "Tap send to queue · Send now steers the running turn · @ picks a file"
          : props.running
            ? "Enter queues for the next turn · Ctrl+Enter steers this turn now · Shift+Enter for a new line"
            : "Enter to send · Shift+Enter for a new line · @ picks a file · paste an image"}
      </p>
    </div>
  )
}

/** One slash command: its name and what it does. */
function CommandRow(props: { item: TriggerMenuDataItem }) {
  const described = () => state.commands.find((c) => c.name === String(props.item.value))?.description
  return (
    <TriggerMenuItem class="popup-item" value={props.item.value} label={props.item.label}>
      <span class="cmd-name">/{props.item.label}</span>
      <span class="popup-sub">{described()}</span>
    </TriggerMenuItem>
  )
}
