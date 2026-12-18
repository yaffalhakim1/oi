import type { ArtifactKind, ArtifactStatus } from "../oi/api"

const KIND_LABELS: Record<string, string> = {
  plan: "Plan",
  walkthrough: "Walkthrough",
  diff: "Diff",
  diagram: "Diagram",
  image: "Image",
  html: "HTML",
  text: "Text",
}

export function kindLabel(kind: string): string {
  return KIND_LABELS[kind] ?? kind
}

const STATUS_LABELS: Record<string, string> = {
  draft: "Draft",
  pending_review: "Pending review",
  approved: "Approved",
  rejected: "Changes requested",
}

export function statusLabel(status: string): string {
  return STATUS_LABELS[status] ?? status
}

export function statusTone(status: ArtifactStatus | string): "draft" | "pending" | "approved" | "rejected" {
  if (status === "pending_review") return "pending"
  if (status === "approved") return "approved"
  if (status === "rejected") return "rejected"
  return "draft"
}

/** Kinds that render as sanitized Markdown and support source line comments. */
export function isMarkdownKind(kind: ArtifactKind | string): boolean {
  return kind === "plan" || kind === "walkthrough" || kind === "text"
}

export function statusText(status: ArtifactStatus | string): string {
  return statusLabel(status)
}
