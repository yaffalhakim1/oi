// The composer's compact picker row: model, agent, effort and fast mode.
// Menus are small popovers opened upward from the bottom bar.

import { useEffect, useId, useRef, useState, type ReactNode } from "react"
import { createPortal } from "react-dom"
import { Check, ChevronDown, Zap } from "lucide-react"
import type { Agent, Model } from "../oi/api"
import { chooseAgent, chooseEffort, chooseFast, chooseModel, clampEffort } from "../oi/actions"
import { useChosenAgent, useChosenEffort, useChosenFast, useChosenModel } from "../oi/select"
import { useOi } from "../oi/store"
import "./pickers.css"

const EFFORT_LABELS: Record<string, string> = {
  none: "None",
  minimal: "Minimal",
  low: "Low",
  medium: "Medium",
  high: "High",
  xhigh: "Extra high",
  max: "Max",
}
/** Levels offered when a model accepts any effort level. */
const ANY_EFFORT = ["low", "medium", "high", "xhigh", "max"]

// for providers the catalog knows only by id (subscriptions, local servers)
const PROVIDER_NAMES: Record<string, string> = {
  codex: "ChatGPT",
  grok: "Grok",
  ollama: "Ollama",
  lmstudio: "LM Studio",
}

function providerName(id: string, fromServer?: string): string {
  if (fromServer && fromServer !== id) return fromServer
  return PROVIDER_NAMES[id] ?? id.replace(/(^|[-_])(\w)/g, (_, sep, c) => (sep ? " " : "") + String(c).toUpperCase())
}

interface PickerMenuProps {
  label: ReactNode
  ariaLabel: string
  title?: string
  align?: "start" | "end"
  className?: string
  children: (close: () => void) => ReactNode
}

export function PickerMenu(props: PickerMenuProps) {
  const [open, setOpen] = useState(false)
  const [pos, setPos] = useState<{ left?: number; right?: number; top?: number; bottom?: number | "auto" } | null>(null)
  const rootRef = useRef<HTMLDivElement>(null)
  const buttonRef = useRef<HTMLButtonElement>(null)
  const menuRef = useRef<HTMLDivElement>(null)
  const id = useId()

  // The menu is portaled to the body: a scroll container around the composer
  // would otherwise cut an upward menu at its top edge.
  const place = () => {
    const button = buttonRef.current
    if (!button) return
    const rect = button.getBoundingClientRect()
    const edge = 8
    const maxWidth = Math.min(320, window.innerWidth * 0.8)
    const clamp = (v: number) => Math.min(Math.max(edge, v), Math.max(edge, window.innerWidth - maxWidth - edge))
    const up = rect.top > 340
    setPos({
      left: props.align === "end" ? undefined : clamp(rect.left),
      right: props.align === "end" ? clamp(window.innerWidth - rect.right) : undefined,
      top: up ? undefined : rect.bottom + 6,
      bottom: up ? window.innerHeight - rect.top + 6 : "auto",
    })
  }

  useEffect(() => {
    if (!open) return
    const onDown = (e: PointerEvent) => {
      const target = e.target as Node
      if (!rootRef.current?.contains(target) && !menuRef.current?.contains(target)) setOpen(false)
    }
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== "Escape") return
      setOpen(false)
      buttonRef.current?.focus()
    }
    // A scrolled page leaves the fixed menu behind; close it instead.
    const onScroll = (e: Event) => {
      if (menuRef.current?.contains(e.target as Node)) return
      setOpen(false)
    }
    document.addEventListener("pointerdown", onDown)
    document.addEventListener("keydown", onKey)
    window.addEventListener("scroll", onScroll, true)
    window.addEventListener("resize", onScroll)
    const first = menuRef.current?.querySelector<HTMLButtonElement>("button[role^='menuitem']:not(:disabled)")
    first?.focus()
    return () => {
      document.removeEventListener("pointerdown", onDown)
      document.removeEventListener("keydown", onKey)
      window.removeEventListener("scroll", onScroll, true)
      window.removeEventListener("resize", onScroll)
    }
  }, [open])

  const close = () => {
    setOpen(false)
    buttonRef.current?.focus()
  }

  const moveFocus = (e: React.KeyboardEvent<HTMLDivElement>) => {
    if (!["ArrowDown", "ArrowUp", "Home", "End"].includes(e.key)) return
    const items = [
      ...e.currentTarget.querySelectorAll<HTMLButtonElement>("button[role^='menuitem']:not(:disabled)"),
    ]
    if (items.length === 0) return
    e.preventDefault()
    const at = items.indexOf(document.activeElement as HTMLButtonElement)
    let next = at
    if (e.key === "ArrowDown") next = at < 0 ? 0 : (at + 1) % items.length
    else if (e.key === "ArrowUp") next = at <= 0 ? items.length - 1 : at - 1
    else if (e.key === "Home") next = 0
    else next = items.length - 1
    items[next]?.focus()
  }

  return (
    <div className={`oi-picker${props.className ? ` ${props.className}` : ""}`} ref={rootRef}>
      <button
        ref={buttonRef}
        type="button"
        className="oi-picker__trigger"
        aria-haspopup="menu"
        aria-expanded={open}
        aria-controls={open ? id : undefined}
        aria-label={props.ariaLabel}
        title={props.title}
        onClick={() => {
          if (!open) place()
          setOpen((v) => !v)
        }}
      >
        {props.label}
        <ChevronDown className="oi-picker__chev" size={12} aria-hidden />
      </button>
      {open &&
        createPortal(
          <div
            ref={menuRef}
            id={id}
            className={`oi-picker__menu oi-picker__menu--${props.align ?? "start"}`}
            role="menu"
            style={{ position: "fixed", ...pos }}
            data-origin={pos?.top !== undefined ? "top" : undefined}
            onKeyDown={moveFocus}
          >
            {props.children(close)}
          </div>,
          document.body,
        )}
    </div>
  )
}

export function PickItem(props: {
  label: string
  sub?: string
  badge?: string
  checked?: boolean
  onPick: () => void
}) {
  const radio = props.checked !== undefined
  return (
    <button
      type="button"
      role={radio ? "menuitemradio" : "menuitem"}
      aria-checked={radio ? props.checked : undefined}
      className="oi-picker__item"
      onClick={props.onPick}
    >
      <span className="oi-picker__item-body">
        <span className="oi-picker__item-label">{props.label}</span>
        {props.sub && <span className="oi-picker__item-sub">{props.sub}</span>}
      </span>
      {props.badge && <span className="oi-picker__badge">{props.badge}</span>}
      {props.checked && <Check className="oi-picker__check" size={14} aria-hidden />}
    </button>
  )
}

interface ModelGroup {
  id: string
  name: string
  connected: boolean
  models: Model[]
}

function groupModels(models: Model[]): ModelGroup[] {
  const byProvider = new Map<string, ModelGroup>()
  for (const m of models) {
    const group = byProvider.get(m.provider)
    if (group) {
      group.models.push(m)
      group.connected ||= m.connected
    } else {
      byProvider.set(m.provider, {
        id: m.provider,
        name: providerName(m.provider, m.provider_name),
        connected: m.connected,
        models: [m],
      })
    }
  }
  const all = [...byProvider.values()]
  // providers with credentials first, keeping the server's order
  return [...all.filter((g) => g.connected), ...all.filter((g) => !g.connected)]
}

export function ModelPicker({ sessionId }: { sessionId: string }) {
  const models = useOi((s) => s.models)
  const value = useChosenModel(sessionId)
  const current = models.find((m) => m.id === value)
  const groups = groupModels(models)
  return (
    <PickerMenu
      ariaLabel={`Model: ${current?.name ?? (value || "none")}`}
      title={value || "Model"}
      label={<span className="oi-picker__name">{current?.name ?? (value || "Model")}</span>}
    >
      {(close) => (
        <>
          {groups.length === 0 && <p className="oi-picker__empty">No models</p>}
          {groups.map((g) => (
            <div className="oi-picker__group" role="group" aria-label={g.name} key={g.id}>
              <p className="oi-picker__heading">{g.name}</p>
              {g.models.map((m) => (
                <PickItem
                  key={m.id}
                  label={m.name}
                  badge={m.connected ? undefined : "no key"}
                  checked={m.id === value}
                  onPick={() => {
                    chooseModel(sessionId, m.id)
                    close()
                  }}
                />
              ))}
            </div>
          ))}
        </>
      )}
    </PickerMenu>
  )
}

export function AgentPicker({ sessionId }: { sessionId: string }) {
  const agents = useOi((s) => s.agents)
  const value = useChosenAgent(sessionId)
  const label = value || "Default"
  return (
    <PickerMenu ariaLabel={`Agent: ${label}`} title="Agent for this prompt" label={<span className="oi-picker__name">{label}</span>}>
      {(close) => (
        <>
          <PickItem
            label="Default agent"
            sub="Runs with the root prompt"
            checked={value === ""}
            onPick={() => {
              chooseAgent(sessionId, "")
              close()
            }}
          />
          {agents.map((a: Agent) => (
            <PickItem
              key={a.name}
              label={a.name}
              sub={a.description}
              checked={value === a.name}
              onPick={() => {
                chooseAgent(sessionId, a.name)
                close()
              }}
            />
          ))}
          {agents.length === 0 && <p className="oi-picker__empty">No agent profiles</p>}
        </>
      )}
    </PickerMenu>
  )
}

function effortLevels(model: Model | undefined): string[] {
  const efforts = model?.efforts
  return efforts === undefined || efforts === null ? ANY_EFFORT : efforts
}

export function EffortPicker({ sessionId }: { sessionId: string }) {
  const models = useOi((s) => s.models)
  const value = useChosenModel(sessionId)
  const want = useChosenEffort(sessionId)
  const model = models.find((m) => m.id === value)
  const levels = effortLevels(model)
  const current = clampEffort(want, model?.efforts)
  if (levels.length === 0) return null
  const label = EFFORT_LABELS[current] ?? current
  return (
    <PickerMenu
      ariaLabel={`Effort: ${label}`}
      title="Reasoning effort"
      align="end"
      label={<span className="oi-picker__name">{label}</span>}
    >
      {(close) =>
        levels.map((level) => (
          <PickItem
            key={level}
            label={EFFORT_LABELS[level] ?? level}
            checked={level === current}
            onPick={() => {
              chooseEffort(sessionId, level)
              close()
            }}
          />
        ))
      }
    </PickerMenu>
  )
}

export function FastButton({ sessionId }: { sessionId: string }) {
  const models = useOi((s) => s.models)
  const value = useChosenModel(sessionId)
  const on = useChosenFast(sessionId)
  const model = models.find((m) => m.id === value)
  if (!model?.fast) return null
  return (
    <button
      type="button"
      className="oi-picker__trigger oi-picker__fast"
      aria-pressed={on}
      aria-label={`Fast mode: ${on ? "on" : "off"}`}
      title="Faster output at premium pricing"
      data-on={on || undefined}
      onClick={() => chooseFast(sessionId, !on)}
    >
      <Zap size={12} aria-hidden />
      <span>Fast</span>
    </button>
  )
}
