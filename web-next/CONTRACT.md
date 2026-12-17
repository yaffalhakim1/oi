# web-next contract

The new oi web client lives in `web-next/`. It uses OpenUI's `AgentInterface`
as the shell. The old Solid client in `web/` stays as is; copy behavior from it
when needed.

## Shell wiring (owned by app.tsx, do not edit)

`<AgentInterface>` renders our slots:

- `AgentInterface.Sidebar` -> `OiSidebar` (`src/shell/Sidebar.tsx`)
- `AgentInterface.MobileHeader` -> `OiMobileHeader` (`src/shell/MobileHeader.tsx`)
- `AgentInterface.ThreadHeader` -> `OiThreadHeader` (`src/shell/ThreadHeader.tsx`)
- `AgentInterface.Composer` -> `OiComposer` (`src/composer/Composer.tsx`)
- `components.AssistantMessage` -> `OiTimeline` (`src/chat/Timeline.tsx`)
- `SessionBridge` keeps route, OpenUI thread selection and the oi session in step.
- `OiOverlays` renders the banner, approvals and questions (`src/overlays/Overlays.tsx`).

`AgentInterface` is controlled: `path` is `useOi.pathname` and `onNavigate`
calls `openRoute`. Use `<AgentInterface.SidebarItem path={...}>` for session
rows so navigation and mobile sidebar close stay OpenUI native.

## Data (src/oi, owned by the lead)

- `useOi(selector)` is a zustand store (`src/oi/store.ts`).
- `src/oi/actions.ts` has actions: `sendPrompt`, `queuePrompt`, `steerPrompt`, `cancelTurn`,
  `answerPermission`, `answerQuestion`, `dismissQuestion`, `rewindTo`,
  `openSubagent`, `startSession`, `chooseModel`, `chooseAgent`, `chooseEffort`,
  `chooseFast`, `chosenModel`, `chosenAgent`, `chosenEffort`, `chosenFast`,
  `queuedFor`, `removeQueued`, `sendQueued`, `requeuePending`, `takeBackQueued`, `openRoute`,
  `setDraft`, `showBanner`, `dismissBanner`, `homeProject`, `chooseProject`.
- `src/oi/select.ts` has hooks: `useChosenModel`, `useChosenAgent`,
  `useChosenEffort`, `useChosenFast`, `useRunning`, `useQueued`.
- `src/oi/live.ts` has `connect`, `loadSession`, `clearSession`,
  `refreshSessions`, `refreshInbox`, `refreshJobs`, `refreshBranch`.
- `src/oi/requests.ts` has `refreshPermissions` and `refreshQuestions`.
- `src/oi/timeline.ts` has the `Item` union (user, assistant, tool, note,
  report, switch, turn) and helpers (`stripTaint`, `toolPreview`).
- `src/oi/api.ts` has the HTTP client `api` and types (`Update`, `Model`,
  `Agent`, `Command`, `ImageInput`, `SessionInfo`, `Project`, `DirListing`,
  `QuestionReply`, `ApiError`).
- `src/oi/subagents.ts` has `SubAgent`, `subagentsFromHistory`,
  `applySubAgentUpdate`.
- `src/oi/sidebar-groups.ts` has `sessionGroups(sessions, projects)`.
- `store.draft` is the composer text. `store.pathname` is the browser route.
  The current session is `store.current` (`id`, `title`, `cwd`, `items`,
  `lastModel`, `loading`, `error`). `store.running[id]` is the busy flag.
- `store.queued[id]` mirrors the server inbox. Each row has `delivery`:
  `"steer"` rows render as muted Pending bubbles at the end of `OiTimeline`;
  `"queue"` rows render in the `Queue` strip above the composer. An `inbox`
  event with `op:"delivered"` removes the pending row and appends the visible
  `steer` user item. Other inbox events call `refreshInbox`.
- `api.prompt` takes `delivery: "steer" | "queue"`; `steerPrompt` sends
  `steer`, `queuePrompt` sends `queue`, and `sendQueued` PATCHes a queued row to
  `steer` (waking a turn when the session is idle).

## Rules

- Plain English in comments: say why, never what. Keep files under 400 lines.
- Import `@openuidev/react-ui` components and `@openuidev/react-ui/styles/index.css`
  (already imported in main.tsx). Use OpenUI tokens/CSS classes where they fit.
- Each area owns its own files and its own CSS file. Do not edit files outside
  your scope. Do not edit `web/`. Do not run `bun install`.
- React 19, TypeScript strict. No new dependencies.
- Verify with `bun run --cwd web-next typecheck` (ignore errors outside your
  files) and report what you changed.
