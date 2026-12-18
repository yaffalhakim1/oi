import type { ArtifactItem } from "../oi/timeline"

export interface ArtifactMeta {
  artifact_id: string
  version: number
  status: string
  kind: string
  title: string
  summary: string
}

/** Reads the artifact metadata carried by a notice or stored event payload. */
export function artifactMeta(raw: unknown): ArtifactMeta | null {
  let v: any = raw
  if (typeof raw === "string") {
    try {
      v = JSON.parse(raw)
    } catch {
      return null
    }
  }
  if (!v || typeof v !== "object" || !v.artifact_id) return null
  return {
    artifact_id: String(v.artifact_id),
    version: Number(v.version) || 0,
    status: String(v.status ?? ""),
    kind: String(v.kind ?? "text"),
    title: String(v.title ?? ""),
    summary: String(v.summary ?? ""),
  }
}

export function artifactItem(id: string, meta: ArtifactMeta): ArtifactItem {
  return {
    type: "artifact",
    id,
    artifactId: meta.artifact_id,
    kind: meta.kind,
    title: meta.title,
    version: meta.version,
    status: meta.status,
    summary: meta.summary,
  }
}
