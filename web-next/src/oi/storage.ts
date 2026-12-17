// Agent Interface storage over the oi session API. Threads are oi sessions.
// The chat body is rendered by our own timeline component, so getMessages
// returns one placeholder assistant message per session.

import { agUIAdapter, type ChatLLM, type ChatStorage, type Message, type Thread, type UserMessage } from "@openuidev/react-headless"
import { api } from "./api"
import { homeProject } from "./actions"

function textOf(message: UserMessage): string {
  const content = message.content
  if (typeof content === "string") return content
  if (!Array.isArray(content)) return ""
  for (const part of content) {
    if (part && typeof part === "object" && "type" in part && part.type === "text" && "text" in part) {
      return String((part as { text?: string }).text ?? "")
    }
  }
  return ""
}

function timelineMessage(threadId: string): Message {
  return { id: `oi-timeline:${threadId}`, role: "assistant", content: "" }
}

export const oiStorage: ChatStorage = {
  thread: {
    async listThreads() {
      const sessions = await api.sessions()
      const threads: Thread[] = sessions.map((s) => ({
        id: s.id,
        title: s.title || "New session",
        createdAt: s.created_ns ? Math.floor(s.created_ns / 1e6) : Date.now(),
      }))
      return { threads }
    },
    async createThread(firstMessage) {
      const { id } = await api.createSession(homeProject() || undefined)
      const title = textOf(firstMessage).trim().slice(0, 80) || "New session"
      return { id, title, createdAt: Date.now() }
    },
    async getMessages(threadId) {
      return [timelineMessage(threadId)]
    },
    async updateThread(thread) {
      await api.renameSession(thread.id, thread.title)
      return thread
    },
    async deleteThread(id) {
      await api.deleteSession(id)
    },
  },
}

export const oiLLM: ChatLLM = {
  async send() {
    throw new Error("oi sends prompts through its own composer")
  },
  streamProtocol: agUIAdapter(),
}
