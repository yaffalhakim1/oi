# Hooks

Hooks are commands that oi runs at fixed points in the agent loop. A hook runs a shell command, or a [plugin](plugins.md) handler:

```json
{ "hooks": {
    "after_tool": [{ "matcher": "write|edit", "command": "zig fmt \"$OI_FILE\"" }],
    "stop":       [{ "command": "zig build test >/dev/null 2>&1 || { echo 'the tests fail: fix them' >&2; exit 2; }", "timeout_ms": 300000 }],
    "notification": [{ "command": "notify-send oi \"$OI_MESSAGE\"" }] } }
```

| Event | When | Can answer |
| --- | --- | --- |
| `session_start` | a session's first turn | `context` |
| `user_prompt` | before the model sees a message | `block`, `context` |
| `before_tool` | before a tool call is approved | `deny`, `input` (rewritten) |
| `after_tool` | after a tool runs | `content` (replace), `append` |
| `stop` | the agent is about to finish | `continue` (keep working, up to 8 times per turn) |
| `notification` | an approval is waiting, or a turn ended | nothing |

`matcher` is a regex that must match the whole tool name.

## Input and output

A hook gets the event as JSON on stdin. It also gets these environment variables: `OI_HOOK_EVENT`, `OI_SESSION_ID`, `OI_TOOL_NAME`, `OI_FILE`, and `OI_MESSAGE`.

- If the hook exits with `0`, a JSON object on stdout is the answer. For `session_start` and `user_prompt`, plain text becomes `context`.
- If the hook exits with `2`, stderr is the message. Exit `2` denies the tool, blocks the prompt, appends to the tool result, or sends the agent back to work.
- If the hook exits with any other code, oi reports the failure and ignores it.

The OS sandbox is an operating system feature that limits shell writes. When the sandbox is on, hooks run in it. A hook times out after `timeout_ms`. The default is 60 s.

## Trust

Hooks in your own configuration run as written. Hooks from a repository's `.oi/config.json` ask for approval first. oi skips the prompt when one of your own `hook(<command>)` rules, or a bare `hook` rule, allows the hook. oi skips the prompt in two more cases. It skips the prompt when you chose `yolo` mode yourself. You can choose `yolo` in your own configuration, with `--yolo`, or in the UI. The repository's own rules and `permission_mode` cannot approve these hooks. A `deny` rule for `hook(<command>)` blocks that hook. When your own rules do not allow a project hook, `read-only` mode does not run the hook.
