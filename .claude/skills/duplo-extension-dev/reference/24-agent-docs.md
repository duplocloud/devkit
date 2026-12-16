# 24 — Agent docs: tell the AI agent what your extension can do

The AI agent knows an installed extension only by name. Agent docs let the extension describe itself: what it is
for, its rules, and the API calls the agent may use. The extension serves them at one standard address, and they
always match the installed version.

You write two files. The build writes a third.

```
extensions/<name>/agent-docs/
  guide.md              you write it
  calls.json            you write it
  versions/0.13.0.json  the build writes it; you commit it
```

Write both files after the API is settled, before the first build. The hello-world template and sample carry both
files with marker text: replace all of it.

## `guide.md`

About one page of markdown: purpose, when to use the extension, rules, common workflows.

- The first paragraph after the title is the summary. Keep it under 300 characters.
- Delete the `AGENT-DOCS-TEMPLATE` line. While it is there, the build and the pull request check treat the guide as
  missing.
- Keep the docs under 25,000 characters in total. The agent's shell output is cut at about 30,000.

## `calls.json`

The calls the agent may use. The build reads your code for the calls and their parameters, and joins them with this
file by `method` and `path`. Inherited calls, such as listing, have no method of yours to describe, which is why the
descriptions live here.

```json
{
  "calls": [
    {
      "method": "GET",
      "path": "/v1/aiservicedesk/user/data/workspaces/{workspaceId}/environment/extensions/example-notes",
      "description": "List notes, newest first.",
      "query": { "filters[spec.ownerEmails]": "Only notes owned by this email." },
      "returns": "data.items: the notes. data.totalCount: how many there are."
    }
  ]
}
```

| Field | Required | Meaning |
|---|---|---|
| `method` | yes | HTTP method. |
| `path` | yes | The route as the code defines it, with `{name}` for path parameters. |
| `description` | yes | One line: what the call does. Add the rule that matters, for example "Send the version you read." |
| `query` | no | Parameters the code does not show, or a description for one it does. Name to text. |
| `body` | no | Describes body fields by name, for example the allowed values of `status`. |
| `returns` | no | The response as text. Most methods return `IActionResult`, so the code does not show it. |
| `changesData` | no | Default is true for everything except GET and HEAD. Set it only to override that. |

The build adds the rest from the code: the parameters, the body shape, and `adminOnly` (true when the controller or
method needs the administrator role, or the path is under `/admin/`).

The build fails when a call in `calls.json` does not exist in the code (the message lists the calls that do), when a
required field is missing, or when a file is not valid JSON.

## The addresses

All three need a signed-in user. `<id>` is the manifest id.

| Request | Answer |
|---|---|
| `GET /v1/aiservicedesk/extensions/<id>/agent-docs` | Docs of the installed version |
| `GET /v1/aiservicedesk/extensions/<id>/agent-docs/versions` | `{ "installed": "0.15.0", "versions": ["0.15.0", "0.14.0"] }` |
| `GET /v1/aiservicedesk/extensions/<id>/agent-docs/versions/<version>` | Docs of that version, or 404 |

The answer holds `formatVersion`, `id`, `name`, `version`, `summary`, `guide` and `calls`.

## Commit `versions/`

The build writes `agent-docs/versions/<version>.json` and ships every file in that folder in every build.

- Commit the file for the version you release. The pull request check warns when it is missing.
- Never change or delete the file of an earlier version. People open older docs to match an older install, and the
  pull request check warns when one changes.
- A fix to released docs needs a new version: bump `manifest.version`, build, commit the new file.
- The file of the current version may change freely until you release. The build uses a fresh file over the committed
  one and warns that the committed one is out of date.

## Rules for what you write

- **List filters need exact names.** The platform ignores a filter it does not know, so a wrong name returns
  everything with no error. Check each name against the entity.
- **`curl` needs `-g`** when a URL holds `[` and `]`, as in `filters[spec.ownerEmails]`. Without it curl treats them
  as a range and fails.
- **In a command that changes data, write the full address**, like `"$DUPLO_HOST/v1/aiservicedesk/…/<resource>/<id>"`,
  never one built from a variable such as `$BASE/<resource>`. Rules that limit what an agent may change check the text
  of the command, and the person who approves it sees what it changes. Reading commands may use a variable.
- **Never write secrets or customer data.** Every signed-in person can read the page, and the guide can reach logs
  and chat. Use made-up examples.
- The docs only inform. They grant nothing, and the server still checks every call.

## Limits

- An extension built by hand inside the platform, without `scripts/build-extension.sh`, does not get the docs yet.
- A build without `agent-docs/guide.md` warns, and builds as before without the address.
