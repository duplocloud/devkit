# Working with the Slack bot

The DuploCloud Slack bot lets people use the platform from Slack. An extension can reach those people in three ways.
None of them needs the extension to know Slack exists.

| You want | Use | Needs |
|---|---|---|
| The agent behind the bot to call your extension | MCP tools | `[EndpointName]` on a controller action |
| The agent to follow your steps | Skills | a `skills/` folder in the manifest |
| People in Slack to approve a request your extension holds | Approvals | three paths under your resources |

## MCP tools

Every controller action with `[EndpointName("name")]` becomes an MCP tool. Its name starts with a short form of your
extension id: `list_issues` in `com.duplocloud.issue-reporter` becomes `issue_reporter_list_issues`. Keep the whole
name to 40 characters; a longer one is skipped. An action without `[EndpointName]` is not a tool.

```csharp
[HttpGet("greeting")]
[EndpointName("get_greeting")]
[ReadOnlyForAgent]
public ActionResult<string> GetGreeting([FromQuery] string name = "world") => Ok($"Hello, {name}!");
```

- Write the XML summary and remarks as if for the agent: together they are the tool's description. Use the
  parameter names exactly as they appear in Swagger; the agent's call drops names it does not know.
- Swagger is readable without signing in, so keep secrets out of summaries and remarks.

Which tools ask first:

| Action | Runs without asking |
|---|---|
| `[AgentApproval(Required = true)]` | Never |
| `[AgentApproval(Required = false)]` | Yes |
| Any `GET`, or `[ReadOnlyForAgent]` on another verb | Yes |
| Anything else | Only if a skill in the thread lists the tool in `allowed-tools` |

A `GET` that returns sensitive data needs `[AgentApproval(Required = true)]` to ask. When the bot's "Ask before
sharing" setting is on, every tool asks.

If a change waits for an approver, say so in the response's `message`. The agent sees the body, not the `202` status.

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
