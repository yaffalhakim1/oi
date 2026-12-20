# Architecture

```mermaid
flowchart TB
  clients["Terminal UI · line mode · ACP v1/v2 · HTTP and SSE (web-next and Android) · C ABI (liboi)"]
  kernel["Kernel (Zig): event-sourced SQLite tree · capability gate · turn scopes · LLM supervisor · MCP supervisor"]
  planes["Planes: quickjs-ng plugins and Codemode · OS sandbox (Landlock, Seatbelt)"]
  clients --> kernel
  kernel --> planes
```

- Clients. The terminal UI, line mode, ACP, the HTTP and SSE daemon, the C ABI,
  the embedded React client in `web-next/`, and the Android client in
  `android/` all drive one Kernel.
- Loop. A turn is a state machine (`Turn.zig`) that the kernel's pump drives.
  Many turns, across sessions and sub-agents, advance side by side on one
  thread. Each step rebuilds the context from the event path, so rewind,
  branching, and resume need no extra state. Tool calls in one step run in
  parallel. A call that touches a file that an earlier write in the same step
  changes waits for that write. Results go back in request order. Before each
  model call, the loop estimates the request size. When the request crosses
  the compaction point, the loop compacts the conversation (`context.zig`).
- Scopes. Per-agent state (session, cwd, model, effort, permissions, and the
  cancel token) lives in a reference-counted `Scope`. Every model call, tool,
  script, and approval carries that Scope.
- Tools. The first turn sends every active tool: the built-ins, `agent`,
  `tool_search`, `codemode`, plugin tools, cached MCP tools (up to 64), and the
  shell readers (`bash_output`, `bash_kill`). The prompt names each tool with a
  short purpose. A tool that the scope cannot call stays out of the list.
  `tool_search` is the fallback for tools past the limit, for servers without
  a cached catalog, or for a refreshed server list. The list is stable across
  the session, so the cached prefix holds.
- Artifacts. The `artifact` tool and `/v1/artifacts` store reviewable results
  as SQLite metadata plus content-addressed files. A reviewable artifact sets
  `review_pending` on its tool result. `Turn` ends the step with stop reason
  `review`, so the user can approve the artifact or request changes. A review
  resumes the session with a normal prompt that carries the decision and the
  unsubmitted comments. A change appends an `artifact` log event and a live
  notice. The durable stream maps the event to `artifact.updated`.
- Event log. Every model call, tool result, activation, plugin load,
  sub-agent spawn, and compaction is an immutable row in SQLite:
  `events(id, parent_id, session_id, ts_ns, kind, plugin_id, tokens_in,
  tokens_out, tainted, payload)`. Compaction appends a summary instead of
  rewriting history.
- Prompt caching. The request prefix (tools, then system prompt, then history)
  is byte-stable for a session. The date in the system prompt is fixed at
  session start, the tool list is sorted, profiles load only at start and on
  `/reload`, history is append-only, and forks reuse the parent prefix.
  `zig build e2e` checks this on real sessions.
- Async. Guest JS never blocks. A host call returns a Promise. The work runs
  on a worker thread, and the main thread resolves it. Only the main thread
  touches SQLite or a JS runtime.
- Providers. Four wire APIs (Anthropic Messages, OpenAI Responses, Chat
  Completions, and Gemini) run directly on `std.http` and SSE, with no SDKs.
  History is stored in one canonical form and converted per request. Opaque
  reasoning is replayed only to the model that wrote it.
