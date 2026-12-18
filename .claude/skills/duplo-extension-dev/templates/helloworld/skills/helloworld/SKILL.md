---
name: helloworld
description: Greets someone by name through the Hello World extension. Use when the user asks for a hello or a greeting.
allowed-tools: mcp__duplo_extensions__helloworld_get_greeting
---

# helloworld

Call `mcp__duplo_extensions__helloworld_get_greeting` with the person's `name` and reply with the greeting it returns.

The action is marked `[ReadOnlyForAgent]` in the backend, and `allowed-tools` above lets the agent call it without asking.
