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

A finished guide for a notes extension:

````markdown
# Example notes

Keeps short notes for a workspace. Use it to find, read, add and update notes, for example which notes a colleague owns.

## When to use

Use it when the question is about notes in this workspace. Do not use it for tickets or files.

## Rules

- A list covers one workspace. Say which workspace you searched.
- A change replaces the whole `spec`. Read the note, change the field, and send the full `spec` back with the
  `version` you read. A stale version is refused.
- Valid `status` values are `open` and `done`.
- In a command that changes data, write the full path in the call itself, as below.

## Workflows

Mark a note done:

1. List the notes with `GET …/extensions/example-notes` and find the one you want. Note its `id`.
2. Read it, change `status`, and send the full `spec` back:

```
curl -fsS -H "Authorization: Bearer $DUPLO_TOKEN" \
  "$DUPLO_HOST/v1/aiservicedesk/user/data/workspaces/$DUPLO_WORKSPACE_ID/environment/extensions/example-notes/<id>" |
jq '.data | select(.spec) | {version, spec: (.spec + {status: "done"})}' |
curl -fsS -X PATCH -H "Authorization: Bearer $DUPLO_TOKEN" -H "Content-Type: application/json" -d @- \
  "$DUPLO_HOST/v1/aiservicedesk/user/data/workspaces/$DUPLO_WORKSPACE_ID/environment/extensions/example-notes/<id>"
```
````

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
    },
    {
      "method": "PATCH",
      "path": "/v1/aiservicedesk/user/data/workspaces/{workspaceId}/environment/extensions/example-notes/{id}",
      "description": "Change a note. Replaces the whole spec: send all of it, with the version you read.",
      "body": { "spec.status": "open or done." },
      "returns": "data: the note after the change."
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
| `body` | no | Field name to text, for example the allowed values of `status`. A nested field takes a dotted path, such as `spec.status`. The text goes on a plain value or a list of plain values. An unknown field, or a field that holds an object, fails the build. |
| `returns` | no | The response as text. Most methods return `IActionResult`, so the code does not show it. |
| `changesData` | no | Default is true for everything except GET and HEAD. Set it only to override that. |

The build adds the rest from the code: the parameters, the body shape, and `adminOnly` (true when the controller or
method needs the administrator role, or the path is under `/admin/`).

The build fails when:

- the manifest's `id` or `version` is not a plain name (a letter or digit first, then letters, digits, dot, dash and
  underscore), or its `name` is missing;
- the `version` differs only in upper and lower case from a file in `versions/`, on a disk that ignores case, as on macOS;
- the guide has no paragraph after the title, so there is no summary;
- `calls.json` is missing, is not valid JSON, has no `calls`, or has a key it does not know or the same key twice;
- a call has no `method`, `path` or `description`;
- a call is not in the code (the message lists the calls that are), is listed twice, or is answered by more than one
  method;
- the method of a call reads more than one body, or a form and an object without an attribute. Mark a service with
  `[FromServices]` and a form object with `[FromForm]`;
- an enum in a JSON body has a converter other than `JsonStringEnumConverter`, so the code does not show its values;
- a `query` note has no text, names a path parameter, or differs from another only in upper and lower case;
- a `body` note has no text, or names an unknown field, a field that holds an object, a key of a dictionary or free
  JSON, or a field below the third level;
- the project uses the MSBuild property `CustomAfterMicrosoftCommonTargets`. A build with docs sets it, so use an
  `<Import>` in the `.csproj` instead. A referenced project may use it.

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
- Never change or delete the file of an earlier version. People can open the docs of earlier versions, and an old
  install serves its own. The pull request check warns when one changes.
- A fix to released docs needs a new version: bump `manifest.version`, build, commit the new file.
- The file of the current version may change freely until you release. The build uses a fresh file over the committed
  one and warns that the committed one is out of date.

## Rules for what you write

- **The inherited `PATCH` replaces the whole `spec`.** A field that is left out is lost. Tell the agent to read the
  `spec`, change it and send all of it back. This `PATCH` does not check `version`: say that a stale version is refused
  only when your own code checks it.
- **List filters need exact names.** The platform ignores a filter it does not know, so a wrong name returns
  everything with no error. Check each name against the entity.
- **`curl` needs `-g`** when a URL holds `[` and `]`, as in `filters[spec.ownerEmails]`. Without it curl treats them
  as a range and fails.
- **In a command that changes data, write the full path in the call itself**, like
  `"$DUPLO_HOST/v1/aiservicedesk/…/<resource>/<id>"`. Only the variables the agent already has, `$DUPLO_HOST` and
  `$DUPLO_WORKSPACE_ID`, may stand in it. Rules that limit what an agent may change check the text of the command, and
  the person who approves it sees what it changes. Reading commands may use a variable.
- **Text that comes from a person goes through a quoted heredoc into `jq`**, as in
  `jq -Rs '{spec: {text: .}}' <<'END_TEXT' | curl … -d @-`, not between `'…'`. There, a quote in the text breaks the
  command, and the text can run as one. Pick an end word that does not occur in the text: a line that equals it closes
  the heredoc, and the rest runs as commands.
- **Never write secrets or customer data.** Every signed-in person can read the page, and the agent may repeat
  it in an answer. Use made-up examples.
- The docs only inform. They grant nothing, and the server still checks every call.

## Limits

- An extension built by hand inside the platform, without `scripts/build-extension.sh`, does not get the docs yet.
- A build without `agent-docs/guide.md` warns, and builds as before without the address.
