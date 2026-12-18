// Artifact API data shapes (see the /v1/artifacts routes).

export type ArtifactKind = "plan" | "walkthrough" | "diff" | "diagram" | "image" | "html" | "text"
export type ArtifactStatus = "draft" | "pending_review" | "approved" | "rejected"
export type ArtifactDecision = "approve" | "reject"

export interface ArtifactVersion {
  artifact_id: string
  version: number
  media_type: string
  size: number
  summary: string
  created_ns: number
  created_by: string
}

export interface Artifact {
  id: string
  session_id: string
  root_session_id: string
  kind: ArtifactKind
  title: string
  status: ArtifactStatus
  current_version: number
  created_ns: number
  updated_ns: number
  version: ArtifactVersion
  comments: number
  unsubmitted_comments: number
}

export interface ArtifactComment {
  id: string
  artifact_id: string
  version: number
  line_start: number
  line_end: number
  quote: string
  body: string
  author: string
  created_ns: number
  submitted: boolean
}

export interface ArtifactReview {
  id: string
  artifact_id: string
  version: number
  decision: ArtifactDecision
  note: string
  author: string
  created_ns: number
  prompt_event_id: string
}

export interface ArtifactPage {
  artifacts: Artifact[]
  next_before: string | null
}

export interface ArtifactVersionPage {
  versions: ArtifactVersion[]
  next_before: number | null
}

export interface ArtifactCommentPage {
  comments: ArtifactComment[]
  next_after: string | null
}

export interface ArtifactReviewReply {
  artifact: Artifact
  review: ArtifactReview
  prompt: unknown | null
}

export interface ArtifactCommentInput {
  version: number
  line_start?: number
  line_end?: number
  quote?: string
  body: string
}
