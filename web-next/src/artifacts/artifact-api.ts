// Artifact requests on /v1. The JSON calls use the shared request helper; the
// content route returns raw bytes and has its own fetch.

import { ApiError, query, request } from "../oi/http"
import type {
  Artifact,
  ArtifactComment,
  ArtifactCommentInput,
  ArtifactCommentPage,
  ArtifactDecision,
  ArtifactPage,
  ArtifactReviewReply,
  ArtifactVersionPage,
} from "./types"

/**
 * Reads artifact bytes. The content route answers octet-stream, not JSON, so it
 * cannot use `request`; a non-2xx answer still throws ApiError.
 */
export async function fetchArtifactContent(id: string, version: number): Promise<Blob> {
  const path = `/v1/artifacts/${encodeURIComponent(id)}/versions/${version}/content`
  const res = await fetch(path, { credentials: "same-origin" })
  if (res.ok) return res.blob()
  const text = await res.text().catch(() => "")
  let message = text
  try {
    const data = JSON.parse(text)
    const err = data?.error
    message = typeof err === "string" ? err : (err?.message ?? res.statusText)
  } catch {
    // not JSON: the body itself is the message
  }
  throw new ApiError(res.status, message || res.statusText)
}

export const artifactApi = {
  /** Lists a session's artifacts, newest first. */
  artifacts: (session: string, opts: { status?: string; kind?: string; limit?: number; before?: string } = {}) =>
    request<ArtifactPage>("GET", `/v1/artifacts?${query({ session, ...opts })}`),
  artifact: (id: string) => request<Artifact>("GET", `/v1/artifacts/${encodeURIComponent(id)}`),
  artifactVersions: (id: string, opts: { limit?: number; before?: number } = {}) =>
    request<ArtifactVersionPage>("GET", `/v1/artifacts/${encodeURIComponent(id)}/versions?${query(opts)}`),
  artifactComments: (id: string, version: number, opts: { limit?: number; after?: string } = {}) =>
    request<ArtifactCommentPage>(
      "GET",
      `/v1/artifacts/${encodeURIComponent(id)}/comments?${query({ version, ...opts })}`,
    ).then((r) => r.comments),
  addArtifactComment: (id: string, body: ArtifactCommentInput) =>
    request<ArtifactComment>("POST", `/v1/artifacts/${encodeURIComponent(id)}/comments`, body),
  deleteArtifactComment: (id: string, commentId: string) =>
    request<{ ok: boolean }>(
      "DELETE",
      `/v1/artifacts/${encodeURIComponent(id)}/comments/${encodeURIComponent(commentId)}`,
    ),
  reviewArtifact: (
    id: string,
    body: { version: number; decision: ArtifactDecision; note?: string; resume?: boolean; delivery?: "queue" | "steer" },
  ) =>
    request<ArtifactReviewReply>("POST", `/v1/artifacts/${encodeURIComponent(id)}/reviews`, {
      resume: true,
      delivery: "queue",
      ...body,
    }),
}
