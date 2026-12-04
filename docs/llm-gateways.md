# Using Gemini, GPT and other non-Claude models

The DevKit agent can run on a model that isn't Claude, such as Gemini, GPT or an open-weight model.
To do that, you point it at an **LLM gateway** that serves the model. In `./run.sh` that is option
**3) LLM gateway**. This page explains why a gateway is needed, what you have to set up first, and the
known caveats.

For the variables and flags themselves, see [configuration.md](configuration.md#llm-provider) and the
`--gateway-*` flags in [cli-reference.md](cli-reference.md).

## Why a gateway

The agent speaks one API: the **Anthropic Messages API** (`POST /v1/messages`). Gemini, GPT and the
open-weight models don't, so something has to translate between them. That's the gateway's job. It accepts
Anthropic-style requests, calls the real model with its own provider credentials, and returns the answer
in Anthropic's shape.

DevKit works with **any gateway that exposes an Anthropic-compatible endpoint**, for example OpenRouter,
Bifrost, LiteLLM or Snowflake Cortex. The agent only needs the gateway's base URL, a token if the gateway
needs one, and the model name.

## You bring the gateway

`./run.sh` **does not deploy a gateway**. It connects to one that is already running. Before you pick
option 3, have one of these ready:

| Kind | Examples | Base URL you give `run.sh` |
| --- | --- | --- |
| SaaS | OpenRouter | `https://openrouter.ai/api` |
| Self-hosted, on this machine | Bifrost, LiteLLM | `http://host.docker.internal:<port>` (not `localhost`; see [Caveats](#caveats)) |
| Self-hosted, elsewhere | Bifrost, LiteLLM on a server or cluster | That server's URL |

Make sure the gateway already lists the model you want, and that a direct request to it works, before
you point the agent at it. If the gateway can't reach the model, the agent can't either.

## Gemini example

> **TODO (DUPLOAI-5308):** fill in after the end-to-end run on a DevKit stack. Record the gateway used,
> its real base URL, and the Gemini model id **exactly as that gateway listed it**.

The shape of the command:

```bash
./run.sh --model gateway \
  --gateway-url <gateway base URL, without /v1/messages> \
  --gateway-token <gateway API key; omit if it needs none> \
  --gateway-model <the Gemini model id as the gateway lists it>
```

To answer the menu instead, run `./run.sh`, choose **3**, and give the same three values when it asks.
Copy the model name from the gateway's own model list. Each gateway names models its own way (OpenRouter
prefixes them with the vendor, such as `google/…`), and the agent sends the name through unchanged.

When the run finishes, open a ticket in the portal and send a short prompt. An answer means the agent, the
gateway and the model are connected.

Already running on another provider? Switch in place, without `--reset` or a DB wipe:

```bash
./scripts/switch-llm.sh gateway --gateway-url <url> --gateway-token <token> --gateway-model <model>
```

## Caveats

- **Context window.** The Claude CLI doesn't know the context window of a model id it doesn't recognise,
  and without one, long sessions fail with a 400 instead of compacting. So when you pick the gateway,
  `run.sh` declares one: `CLAUDE_CODE_MAX_CONTEXT_TOKENS=262144`, and compaction at
  `CLAUDE_CODE_AUTO_COMPACT_WINDOW=200000`. If your model's real window is smaller, lower both with
  `--gateway-max-context-tokens` and `--gateway-compact-window`. Keep the compact window below the max.
- **Snowflake Cortex** rejects Claude Code's experimental beta headers with `400 invalid beta flag`.
  Pass `--gateway-disable-betas 1`. OpenRouter, Bifrost and LiteLLM strip those headers themselves and
  don't need it.
- **`localhost` vs `host.docker.internal`.** The agent runs in a container, where `localhost` is the
  container itself. For a gateway running on your machine, use `http://host.docker.internal:<port>`.
  `run.sh` warns if you type `localhost`.
- **Reasoning models count reasoning tokens against `max_tokens`.** At a low limit, a reasoning model can
  use the whole budget thinking and return no text, with `stop_reason` `max_tokens`. If a small test
  request through the gateway comes back empty, retry with a larger `max_tokens` before treating it as a
  failure.
- **Ticket titles don't go through the gateway.** Title generation uses Bedrock, so on a gateway-only
  stack a ticket may get no generated title, and the logs may show an error such as
  `unrecognized_model` for the gateway's model name. The answer in the ticket is what to check. If the
  answer arrived, the gateway path works.
- **One model in the picker.** For a gateway, only the model you supplied is registered
  (`CLAUDE_EXTRA_MODELS` stays blank), because each gateway names models its own way.
- **Knowledge Base uploads still need Bedrock.** Document ingestion uses Bedrock's embedding model,
  whatever LLM the agent runs on. See the [FAQ](faq.md).

## Which gateway

> **TODO (DUPLOAI-5308):** DuploCloud's recommended gateway hasn't been decided yet. If it's Bifrost, this
> depends on the Bifrost 405 fix (DUPLOAI-5229). It may change after the Langfuse gateway spike
> (DUPLOAI-5286).

Until then, any Anthropic-compatible gateway works. As a rule of thumb:

- **OpenRouter** is the quickest start. It's SaaS, there's nothing to run, and it serves many vendors'
  models behind one key.
- **Bifrost** or **LiteLLM** keep traffic and provider keys on infrastructure you control, and LiteLLM
  can also front models on your own cloud account (Bedrock, Vertex AI, Azure).
