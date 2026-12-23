# 24 — Approvals the Slack bot can show

Build this only when asked. It lets your extension hold a request until a person approves it, and lets the
DuploCloud Slack bot show that request as a card in Slack. Your extension owns everything: who may approve, the
state, what each button does, the result. The bot only draws cards and passes a click back as the person who
clicked. Your extension never needs to know Slack exists.

## Copy in the types

1. Copy [`templates/approvals/ApprovalContract.cs`](../templates/approvals/ApprovalContract.cs) into your backend
   as it is (namespace `DuploCloud.ExtensionApprovals`). Do not edit it.
2. Return `ApprovalRequest` objects from the three calls below.
3. Call `ApprovalContract.Validate(request)` before you return one. It lists each broken rule. The bot skips a
   request that breaks one; only a bad `link` is left out or cut instead.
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
- **No approvals in this resource?** Answer `404` on `{base}/approvals`.
- List returns only `pending` requests. When a request is no longer listed, the bot reads it and closes its cards if
  it is `closed` or gone.
- `ApprovalPaths.List`, `ApprovalPaths.One(id)` and `ApprovalPaths.Decision(id)` give the suffixes.

The bot asks the extensions in its functional area, in each workspace it uses:

| Answer to the first question | The bot asks again |
|---|---|
| A list | It keeps polling |
| `403` or `404` | After 10 minutes |
| `401`, `429`, `5xx` or a network error | After 1, 2, 4, 8 and 16 minutes, then every 30 minutes |
| Any other `4xx`, or a `2xx` that is not a list | When the extension version changes |

## A request

| Field | Rule |
|---|---|
| `id` | 1–64 characters of `A-Za-z0-9_-`. Unique in your extension. |
| `title` | Required. Shown in bold; cut at 200 characters. |
| `link` | Optional `{ "url", "title" }`: the last line of the card, to open your own page. `url` must start with `/` (the bot adds the portal address; the link is left out if the bot has no portal address). `title` is 1–60 characters; if missing, the bot shows "Open in {extension name}". |
| `fields` | 0–10 rows. Each has `label` and either `from` + `to` (shown `from → to`) or `value`. 100 characters each. |
| `requestedBy` | The requester's email. Shown as a mention. |
| `requestedAt` | When the request was made (UTC). Used with `requestedBy` to find the Slack thread. |
| `approvers` | Emails, shown as mentions. No null items. |
| `state` | `pending` or `closed`. |
| `buttons` | 1–5 buttons. `null` or empty gives the default pair (below). |
| `buttons[].id` | 1–40 characters of `a-z0-9_-`, unique in the request. Sent back on a click. |
| `buttons[].label` | 1–30 characters. |
| `buttons[].type` | `approve` (green), `reject` (red) or `other` (grey). |
| `buttons[].comment` | `none`, `optional`, `required`, or `null` (same as `none`). The card has one comment box, shown when any button is `optional` or `required`. |
| `notes` | Comments so far, oldest first: `{ id, by, at, text }`. No null items; `id` and `by` must not be empty. The card shows the last 5; text is cut at 500 characters. |
| `result` | Required when `state` is `closed`: `{ label, type, by?, text? }`. `type` picks the mark: approve ✅, reject 🚫, other ⚪. |

**Default buttons.** When `buttons` is `null` or empty, the bot draws Approve (`id` `approve`, type `approve`) and
Reject (`id` `reject`, type `reject`), both with `comment` null. `ApprovalButton.Defaults` has them.

## Decide

```json
POST {base}/approvals/{approvalId}/decision
{ "buttonId": "reject", "comment": "Not reproducible" }
```

- `comment` is sent only for a button whose rule is `optional` (when the box has text) or `required`. The bot
  never sends an empty comment for a `required` button.
- You decide what the button does: close the request, add a note and keep it `pending`, or both.
- Answer with the request after the decision (same shape as read), or an error in the envelope:
  `{ "success": false, "message": "…" }`. Your `message` is shown privately to the person who clicked.
- Check who may approve yourself, from the caller's own token. The bot does not.

| Status | Meaning | The cards |
|---|---|---|
| `400` | The choice or comment is not accepted. | Stay open. |
| `403` | This person may not do that. | Stay open. |
| `404` | The request is gone. | The bot reads the request itself. If that is `404` too, they close and say it no longer exists, and your `message` is not shown. |
| `409` | Already decided. | The bot reads the request and updates them all. |

A `404` without the envelope means "the extension is not loaded right now", and the cards stay open.

## What the bot does with it

- It lists your requests every 30 seconds and after each Slack reply. A change made on your own page can take up to
  30 seconds to show in Slack.
- A card goes to the approvals channel. A request made while the bot was answering its requester also gets a card in
  that thread.
- A new note appears as one line in the thread and on every card.
- When `state` becomes `closed`, every card loses its buttons and shows `result`.
- Text you send is escaped, so `<!channel>`-style tokens do not ping anyone. Keep it plain.

## Checklist

- [ ] `ApprovalContract.cs` copied, `Validate()` run before each response.
- [ ] `GET {base}/approvals` answers the list, or `404` if you have none.
- [ ] Decide checks that the caller may act.
- [ ] A closed request has a `result`.
- [ ] A test loads `approval-request.example.json`.

More about reaching Slack users from an extension: [docs/slack-bot.md](../../../../docs/slack-bot.md).
