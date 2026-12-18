// Artifact state actions: list refresh, open artifact loading, comments, review.

import {
  api,
  ApiError,
  fetchArtifactContent,
  type Artifact,
  type ArtifactCommentInput,
  type ArtifactDecision,
  type Update,
} from "../oi/api"
import { showError } from "../oi/errors"
import { emptyArtifacts, useOi, type ArtifactContentState } from "../oi/store"
import { artifactMeta } from "./meta"

let contentSeq = 0
let objectUrl = ""

function messageOf(e: unknown): string {
  return e instanceof Error ? e.message : String(e)
}

function revokeContentUrl() {
  if (!objectUrl) return
  URL.revokeObjectURL(objectUrl)
  objectUrl = ""
}

function setContent(id: string, content: ArtifactContentState) {
  useOi.setState((s) => {
    if (s.artifacts.openId === id) s.artifacts.content = content
  })
}

function upsertArtifact(artifact: Artifact) {
  useOi.setState((s) => {
    const index = s.artifacts.list.findIndex((x) => x.id === artifact.id)
    if (index >= 0) s.artifacts.list[index] = artifact
    else s.artifacts.list.unshift(artifact)
  })
}

function clearView() {
  revokeContentUrl()
  contentSeq++
  useOi.setState((s) => {
    s.artifacts.openId = ""
    s.artifacts.versions = []
    s.artifacts.version = 0
    s.artifacts.comments = []
    s.artifacts.content = null
    s.artifacts.error = ""
  })
}

/** Clears the list, panel and decoded bytes. Called on a session switch. */
export function resetArtifacts() {
  revokeContentUrl()
  contentSeq++
  useOi.setState((s) => {
    s.artifacts = emptyArtifacts()
  })
}

/** Loads the current session's artifacts, newest first. */
export async function refreshArtifacts(sessionId: string) {
  if (!sessionId) return
  const before = useOi.getState().artifacts
  if (before.panel && before.list.length === 0) {
    useOi.setState((s) => {
      if (s.current?.id === sessionId) s.artifacts.loading = true
    })
  }
  try {
    const page = await api.artifacts(sessionId, { limit: 100 })
    useOi.setState((s) => {
      if (s.current?.id !== sessionId) return
      s.artifacts.sessionId = sessionId
      s.artifacts.list = page.artifacts
      s.artifacts.error = ""
    })
  } catch (e) {
    // A server without artifacts answers 404: the panel stays empty.
    if (e instanceof ApiError && (e.status === 404 || e.status === 501)) return
    useOi.setState((s) => {
      if (s.current?.id === sessionId) s.artifacts.error = messageOf(e)
    })
    if (useOi.getState().artifacts.panel) showError(e)
  } finally {
    useOi.setState((s) => {
      if (s.current?.id === sessionId) s.artifacts.loading = false
    })
  }
}

async function loadComments(id: string, version: number) {
  try {
    const comments = await api.artifactComments(id, version, { limit: 200 })
    useOi.setState((s) => {
      if (s.artifacts.openId === id && s.artifacts.version === version) s.artifacts.comments = comments
    })
  } catch (e) {
    showError(e)
  }
}

async function loadContent(id: string, version: number, kind: string, mediaType: string) {
  const seq = ++contentSeq
  revokeContentUrl()
  setContent(id, { artifactId: id, version, kind, mediaType, text: "", url: "", loading: true, error: "" })
  try {
    const blob = await fetchArtifactContent(id, version)
    if (seq !== contentSeq || useOi.getState().artifacts.openId !== id) return
    if (kind === "image") {
      const type = mediaType || blob.type || "application/octet-stream"
      const url = URL.createObjectURL(new Blob([blob], { type }))
      if (seq !== contentSeq || useOi.getState().artifacts.openId !== id) {
        URL.revokeObjectURL(url)
        return
      }
      objectUrl = url
      setContent(id, { artifactId: id, version, kind, mediaType, text: "", url, loading: false, error: "" })
      return
    }
    const text = await blob.text()
    if (seq !== contentSeq || useOi.getState().artifacts.openId !== id) return
    setContent(id, { artifactId: id, version, kind, mediaType, text, url: "", loading: false, error: "" })
  } catch (e) {
    if (seq !== contentSeq) return
    const error = messageOf(e)
    setContent(id, { artifactId: id, version, kind, mediaType, text: "", url: "", loading: false, error })
    showError(e)
  }
}

async function loadArtifact(id: string) {
  try {
    const artifact = await api.artifact(id)
    upsertArtifact(artifact)
    if (useOi.getState().artifacts.openId !== id) return
    const version = artifact.current_version
    useOi.setState((s) => {
      if (s.artifacts.openId !== id) return
      s.artifacts.version = version
      s.artifacts.error = ""
    })
    void loadComments(id, version)
    const page = await api.artifactVersions(id, { limit: 100 })
    if (useOi.getState().artifacts.openId !== id) return
    useOi.setState((s) => {
      if (s.artifacts.openId === id) s.artifacts.versions = page.versions
    })
    const meta = page.versions.find((v) => v.version === version) ?? artifact.version
    await loadContent(id, version, artifact.kind, meta.media_type)
  } catch (e) {
    if (useOi.getState().artifacts.openId === id) {
      useOi.setState((s) => {
        s.artifacts.error = messageOf(e)
      })
    }
    showError(e)
  }
}

/** Opens the drawer on one artifact and loads its metadata, content and comments. */
export function openArtifact(id: string) {
  const state = useOi.getState().artifacts
  if (state.panel && state.openId === id) return
  revokeContentUrl()
  contentSeq++
  useOi.setState((s) => {
    s.artifacts.panel = true
    s.artifacts.openId = id
    s.artifacts.versions = []
    s.artifacts.version = 0
    s.artifacts.comments = []
    s.artifacts.content = null
    s.artifacts.error = ""
  })
  void loadArtifact(id)
}

/** Returns to the artifact list without closing the drawer. */
export function showArtifactList() {
  clearView()
}

export function closeArtifacts() {
  clearView()
  useOi.setState((s) => {
    s.artifacts.panel = false
  })
}

export function toggleArtifacts() {
  if (useOi.getState().artifacts.panel) {
    closeArtifacts()
    return
  }
  useOi.setState((s) => {
    s.artifacts.panel = true
  })
  const id = useOi.getState().current?.id
  if (id) void refreshArtifacts(id)
}

/** Switches the viewer to another version and loads its content and comments. */
export function selectVersion(version: number) {
  const { openId, versions, list } = useOi.getState().artifacts
  const meta = versions.find((v) => v.version === version)
  if (!openId || !meta) return
  useOi.setState((s) => {
    if (s.artifacts.openId === openId) s.artifacts.version = version
  })
  const kind = list.find((a) => a.id === openId)?.kind ?? "text"
  void loadContent(openId, version, kind, meta.media_type)
  void loadComments(openId, version)
}

/** Refreshes metadata for the open artifact after a live artifact event. */
export async function refreshOpenArtifact(id: string) {
  const state = useOi.getState().artifacts
  if (state.openId !== id) return
  try {
    const artifact = await api.artifact(id)
    upsertArtifact(artifact)
    const now = useOi.getState().artifacts
    if (now.openId !== id) return
    if (now.version !== artifact.current_version) {
      await loadArtifact(id)
      return
    }
    await loadComments(id, now.version)
  } catch (e) {
    showError(e)
  }
}

export async function addComment(
  version: number,
  input: Omit<ArtifactCommentInput, "version">,
): Promise<boolean> {
  const { openId } = useOi.getState().artifacts
  if (!openId || !version) return false
  try {
    const comment = await api.addArtifactComment(openId, { ...input, version })
    useOi.setState((s) => {
      if (s.artifacts.openId === openId && s.artifacts.version === version) s.artifacts.comments.push(comment)
    })
    const sid = useOi.getState().current?.id
    if (sid) void refreshArtifacts(sid)
    return true
  } catch (e) {
    showError(e)
    return false
  }
}

export async function deleteComment(commentId: string): Promise<void> {
  const { openId } = useOi.getState().artifacts
  if (!openId) return
  try {
    await api.deleteArtifactComment(openId, commentId)
    useOi.setState((s) => {
      if (s.artifacts.openId === openId) {
        s.artifacts.comments = s.artifacts.comments.filter((c) => c.id !== commentId)
      }
    })
    const sid = useOi.getState().current?.id
    if (sid) void refreshArtifacts(sid)
  } catch (e) {
    showError(e)
  }
}

/** Sends approve or reject for the viewed version and resumes the session. */
export async function reviewArtifact(decision: ArtifactDecision, note: string): Promise<boolean> {
  const { openId, version } = useOi.getState().artifacts
  if (!openId || !version) return false
  try {
    const reply = await api.reviewArtifact(openId, {
      version,
      decision,
      ...(note.trim() ? { note: note.trim() } : {}),
    })
    upsertArtifact(reply.artifact)
    await loadArtifact(openId)
    const sid = useOi.getState().current?.id
    if (sid) void refreshArtifacts(sid)
    return true
  } catch (e) {
    showError(e)
    return false
  }
}

function refreshForArtifactEvent(u: Update, artifactId: string) {
  const cur = useOi.getState().current
  const root = u.root_session_id || u.session_id
  if (cur && (u.session_id === cur.id || root === cur.id)) void refreshArtifacts(cur.id)
  void refreshOpenArtifact(artifactId)
}

/** Handles the live artifact notice. Returns false if it is not an artifact notice. */
export function handleArtifactNotice(u: Update): boolean {
  const meta = artifactMeta(u.raw) ?? artifactMeta(u.text)
  if (!meta) return false
  refreshForArtifactEvent(u, meta.artifact_id)
  return true
}

/** Refreshes artifacts after a stored artifact event arrives on the stream. */
export function handleArtifactEvent(u: Update) {
  const meta = artifactMeta(u.raw) ?? artifactMeta(u.text)
  if (meta) {
    refreshForArtifactEvent(u, meta.artifact_id)
    return
  }
  const cur = useOi.getState().current
  const root = u.root_session_id || u.session_id
  if (cur && (u.session_id === cur.id || root === cur.id)) void refreshArtifacts(cur.id)
}
