# Working with the Slack bot

The DuploCloud Slack bot lets people use the platform from Slack. An extension can reach those people in three ways.
None of them needs the extension to know Slack exists.

| You want | Use | Needs |
|---|---|---|
| The agent behind the bot to call your extension | MCP tools | `[EndpointName]` on a controller action |
| The agent to follow your steps | Skills | a `skills/` folder in the manifest |
| People in Slack to approve a request your extension holds | Approvals | three paths under your resources |

## MCP tools

Every controller action with `[EndpointName("name")]` becomes an MCP tool named `name`. The agent behind the bot
(and any other agent in a workspace) can call it.

```csharp
[HttpGet("greeting")]
[EndpointName("get_greeting")]
[ReadOnlyForAgent]
public ActionResult<string> GetGreeting([FromQuery] string name = "world") => Ok($"Hello, {name}!");
```

- Write the XML summary as if for the agent: it is the tool's description.
- `[ReadOnlyForAgent]` lets the tool run without asking. Anything else asks first, unless you set
  `[AgentApproval(Required = false)]`.
- If a tool may answer `202` because a change waits for an approver, say so in its description, so the agent tells
  the person.

See the helloworld template (`templates/helloworld/backend/HelloWorldController.cs`) and
[18 — access control](../.claude/skills/duplo-extension-dev/reference/18-access-control.md).

## Skills

A skill is a `SKILL.md` that teaches the agent how to use your extension. List it under `skills` in the manifest and
ship the folder with the extension, as the helloworld template does.

- When a bot's functional area includes your extension, its skills are added to every new thread.
- A skill reaches a thread only if a persona in the workspace has it. The bot's form says so when none does.

## Approvals

Your extension can hold a request until a person approves it, and the bot shows it as a card in Slack, with the
buttons you choose and an optional comment box. Your extension decides everything; the bot draws and passes clicks on.

You serve three paths under each resource that has approvals:

```
GET  {base}/approvals
GET  {base}/approvals/{approvalId}
POST {base}/approvals/{approvalId}/decision
```

Types to copy, the request shape, buttons, comment rules and error codes are in
[24 — approvals](../.claude/skills/duplo-extension-dev/reference/24-approvals.md). The issue reporter is the worked
example.
