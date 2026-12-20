# Codemode

`codemode` runs a JavaScript snippet for the model. The snippet chains tool calls in place of one call per step:

```js
const files = (await tools.bash({ command: "git ls-files '*.ts'" })).split("\n");
for (const f of files.slice(0, 20)) console.log(f, (await tools.read({ path: f })).length);
return await tools.mcp__github__list_issues({ state: "open" });
```

- Each script runs in a fresh isolate, which is a separate JavaScript runtime. The isolate has no filesystem or network access of its own.
- Every tool call inside the script is approved and recorded as a normal call.
- The memory limit is 64 MB. The total time limit is 60 s (`codemode_mem_mb`, `codemode_timeout_ms`).
