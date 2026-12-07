# Using Gemini, GPT and other non-Claude models

The DevKit agent can run on a model that isn't Claude, such as Gemini, GPT or an open-weight model.
To do that, you point it at an **LLM gateway** that serves the model. In `./run.sh` that is option
**3) LLM gateway**.

This page covers, in order:

1. [Why a gateway](#why-a-gateway) is needed.
2. [Which gateway](#which-gateway) to use.
3. [You bring the gateway](#you-bring-the-gateway): getting one running, with [Bifrost setup](#set-up-bifrost) as the example.
4. [Connecting the agent](#connect-the-agent-gemini-example), using Gemini as the example.
5. The known [caveats](#caveats).

For the variables and flags themselves, see [configuration.md](configuration.md#llm-provider) and the
`--gateway-*` flags in [cli-reference.md](cli-reference.md).

## Why a gateway

The `claude-code-agent` speaks one API: the **Anthropic Messages API** (`POST /v1/messages`). Gemini, GPT
and the open-weight models don't, so something has to translate between them. That's the gateway's job.

An LLM gateway is a proxy that sits between your applications and one or more model providers (such as
OpenAI, AWS Bedrock or Gemini). It gives you a single API to route, govern and monitor model traffic,
instead of wiring every app to each provider's SDK, request format and API key. For DevKit, the gateway
accepts Anthropic-style requests, calls the real model with its own provider credentials, and returns the
answer in Anthropic's shape.

DevKit works with **any gateway that exposes an Anthropic-compatible endpoint**, for example OpenRouter,
Bifrost, LiteLLM or Snowflake Cortex. The agent only needs three things from it: the gateway's base URL,
a token if the gateway needs one, and the model name.

## Which gateway

The recommended gateway is **[Bifrost](https://docs.getbifrost.ai/overview)**. It runs locally or in
production, and keeps traffic and provider keys on infrastructure you control.

Any other Anthropic-compatible gateway also works. As a rule of thumb:

- **OpenRouter** is the quickest start. It's SaaS, there's nothing to run, and it serves many vendors'
  models behind one key.
- **LiteLLM**, like Bifrost, is self-hosted. It can also front models on your own cloud account
  (Bedrock, Vertex AI, Azure).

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

### Set up Bifrost

1. **Install and start Bifrost.** Use NPX for quick local testing, or Docker for containerized
   deployments.

   Option A, quick start with NPX:

   ```bash
   npx -y @maximhq/bifrost
   ```

   Option B, Docker (recommended for production):

   ```bash
   docker pull maximhq/bifrost
   docker run -p 8080:8080 -v $(pwd)/data:/app/data maximhq/bifrost
   ```

   The `-v $(pwd)/data:/app/data` mount keeps your provider keys, routing rules and logs across container
   restarts, so you don't lose configuration or history when the container is stopped or recreated.

2. **Configure it in the web dashboard.** Add your provider keys and the models you want to serve. See
   the [Bifrost documentation](https://docs.getbifrost.ai/overview) for guidance.

3. **Note the base URL for `run.sh`.** For Bifrost on this machine on port 8080, that is
   `http://host.docker.internal:8080`. A local Bifrost needs no token.

## Connect the agent: Gemini example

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

- **`localhost` vs `host.docker.internal`.** The agent runs in a container, where `localhost` is the
  container itself. For a gateway running on your machine, use `http://host.docker.internal:<port>`.
  `run.sh` warns if you type `localhost`.
- **One model in the picker.** For a gateway, only the model you supplied is registered
  (`CLAUDE_EXTRA_MODELS` stays blank), because each gateway names models its own way.
- **Knowledge Base uploads still need Bedrock.** Document ingestion uses Bedrock's embedding model,
  whatever LLM the agent runs on. See the [FAQ](faq.md).
