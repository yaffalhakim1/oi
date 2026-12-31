// Open file viewer state. The open request captures the session cwd and server
// home so a later session switch does not retarget the file on screen.

import { create } from "zustand"
import { closeArtifacts } from "../artifacts/useArtifacts"
import { useOi } from "../oi/store"
import type { FileReference } from "./reference"

export interface OpenFile {
  ref: FileReference
  cwd: string
  home: string
  sessionId: string
}

interface FileViewerState {
  file: OpenFile | null
  open: (ref: FileReference) => void
  close: () => void
}

let opener: HTMLElement | null = null

export const useFileViewer = create<FileViewerState>((set, get) => ({
  file: null,
  open: (ref) => {
    // Both drawers sit on the right. Keeping one open avoids stacked scrims.
    closeArtifacts()
    if (!opener && document.activeElement instanceof HTMLElement) opener = document.activeElement
    const state = useOi.getState()
    set({
      file: {
        ref,
        cwd: state.current?.cwd ?? "",
        home: state.home ?? "",
        sessionId: state.current?.id ?? "",
      },
    })
  },
  close: () => {
    if (!get().file) return
    set({ file: null })
  },
}))

/** Returns focus to the element that opened the panel, after the popover closes. */
export function restoreOpenerFocus(): void {
  const target = opener
  opener = null
  if (target?.isConnected) target.focus()
}

// A session switch closes the panel without a React effect in the drawer.
useOi.subscribe((state, prev) => {
  if (state.current?.id !== prev.current?.id) useFileViewer.getState().close()
})

export function openFile(ref: FileReference): void {
  useFileViewer.getState().open(ref)
}

export function closeFile(): void {
  useFileViewer.getState().close()
}
