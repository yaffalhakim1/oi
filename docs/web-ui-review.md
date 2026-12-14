# Web UI review

Scope: the oi web client as it serves on 2026-12-15, commit 8fd4d83. Reviewed
by rendering it against the live daemon: the home screen and a running session,
at 390x844 and 1280x800, light theme. The sidebar, the composer, the transcript
and the top bar were inspected. Not inspected: settings, the search dialog,
dark theme, 320px width, RTL, and forced colors. Runtime checks were not run,
so anything that needs a screen reader or a keyboard walk is marked that way.

Owning skills: accessibility, layout, writing, typography, colors and UI
polish were each loaded and applied. The stack is SolidJS with a hand-written
CSS system, not React with a component library, so the fixes below use the
existing class and token names.

## Findings

| # | Severity | Location | Before | After | Why |
| --- | --- | --- | --- | --- | --- |
| 1 | HIGH | `web/src/styles.css:2532-2543`, `web/src/components/sidebar.tsx` | On a phone the closed drawer is moved off screen with `translate: -105%` and stays in the layout, the tab order and the accessibility tree. The aria snapshot listed every project and session while the screen showed none, and a click on one of its links was blocked at x = -151 by the page above it. | Give the closed drawer `inert` (and the toggle its `aria-expanded`). Escape closes it and focus returns to the toggle. | A keyboard or screen reader user lands in content they cannot see. This is the trigger "control reachable but hidden". |
| 2 | HIGH | `web/src/styles.css:1800-1803`, tokens in `:root` (`--faint: #9ca3af`) | `--faint` is used for the cwd line under a session title, the composer hint at 12px, and other caption text. Measured on `#ffffff`: 2.54:1, on `#f9fafb`: 2.43:1. | Use `--muted` (`#6b7280`, measured 4.83:1 on white and 4.63:1 on the soft background) for any text. Keep `--faint` for decoration only. | Fails WCAG AA 4.5:1 for small text; the hint and the path are hard to read in daylight. |
| 3 | HIGH | `web/src/styles.css:470` and the mobile composer (`web/src/components/composer.tsx`) | The model chip renders "DeepSee…" on a phone and the session list renders "Explore codebase with s…". The full value exists only in the accessible name, so a sighted user cannot read it. | Let the chip grow or wrap to two lines, and give every truncated session title a `title` attribute. | Trigger: truncated content with no way to reach the full value. |
| 4 | MEDIUM | home screen, 390x844 | The composer sits around the middle of the viewport with a large dead area below it; the greeting floats above. | Anchor the home composer to the bottom of the safe area on small screens, with the greeting above it. | The primary control should sit where the thumb is, and the empty band reads as a broken layout. |
| 5 | MEDIUM | session toolbar, both widths | Two identical chips labelled "general" appear side by side, each with a green dot. | One chip, or two that say what they mean. | Duplicate labels read as a rendering bug and carry no information. |
| 6 | MEDIUM | `web/src/components/session.tsx` top bar and home heading | The home screen shows "New session" in the top bar, then "New session" as the heading, then the path again below. | One title. Keep the heading, drop the duplicate top-bar label on the home route, or make the top bar the only one. | Repeated labels weaken hierarchy and waste the first screen of a phone. |
| 7 | MEDIUM | transcript, 1280x800 | Assistant prose and tool arguments run the full column, about 900px, with no measure cap. | Cap prose at about 70ch and keep tool rows at full width. | Long lines lose the reader between lines. |
| 8 | LOW | composer action row, 390x844 | Attach, slash, at and bang are icon buttons around 28px, close together. | Keep the visible size but extend each hit area to 44px on touch. | Meets the 24px minimum but not the 44px touch target. |

No findings for the focus ring (2px `--ring`, offset 2), reduced motion
(two media queries), the 16px mobile input size, or body contrast (11.99:1).

## Fix batch

Cheap first, in this order:

1. `inert` on the closed drawer, Escape to close, focus return. One attribute
   and one handler.
2. Swap `--faint` for `--muted` wherever it carries text. One token change.
3. Recovery for truncated values: `title` on session rows; let the model chip
   wrap.
4. Home composer anchored to the bottom on small screens.
5. Remove the duplicate "general" chip.
6. One title on the home route.
7. Prose measure cap in the transcript.
8. Extend the composer hit areas on touch.

Verdict: Block until findings 1 to 3 are fixed. The rest is work to schedule.

## What was verified

- Rendered home and session screens at 390x844 and 1280x800 through the live
  daemon, with a pair cookie.
- Contrast computed from the declared tokens, not estimated.
- Focus, reduced motion and mobile input size read from the stylesheet.
- Not verified: keyboard walk, screen reader announcements, dark theme,
  320px, RTL, forced colors.
