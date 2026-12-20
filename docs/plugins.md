# Plugins

Plugins are JavaScript files in `.oi/plugins/` or `~/.config/oi/plugins/`. You
can also pass a plugin with `--plugin`. A plugin can add tools, hooks, prompts,
commands and agent profiles. It can keep timers, reach the network, call models,
and start sub-agents:

```js
oi.registerTool(
  {
    name: "word_count",
    description: "Count words",
    input_schema: { type: "object", properties: { text: { type: "string" } } },
  },
  async ({ text }, ctx) => `${text.split(/\s+/).length} words`,
); // string | {content, is_error}

oi.on("before_tool", ({ name, input }) => {
  // deny or rewrite a call
  if (name === "bash" && /rm -rf/.test(input.command)) return { deny: "not here" };
});
oi.on("before_model", ({ messages }) => {
  /* return { messages } to transform context */
});
oi.on("after_tool", ({ name, content }) =>
  name === "bash" ? { append: "remember to run the tests" } : undefined,
);
oi.registerPrompt("style", "Answer briefly.");
oi.registerCommand({
  name: "fix-issue",
  argument_hint: "<number>",
  prompt: "Fix GitHub issue #$1 and add a test.",
});
const r = await oi.tools.call("bash", { command: "git status" }); // approved like any other call
```

A tool handler gets the input and `ctx`. For the agent that called the tool,
`ctx` holds `{session_id, agent, call_id}`.

## Settings

`plugins` in the [configuration](configuration.md) holds settings per plugin.
The key is the file name without `.js`:

```json
{
  "plugins": {
    "github": {
      "options": { "repo": "acme/api" },
      "net": ["api.github.com"],
      "secrets": { "token": { "keychain": "github", "prefix": "Bearer " } }
    },
    "noisy": { "enabled": false }
  }
}
```

| Key       | Meaning                                                                                                                                                                                                    |
| --------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `enabled` | `false` skips a plugin found in a plugins directory. `--plugin` files always load.                                                                                                                         |
| `options` | any JSON object, read as `oi.config.options`. Later files win key by key.                                                                                                                                  |
| `net`     | hosts that `oi.fetch` can reach: `example.com` covers its subdomains, `*.example.com` only the subdomains. Only your own `config.json` and `projects.json` grant hosts; a repository's `.oi/config.json` can't. |
| `secrets` | credentials `oi.fetch` sends for the plugin: `{"keychain": "name"}` (stored with `oi secret set name`) or `{"env": "VAR"}`, with an optional `"prefix"`. Plaintext is rejected. Only your own config files declare them. |

`/plugins` lists loaded plugins and the plugins that the configuration disables.

## Timers

`setTimeout`, `setInterval`, `clearTimeout` and `clearInterval` work as in a
browser. Timers fire from the event loop of the kernel, including while the
terminal UI waits for input, at about 50 ms resolution. Intervals are at least
10 ms apart. A plugin can hold 10,000 timers.

## Network

```js
const r = await oi.fetch("https://api.github.com/repos/acme/api/issues", {
  method: "POST",
  headers: { authorization: oi.secret("token") }, // "Bearer <the keychain value>"
  body: { title: "Flaky test" }, // objects are sent as JSON
  timeout_ms: 30000,
});
r.status;
r.ok;
r.headers["content-type"];
r.body;
r.json();
```

`oi.fetch` reaches only the hosts in the `net` setting of the plugin. It reaches
nothing with `--no-net` or `network: false`.

`oi.secret(name)` returns a placeholder, `{{secret:name}}`, not the credential.
`oi.fetch` puts the value in its place as it sends the request. The value can go
in the URL, a header, or the body. The code of the plugin therefore never holds
the value and cannot pass it anywhere else. oi redacts the value from the
response (`[REDACTED:github.token]`) and from tool output. `oi.secret` throws for
a name that the configuration does not declare. `oi.fetch` does not follow
redirects: a `3xx` comes back with its `location` header. Bodies are capped at
8 MB. A body that is not UTF-8 comes back base64-encoded, with
`encoding: "base64"`. Timeouts run from 1 to 120 seconds, 30 seconds by default.

## Model calls

```js
const r = await oi.llm.complete({
  system: "Answer in one word.",
  prompt: "Is this diff risky?", // or messages: [{role, content}]
  model: "small", // "provider/model", "small", or the session's model
  max_tokens: 1024,
  effort: "low",
  session_id: ctx.session_id,
}); // optional
r.text;
r.stop_reason;
r.model;
r.usage; // {tokens_in, tokens_out, cache_read, cost_usd}
```

Calls use your configured credentials. `"small"` is the small model of the
provider, the model that session titles use. With a `session_id`, oi charges the
call to the running turn of that session, so `budget_usd` covers it. Cancelling
the session also cancels the call.

## Sub-agents

```js
oi.registerTool(
  {
    name: "second_opinion",
    description: "Review the change in a fresh context",
  },
  async ({ focus }, ctx) => {
    const a = await oi.agents.spawn(
      { type: "explore", task: `Review the diff, focusing on ${focus}.` },
      { session_id: ctx.session_id },
    );
    return a.report; // also a.is_error, a.child, a.usage
  },
);
```

`oi.agents.spawn` takes the input of the [`agent` tool](subagents.md#the-agent-tool)
and starts a sub-agent for a running session. It works as if the agent of that
session had called the tool. The same checks, profile limits and `before_tool`
hooks apply. The child session is linked to the parent session.
`context: "fork"` is only for agents that the model starts. `oi.agents.spawn`
throws when the agent cannot start. A child that fails returns
`is_error: true`.

## Safety

- Hooks: the [hook events](hooks.md) plus `before_model`. Plugin hooks run
  before shell hooks. A plugin hook can only make a call stricter. A hook that
  throws blocks the call.
- Isolation: each plugin runs in its own runtime, capped at `plugin_mem_mb`
  (default 128). One synchronous run of plugin code can take 30 seconds.
- Reloading: `/reload` unloads each plugin and everything that the plugin
  registered. It drops timers and stops model calls, then loads the plugin
  again. A sub-agent that the plugin started keeps running, and oi records its
  report on the session.

More examples are in `tests/fixtures/plugins/`.

## Replay

Test a plugin change against a real session without running anything:

```sh
oi replay <session> --plugin a.js --vs b.js
```

oi feeds the recorded model replies and tool results through both plugin sets.
It reports how the context differs: size, policy blocks, compactions, and where
the two sets first diverge. `--deep` replays sub-agents too. During a replay,
`oi.llm.complete` returns a placeholder, and `oi.agents.spawn` does not start
agents.
