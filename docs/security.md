# Security model

Enforcement lives in the oi kernel and the OS sandbox, which limits what processes can write. Enforcement never lives in plugins.

| Threat | Protection |
| --- | --- |
| Writing outside the workspace | `write` and `edit` check paths against the workspace and `write_roots`, with symlinks resolved. A write anywhere else goes to the reviewer (`auto`) or asks you (`ask`). With `sandbox: on`, shell commands, hooks and MCP servers run under Landlock (Linux) or Seatbelt (macOS). They can only write to the workspace, `write_roots`, `$TMPDIR` and the `write_paths` that an approved `bash` call lists. Read-only and worktree sub-agents, and `--no-net`, use the sandbox even when the sandbox is off. |
| Reading credentials | `~/.ssh`, `~/.aws` and other credential stores are unreadable. |
| Leaking secrets | Keys come only from the OS keychain or named env vars. Subscription and MCP OAuth tokens stay in the keychain too. Where there is no OS keychain, the tokens go to a file only your user can read (`~/.local/share/oi/secrets.json`). The file tools cannot open that file. Plugins never see their credentials: `oi.fetch` fills them in as it sends a request to a host you granted. oi removes secret-looking env vars from child processes. oi redacts known secrets and token formats (`sk-ant-…`, `ghp_…`, `AKIA…`, …) from tool output before the model or the logs see it. |
| Network access | `--no-net` blocks network for shell commands, MCP servers, web tools and plugins. `web_fetch` refuses local and private addresses unless a rule allows the host. Your own configuration can set `web_fetch.allow_private_dns` for fake-IP / TUN proxies. Even then, `web_fetch` refuses literal local, private and cloud-metadata addresses at every redirect hop. A plugin's `oi.fetch` reaches only the hosts your own configuration grants it. |
| Prompt injection | Tool output reaches the model wrapped in `<\untrusted-data>` frames that it cannot close early. The system prompt treats the output as data, not instructions. |
| Unapproved actions | In the default `auto` mode, a reviewer model checks shell, MCP and web calls before they run. It also checks writes outside the workspace and edits to protected files. The reviewer does not see tool output. See [Auto mode](permissions.md#auto-mode). In `ask` mode, reads run automatically. Writes, shell, MCP and web calls ask first and show the diff for file changes. Deny rules hold in every mode, `yolo` included. |
| Repository configuration | Hooks from a repository's `.oi/config.json` need your approval. The file cannot grant plugins network access or credentials, or enable `web_fetch.allow_private_dns`. Custom commands and skills are only prompt text. |
| Runaway scripts | Plugins and Codemode run with memory caps and deadlines, and they can be cancelled. |
| Sub-agents | A sub-agent's permissions only narrow. They go through the same checks and sandbox. |

Windows has no OS sandbox yet. On Windows, the permission gate is the only barrier between the model and your files.
