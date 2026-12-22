# 24 — Approvals the Slack bot can show

Build this only when asked. It lets your extension hold a request until a person approves it, and lets the
DuploCloud Slack bot show that request as a card in Slack. Your extension owns everything: who may approve, the
state, what each button does, the result. The bot only draws cards and passes a click back as the person who
clicked. Your extension never needs to know Slack exists.

Worked example: the issue reporter (`duploai-issue-reporter`) asks for approval when someone who is not an approver
changes an issue's status or severity.

## Copy in the types

1. Copy [`templates/approvals/ApprovalContract.cs`](../templates/approvals/ApprovalContract.cs) into your backend
   as it is (namespace `DuploCloud.ExtensionApprovals`). Do not edit it.
2. Return `ApprovalRequest` objects from the three calls below.
3. Call `ApprovalContract.Validate(request)` before you return one. It lists each broken rule. The bot skips any
   request that breaks a rule.
4. Test against [`templates/approvals/approval-request.example.json`](../templates/approvals/approval-request.example.json).

## The three calls

Base, for each resource in your manifest (`resources[].restSegment`):

```
/v1/aiservicedesk/user/data/workspaces/{workspaceId}/environment/{restSegment}
```

| Call | Path | Called with |
|---|---|---|
| List waiting requests | `GET {base}/approvals` | the bot's platform token |
| Read one | `GET {base}/approvals/{approvalId}` | the bot's platform token |
| Decide | `POST {base}/approvals/{approvalId}/decision` | the clicking user's own token |

- Answer the usual envelope: `{ "success": true, "data": … }`. `data` is a list for the first call, one request for
  the other two.
- **No approvals in this resource?** Answer `404` on `{base}/approvals`. The bot asks in each workspace it uses:

| Answer to the first question | The bot asks again |
|---|---|
| A list | It keeps polling |
| `403` or `404` | After 10 minutes |
| `401`, `429`, `5xx` or a network error | After 1, 2, 4, 8 and 16 minutes, then every 30 minutes |
| Any other `4xx`, or a `2xx` that is not a list | When the extension version changes |

- List returns only `pending` requests. A request that is no longer listed is read once by the bot and its cards are closed.
- `ApprovalPaths.List`, `ApprovalPaths.One(id)` and `ApprovalPaths.Decision(id)` give the suffixes.

## A request

| Field | Rule |
|---|---|
| `id` | 1–64 characters of `A-Za-z0-9_-`. Unique in your extension. |
| `title` | Required. Shown in bold; cut at 200 characters. |
| `link` | Optional `{ "url", "title" }`: the last line of the card, to open your own page. `url` must start with `/` (the bot adds the portal address; the link is left out if the bot has no portal address). `title` is 1–60 characters; if missing, the bot shows "Open in {extension name}". |
| `fields` | 0–10 rows. Each has `label` and either `from` + `to` (shown `from → to`) or `value`. 100 characters each. |
| `requestedBy` | The requester's email. Shown as a mention. Used with `requestedAt` to find the Slack thread. |
| `requestedAt` | When the request was made (UTC). |
| `approvers` | Emails, shown as mentions. No null items. The bot never checks against it. |
| `state` | `pending` or `closed`. |
| `buttons` | 1–5 buttons. `null` or empty gives the default pair (below). |
| `buttons[].id` | 1–40 characters of `a-z0-9_-`, unique in the request. Sent back on a click. |
| `buttons[].label` | 1–30 characters. |
| `buttons[].type` | `approve` (green), `reject` (red) or `other` (grey). |
| `buttons[].comment` | `none`, `optional`, `required`, or `null` (same as `none`). `null` and `none` show no comment box for that button. |
| `notes` | Comments so far, oldest first: `{ id, by, at, text }`. No null items; `id` and `by` must not be empty. The card shows the last 5; text is cut at 500 characters. |
| `result` | Required when `state` is `closed`: `{ label, type, by?, text? }`. `type` picks the mark: approve ✅, reject 🚫, other ⚪. |

**Default buttons.** When `buttons` is `null` or empty, the bot draws Approve (`id` `approve`, type `approve`) and
Reject (`id` `reject`, type `reject`), both with `comment` null. `ApprovalButton.Defaults` has them.

Example (the file you copy):

```json
{
  "id": "6f0c1a2b3c4d",
  "title": "ISS-12 \"Login page is blank\"",
  "link": { "url": "/ai-suite/issues/builtin/ISS-12", "title": "View issue ISS-12 in Issue reporter" },
  "fields": [ { "label": "Status", "from": "Open", "to": "Resolved" } ],
  "requestedBy": "sam@example.com",
  "requestedAt": "2026-12-21T10:00:00Z",
  "approvers": [ "priya@example.com" ],
  "state": "pending",
  "buttons": [
    { "id": "approve", "label": "Approve", "type": "approve", "comment": "optional" },
    { "id": "reject", "label": "Reject", "type": "reject", "comment": "required" },
    { "id": "comment", "label": "Comment", "type": "other", "comment": "required" }
  ],
  "notes": [ { "id": "n1", "by": "priya@example.com", "at": "2026-12-21T10:05:00Z", "text": "Need the logs first" } ],
  "result": null
}
```

## Decide

```json
POST {base}/approvals/{approvalId}/decision
{ "buttonId": "reject", "comment": "Not reproducible" }
```

- `comment` is sent only for a button whose rule is `optional` (when the box has text) or `required`. The bot
  never sends an empty comment for a `required` button.
- You decide what the button does: close the request, add a note and keep it `pending`, or both.
- Answer with the request after the decision (same shape as read), or an error:

| Status | Meaning | What happens |
|---|---|---|
| `400` | The choice or comment is not accepted. | Your `message` is shown privately to the person who clicked, and the card stays open. |
| `403` | This person may not do that. | Your `message` is shown privately to the person who clicked. |
| `404` | The request is gone. | The cards close and say it no longer exists. |
| `409` | Already decided. | Your `message` is shown privately to the person who clicked, and the bot reads the request and updates every card once. |

- Send errors in the envelope: `{ "success": false, "message": "…" }`. A `404` without it is read as "the extension is
  not loaded right now", and the cards stay open.
- Check who may approve yourself, from the caller's own token. The bot does not.

## What the bot does with it

- It lists your requests every 30 seconds and after each Slack reply. A change made on your own page can take up to
  30 seconds to show in Slack.
- A card goes to the thread of the person who made the request and to the bot's approvals channel.
- A new note appears as one line in the thread and on every card.
- When `state` becomes `closed`, every card loses its buttons and shows `result`.
- Text you send is escaped, so `<!channel>`-style tokens do not ping anyone. Keep it plain.
- The bot only calls your own resource addresses, and reads `id` values only if they match the id rule.

## Checklist

- [ ] `ApprovalContract.cs` copied, `Validate()` run before each response.
- [ ] `GET {base}/approvals` answers the list, or `404` if you have none.
- [ ] Read and decide run as the caller; decide checks the caller may act.
- [ ] A closed request has a `result`.
- [ ] A test loads `approval-request.example.json`.

More about reaching Slack users from an extension: [docs/slack-bot.md](../../../../docs/slack-bot.md).
