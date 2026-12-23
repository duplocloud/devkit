# Working with the Slack bot

The DuploCloud Slack bot lets people use the platform from Slack. An extension can reach those people in three ways.
None of them needs the extension to know Slack exists.

| You want | Use | Needs |
|---|---|---|
| The agent behind the bot to call your extension | MCP tools | `[EndpointName]` on a controller action |
| The agent to follow your steps | Skills | a `skills/` folder in the manifest |
| People in Slack to approve a request your extension holds | Approvals | three paths under your resources |

Tools and skills reach a bot only when its functional area is **Selected extensions** and includes yours. Approvals
also work with **Whole platform**.

## MCP tools

Every controller action with `[EndpointName("name")]` becomes an MCP tool. Its name starts with a short form of your
extension id: `list_orders` in `com.example.order-desk` becomes `order_desk_list_orders`. Keep the whole
name to 40 characters; a longer one is skipped, and so is a name already taken. An action without `[EndpointName]` is not a tool.

```csharp
[HttpGet("greeting")]
[EndpointName("get_greeting")]
public ActionResult<string> GetGreeting([FromQuery] string name = "world") => Ok($"Hello, {name}!");
```

- Write the XML summary and remarks as if for the agent: together they are the tool's description. Use the
  parameter names exactly as they appear in Swagger; the agent's call drops names it does not know.
- Swagger is readable without signing in, so keep secrets out of summaries and remarks.
- An existing extension needs the current build script, or its tools have no description. Run
  `./scripts/upgrade_dev_kit.sh` first.

Which tools ask first:

| Action | Runs without asking |
|---|---|
| `[AgentApproval(Required = true)]` | Never |
| `[AgentApproval(Required = false)]` | Yes |
| Any `GET`, or `[ReadOnlyForAgent]` on another verb | Yes |
| Anything else | Only if a skill in the thread lists the tool in `allowed-tools` |

In `allowed-tools`, write `mcp__duplo_extensions__` before the tool name:
`mcp__duplo_extensions__order_desk_list_orders`.

A `GET` that returns sensitive data needs `[AgentApproval(Required = true)]` to ask. When the bot's "Ask before
sharing" setting is on, every extension tool asks.

If a change waits for an approver, say so in the response's `message`. The agent sees the body, not the `202` status.
Put `[AgentApproval(Required = false)]` on such an action. Otherwise the person in the thread is asked first, and then
the approver again.

An existing extension does not have these two attributes yet. Copy `ReadOnlyForAgentAttribute.cs` and
`AgentApprovalAttribute.cs` from the helloworld template's `backend/` folder into its own, and set your
namespace in them.

See the helloworld template (`templates/helloworld/backend/HelloWorldController.cs`) and
[18 — access control](../.claude/skills/duplo-extension-dev/reference/18-access-control.md).

## Skills

A skill is a `SKILL.md` that teaches the agent how to use your extension. List it under `skills` in the manifest and
ship the folder with the extension, as the helloworld template does.

Its skills are added to every new thread, but only those that a persona in the workspace has. The bot's form says so
when none does.

## Approvals

Your extension can hold a request until a person approves it. The bot shows it as a card in Slack, with the buttons you
choose and an optional comment box. The paths, types to copy, request shape and error codes are in
[24 — approvals](../.claude/skills/duplo-extension-dev/reference/24-approvals.md).
