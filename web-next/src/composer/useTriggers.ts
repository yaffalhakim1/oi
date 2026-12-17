// Slash-command and @-mention state for the composer: what is open, what the
// list holds, and which row is highlighted.

import { useEffect, useMemo, useRef, useState } from "react"
import { api, type Command } from "../oi/api"
import { absolutePath, buildMentionItems, findMention, splitQuery, type MentionItem } from "./mention"

export interface Triggers {
  trigger: "slash" | "mention" | null
  slashOpen: boolean
  slashItems: Command[]
  slashQuery: string | null
  mentionOpen: boolean
  mentionItems: MentionItem[]
  mentionKey: string
  activeIndex: number
  activeSlash: number
  activeMention: number
  setSlashIndex: (index: number) => void
  setMentionIndex: (index: number) => void
  closeSlash: () => void
  closeMention: () => void
}

export function useTriggers(
  draft: string,
  caret: number,
  cwd: string,
  home: string,
  commands: Command[],
): Triggers {
  // Slash commands: the whole draft is "/query".
  const slashQuery = useMemo(() => {
    const m = /^\/(\S*)$/.exec(draft)
    return m ? m[1].toLowerCase() : null
  }, [draft])
  const slashItems = useMemo(() => {
    if (slashQuery === null) return []
    const rank = (c: Command) => (c.name.toLowerCase().startsWith(slashQuery) ? 0 : 1)
    return commands
      .filter((c) => c.name.toLowerCase().includes(slashQuery))
      .sort((a, b) => rank(a) - rank(b) || a.name.localeCompare(b.name))
      .slice(0, 50)
  }, [commands, slashQuery])
  const [slashClosed, setSlashClosed] = useState<string | null>(null)
  const [slashIndex, setSlashIndex] = useState(0)
  const slashOpen = slashQuery !== null && slashQuery !== slashClosed && slashItems.length > 0

  // @ mentions: the token that ends at the caret.
  const token = findMention(draft, caret)
  const mentionQuery = token?.query ?? ""
  const mentionStart = token?.start ?? -1
  const mentionKey = token ? `${token.start}:${token.query}` : ""
  const [mentionClosed, setMentionClosed] = useState("")
  const [mentionItems, setMentionItems] = useState<MentionItem[]>([])
  const [mentionIndex, setMentionIndex] = useState(0)
  const mentionOpen = !!token && mentionKey !== mentionClosed && !slashOpen
  const seqRef = useRef(0)

  useEffect(() => setSlashIndex(0), [slashQuery])
  useEffect(() => setMentionIndex(0), [mentionQuery, mentionStart])
  // An Escape closes one trigger; leaving the trigger pattern re-arms it.
  useEffect(() => {
    if (slashQuery === null) setSlashClosed(null)
  }, [slashQuery])
  useEffect(() => {
    if (!mentionKey) setMentionClosed("")
  }, [mentionKey])

  useEffect(() => {
    if (!mentionOpen || !cwd) {
      // Drop any fetch still in flight so its rows cannot land in a later query.
      seqRef.current++
      setMentionItems([])
      return
    }
    const seq = ++seqRef.current
    const q = mentionQuery
    const timer = window.setTimeout(() => {
      const { dir } = splitQuery(q)
      const base = dir ? absolutePath(dir, cwd, home) : cwd
      api.listDir(base, true).then(
        (listing) => {
          if (seq !== seqRef.current) return
          setMentionItems(buildMentionItems(q, listing, base))
        },
        () => {
          if (seq === seqRef.current) setMentionItems([])
        },
      )
    }, 120)
    return () => window.clearTimeout(timer)
  }, [mentionOpen, mentionQuery, mentionStart, cwd, home])

  const trigger: "slash" | "mention" | null = slashOpen
    ? "slash"
    : mentionOpen && mentionItems.length > 0
      ? "mention"
      : null
  const activeSlash = Math.min(slashIndex, Math.max(0, slashItems.length - 1))
  const activeMention = Math.min(mentionIndex, Math.max(0, mentionItems.length - 1))

  return {
    trigger,
    slashOpen,
    slashItems,
    slashQuery,
    mentionOpen,
    mentionItems,
    mentionKey,
    activeIndex: trigger === "slash" ? activeSlash : activeMention,
    activeSlash,
    activeMention,
    setSlashIndex,
    setMentionIndex,
    closeSlash: () => setSlashClosed(slashQuery),
    closeMention: () => setMentionClosed(mentionKey),
  }
}
