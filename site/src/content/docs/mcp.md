---
title: MCP servers
summary: Connect MCP servers, log in with OAuth, and use their tools.
order: 7
---

MCP (Model Context Protocol) is a standard that lets oi connect to external
servers for tools and resources. You add a server to a configuration file,
and the server tools join the model's tool list.

## Configure a server

Add servers to `.oi\mcp.json` in the project, or to
`%USERPROFILE%\.config\oi\mcp.json` for every session. Use `command` for a
stdio server and `url` for a remote server.

```json
{ "servers": {
    "github": { "command": "github-mcp", "args": ["stdio"],
      "env": { "GITHUB_TOKEN": { "keychain": "github" }, "GH_HOST": "github.com" } },
    "docs": { "url": "https://mcp.example.com/mcp",
      "headers": { "X-Api-Key": { "env": "DOCS_KEY" }, "X-Tenant": "acme" } },
    "tracker": { "url": "https://tracker.example.com/mcp",
      "oauth": { "scopes": ["issues:read"] } } } }
```

Rules for servers:

- Secrets in `env` and `headers` must be `{"keychain": "name"}` or
  `{"env": "VAR"}`. A keychain secret comes from `oi secret set name`. A
  plaintext secret is rejected, and oi redacts secret values from output.
- The server catalog loads before the first model step of a turn. The model
  request lists each tool, up to 64 MCP tools. A server that fails to start
  adds a notice, and the turn goes on without it.
- `tool_search` lists plugin and MCP tools again, finds tools past the
  up-front limit, and refreshes a server whose tool list changed.
- A project's servers serve sessions in that project. A session in another
  folder uses that folder's `.oi\mcp.json`. Servers in
  `%USERPROFILE%\.config\oi\mcp.json` serve every session.
- Stdio servers run in the sandbox when the sandbox is on, like `bash`.
  Remote servers must use `https`. Plain `http` works only for localhost.
  `--no-net` turns remote servers off.
- Tool results pass text and images to the model. Other content becomes a
  short placeholder.

## Protocol

oi speaks MCP 2026-07-28. That version uses stateless per-request `_meta`,
`server/discover`, routing headers `Mcp-Method`, `Mcp-Name`, and
`Mcp-Param-*`, `ttlMs` and `cacheScope` caching, Multi Round-Trip Requests,
`subscriptions/listen`, and the `io.modelcontextprotocol/tasks` extension.

oi also falls back to servers that use the legacy handshake. The supported
legacy versions are `2025-11-25`, `2025-06-18`, and `2025-03-26`.

## OAuth

Run `oi mcp login <server>` for a remote server that needs a login. oi opens
the browser and prints the URL. oi checks RFC 9207 `iss` and PKCE S256. oi
then stores the tokens in your keychain and refreshes them when needed.

Client registration follows the MCP 2026-07-28 priority order:

1. `oauth.client_id`: a pre-registered client. Set `oauth.issuer` to pin the
   expected authorization server.
2. `oauth.client_metadata_url`: a Client ID Metadata Document URL that the
   authorization server advertises.
3. Dynamic Client Registration with `application_type: "native"`.

Set `OI_NO_BROWSER=1` to print the URL without opening a browser. If a server
asks for more scopes at runtime (`HTTP 403 insufficient_scope`), run
`oi mcp login <server> --scope "<scopes>"`. The step-up keeps the scopes that
you already granted.

## Commands

```text
oi mcp list                          servers, status and auth
oi mcp login <server> [--scope <s>]  log in with OAuth
oi mcp logout <server>               forget stored tokens
oi mcp resources [server]            list resources
oi mcp read <server> <uri>           read a resource
oi mcp prompts                       list prompts
oi mcp prompt <server> <name> [arg=value ...]
```

MCP prompts are also available in the UI as `/mcp__server__prompt`.

ACP clients can give a session its own servers with `mcpServers`. Those
servers run in the session folder. See
[Integrations](https://github.com/yaffalhakim1/oi/blob/main/docs/integrations.md)
in the repository.
