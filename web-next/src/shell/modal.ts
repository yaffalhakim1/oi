// Opening and closing native <dialog> elements with an exit transition.
//
// The dialog stays open while its closing styles play, then closes. Entry uses
// @starting-style in CSS, so no JS state is needed for that half.

/** How long an exit may hold the dialog open before it is closed anyway. */
const EXIT_TIMEOUT_MS = 600

/** Shows a modal dialog. Cancels a close that is still animating. */
export function showModal(dialog: HTMLDialogElement): void {
  dialog.removeAttribute("data-closing")
  if (!dialog.open) dialog.showModal()
}

/**
 * Shows a non-modal dialog. The page behind stays interactive, so opening the
 * drawer does not restyle the whole conversation.
 */
export function showNonModal(dialog: HTMLDialogElement): void {
  dialog.removeAttribute("data-closing")
  if (!dialog.open) dialog.show()
}

/**
 * Hides a dialog after its closing transition.
 *
 * `getAnimations` lists the running transitions; when there are none (reduced
 * motion, or a browser without @starting-style) the dialog closes at once.
 */
export function hideModal(dialog: HTMLDialogElement): void {
  if (!dialog.open) return
  dialog.setAttribute("data-closing", "")
  const finish = () => {
    if (!dialog.hasAttribute("data-closing")) return
    dialog.removeAttribute("data-closing")
    if (dialog.open) dialog.close()
  }
  const running = dialog.getAnimations()
  if (running.length === 0) {
    finish()
    return
  }
  Promise.allSettled(running.map((animation) => animation.finished)).then(finish)
  window.setTimeout(finish, EXIT_TIMEOUT_MS)
}
