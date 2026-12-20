# Providers

Models are named `provider/model`, such as `anthropic/claude-opus-5-5` or
`openai/gpt-6.2-sol`. A bare model id resolves to its first-party provider. Run
`oi models [query]` to search the catalog.

Anthropic, OpenAI, Google, DeepSeek, OpenCode Zen, OpenRouter, Ollama and LM
Studio are built in and work offline. This fork ships no remote catalog, so
models outside those providers need a catalog URL in the same format. Set
`OI_MODELS_URL` to a models.dev mirror or your own feed. oi caches the feed,
revalidates it at most once an hour, and updates it with `oi models --refresh`.
`OI_OFFLINE=1` turns fetching off. Providers that need an account-specific URL
(Azure, Bedrock, Vertex, Cloudflare) are not in a catalog. Add them as custom
providers.

## API keys

Run `/provider` in the UI, or `oi secret set <provider>`. The key is stored in
your OS keychain.

On a machine without a keychain (a container, a VM, or a server with no secret
service), oi stores the key in `~/.local/share/oi/secrets.json` instead. Only
your user can read that file. oi tells you when it uses the file. Sign-ins and
`{"keychain": "name"}` references use the same file there. Set
`OI_KEYCHAIN_FILE=<path>` to always use a file of your choice.

oi also reads the usual environment variable of each provider, such as
`GEMINI_API_KEY`. Precedence is configuration first, then the environment, then
the keychain.

- Ollama and LM Studio on localhost need no key.
- OpenCode Zen without a key uses its free tier. That tier allows free models
  only.

## Subscriptions

A ChatGPT or Grok subscription works instead of an API key:

| Provider | Sign in | Plans |
|---|---|---|
| `codex` | `oi login codex` | ChatGPT Plus, Pro, Business, Enterprise or Edu |
| `grok` | `oi login grok` | SuperGrok or X Premium |

A browser opens for the sign-in. In the UI, run `/login codex`, or pick the
provider in `/provider`. On a remote, SSH, or headless machine without a local
browser redirect, pass `--device`. For example, run `oi login codex --device` or
`oi login grok --device`. oi prints a URL and a one-time code to enter on another
device. `OI_NO_BROWSER=1` only prints the browser login URL.

```sh
oi login codex              # or `oi login codex --device` over SSH / headless
oi -m codex/gpt-6.2-sol
oi login            # which subscriptions are signed in
oi usage            # the ChatGPT plan's limits and when they reset
oi logout codex
```

The sign-in fetches the models that your plan includes. `oi models --refresh`
fetches them again. Calls bill your plan, so the turn footer shows no cost. When
a usage limit is reached, the error says so, and `oi usage` shows when the limit
resets.

The tokens are stored in your OS keychain as `login:codex` and `login:grok`. oi
refreshes the tokens before they expire. A refresh token works only once, so a
lock keeps two oi processes from refreshing at the same time. These are the
public sign-in clients of the Codex and Grok CLIs.

Claude Pro/Max and Copilot subscriptions are not supported.

## Custom providers

Add any OpenAI-, Anthropic-, or Gemini-compatible server under `providers` in
the configuration:

```json
{ "model": "vllm/qwen3-coder",
  "providers": { "vllm": { "api": "openai-completions", "base_url": "http://gpu:8000/v1",
      "api_key": { "env": "VLLM_KEY" }, "headers": { "X-Team": "infra" },
      "models": { "qwen3-coder": { "context": 262144, "max_output": 32768, "reasoning": true,
                                   "cost": { "input": 0.5, "output": 1.5 } } } } } }
```

- `api` is `anthropic-messages`, `openai-responses`, `openai-completions` or
  `google-generative-ai`.
- A model takes `name`, `context`, `max_output`, `reasoning`, `efforts` (the
  levels it accepts), `temperature` (`false` if it rejects one), `images`,
  `cost` (USD per million tokens: `input`, `output`, `cache_read`,
  `cache_write`), and `fast` (`{"tier": "priority", "factor": 2}`). See
  [Fast mode](#fast-mode). A model also takes its own `api` and `base_url`
  when they differ from the provider's. The oi catalog has the same shape.
- `api_key` is `{"env": "VAR"}` or `{"keychain": "name"}`. oi rejects plaintext
  keys.
- `"cache_control": true` turns on prompt caching for a Claude proxy.

`ANTHROPIC_BASE_URL`, `OPENAI_BASE_URL` and `GOOGLE_GEMINI_BASE_URL` override the
built-in endpoints.

## Switching models

Switch any time with `/model` or `-m`, even mid-session. History carries over.
oi never sends the hidden reasoning of one model to another. `oi -c` resumes on
the model that the session last used.

Effort (`/effort`, `--effort`) is clamped to the levels that each model
supports.

## Fast mode

Fast mode (`/fast`, `--fast`, `"fast": true`) runs the same model faster at
premium pricing, where the provider serves it. The oi catalog lists each
model's faster tier per provider, from models.dev, the way OpenCode reads it. oi
asks for the tier in the words of the provider:

| Where | Request |
|---|---|
| Messages API (`anthropic`, OpenCode Zen's Claude), tier `fast` | `speed: "fast"` |
| OpenAI-style APIs (`openai`, `xai`, OpenCode Zen's GPT, ...), tier `priority` | `service_tier: "priority"` |
| `vercel` (AI Gateway) | `providerOptions.gateway.serviceTier: "priority"` |
| `codex` (ChatGPT plans) | `service_tier: "priority"`: faster use of the plan's limits |

OpenRouter lists no faster tiers, so oi sends nothing there. oi also sends
nothing to a model whose catalog entry lists no tier. A custom provider's model
gets fast mode from its `fast` entry. oi charges the premium (the tier's
`factor`, 2x when none is listed) only when the provider confirms that the call
ran fast. The provider confirms through `usage.speed`, `service_tier`, or
Vercel's `provider_metadata.gateway`. A request that falls back to standard is
billed as standard.

## Prompt caching

oi keeps the start of every request identical for the whole session, so each
provider can cache it. The turn footer shows how much was cached:

```
4.0k in / 49 out · 40% cached · $0.0087
```

Set `prompt_cache` to `5m` (default), `1h` for sessions with long pauses between
turns, or `off`.
