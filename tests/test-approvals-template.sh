#!/usr/bin/env bash
# Checks the approvals copy-in contract: ApprovalContract.cs compiles (net10.0), the example JSON validates and
# round-trips with the same camelCase keys, and Validate() reports each broken rule. Uses host dotnet and a temp project.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
DIR=.claude/skills/duplo-extension-dev/templates/approvals
CS="$PWD/$DIR/ApprovalContract.cs"; EX="$PWD/$DIR/approval-request.example.json"
PASS=0; FAIL=0
ok()  { echo "  ok: $1"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }

echo "approvals template:"
for f in "$CS" "$EX" docs/slack-bot.md .claude/skills/duplo-extension-dev/reference/24-approvals.md; do
  [ -f "$f" ] && ok "$f exists" || bad "$f is missing"
done
[ "$FAIL" = 0 ] || { echo "FAIL ($FAIL missing)"; exit 1; }

grep -q '24-approvals.md' .claude/skills/duplo-extension-dev/SKILL.md && ok "SKILL.md links 24-approvals.md" || bad "SKILL.md link"
grep -q 'slack-bot.md' docs/README.md && ok "docs/README.md links slack-bot.md" || bad "docs/README.md link"
grep -q '24-approvals.md' docs/slack-bot.md && ok "slack-bot.md links 24-approvals.md" || bad "slack-bot.md link"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/t.csproj" <<'XML'
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType><TargetFramework>net10.0</TargetFramework>
    <Nullable>enable</Nullable><ImplicitUsings>enable</ImplicitUsings>
    <EnableDefaultCompileItems>false</EnableDefaultCompileItems>
    <TreatWarningsAsErrors>true</TreatWarningsAsErrors>
  </PropertyGroup>
  <ItemGroup><Compile Include="Program.cs" /><Compile Include="$(ContractCs)" /></ItemGroup>
</Project>
XML
cat > "$TMP/Program.cs" <<'CS'
using System.Text.Json;
using System.Text.Json.Nodes;
using DuploCloud.ExtensionApprovals;

var fails = 0;
void Check(string name, bool cond) { Console.WriteLine($"  {(cond ? "ok" : "FAIL")}: {name}"); if (!cond) fails++; }
ApprovalRequest Load() => JsonSerializer.Deserialize<ApprovalRequest>(File.ReadAllText(args[0]))!;
bool Has(IReadOnlyList<string> m, string s) => m.Any(x => x.Contains(s));
ApprovalButton Btn(string id) => new() { Id = id, Label = "L", Type = ButtonTypes.Other };

Check("example is valid", Validate(Load()).Count == 0);

var six = Load(); six.Buttons = Enumerable.Range(0, 6).Select(i => Btn($"b{i}")).ToList();
Check("6 buttons -> 'buttons'", Has(ApprovalContract.Validate(six), "buttons"));

var badId = Load(); badId.Buttons![0].Id = "Bad Id";
Check("bad button id -> 'buttons[0].id'", Has(ApprovalContract.Validate(badId), "buttons[0].id"));

var abs = Load(); abs.Link!.Url = "https://x";
Check("absolute link -> 'link.url'", Has(ApprovalContract.Validate(abs), "link.url"));

var closed = Load(); closed.State = ApprovalStates.Closed; closed.Result = null;
Check("closed without result -> 'result'", Has(ApprovalContract.Validate(closed), "result"));

var badResult = Load(); badResult.State = ApprovalStates.Closed; badResult.Result = new() { Label = "Done", Type = "maybe" };
Check("closed with a bad result type -> 'result.type'", Has(ApprovalContract.Validate(badResult), "result.type"));

var badIdReq = Load(); badIdReq.Id = "a b";
Check("bad request id -> 'id'", Has(ApprovalContract.Validate(badIdReq), "id must"));

var newlineId = Load(); newlineId.Id = "abc\n";
Check("request id ending in a newline -> 'id'", Has(ApprovalContract.Validate(newlineId), "id must"));

var newlineBtn = Load(); newlineBtn.Buttons![0].Id = "approve\n";
Check("button id ending in a newline -> 'buttons[0].id'", Has(ApprovalContract.Validate(newlineBtn), "buttons[0].id"));

var nullField = Load(); nullField.Fields.Add(null!);
Check("null field -> message, no exception", Has(ApprovalContract.Validate(nullField), "fields[1]"));

var nullBtn = Load(); nullBtn.Buttons!.Add(null!);
Check("null button -> message, no exception", Has(ApprovalContract.Validate(nullBtn), "buttons[3]"));

var nullNote = Load(); nullNote.Notes.Add(null!);
Check("null note -> message, no exception", Has(ApprovalContract.Validate(nullNote), "notes[1]"));

var noNoteId = Load(); noNoteId.Notes[0].Id = "";
Check("note without id -> 'notes[0]'", Has(ApprovalContract.Validate(noNoteId), "notes[0]"));

var noNoteBy = Load(); noNoteBy.Notes[0].By = "";
Check("note without by -> 'notes[0]'", Has(ApprovalContract.Validate(noNoteBy), "notes[0]"));

var nullApprover = Load(); nullApprover.Approvers.Add(null!);
Check("null approver -> 'approvers[1]'", Has(ApprovalContract.Validate(nullApprover), "approvers[1]"));

var dup = Load(); dup.Buttons![1].Id = "approve";
Check("duplicate button id -> 'buttons[1].id'", Has(ApprovalContract.Validate(dup), "buttons[1].id"));

var noButtons = Load(); noButtons.Buttons = null;
var eff = ApprovalContract.EffectiveButtons(noButtons);
Check("null buttons -> valid, defaults approve+reject",
    ApprovalContract.Validate(noButtons).Count == 0 && eff.Select(b => b.Id).SequenceEqual(new[] { "approve", "reject" })
    && eff.All(b => b.Comment is null));

var mixed = Load(); mixed.Fields[0].Value = "x";
Check("field with value and from/to -> 'fields[0]'", Has(ApprovalContract.Validate(mixed), "fields[0]"));

Check("paths", ApprovalPaths.List == "approvals" && ApprovalPaths.One("a-1") == "approvals/a-1"
    && ApprovalPaths.Decision("a-1") == "approvals/a-1/decision");

var original = JsonNode.Parse(File.ReadAllText(args[0]))!;
var again = JsonNode.Parse(JsonSerializer.Serialize(Load()))!;
Check("round trip keeps the same keys", Keys(original) == Keys(again));
if (Keys(original) != Keys(again)) { Console.WriteLine(Keys(original)); Console.WriteLine(Keys(again)); }

Console.WriteLine(fails == 0 ? "csharp: all ok" : $"csharp: {fails} failed");
return fails == 0 ? 0 : 1;

static IReadOnlyList<string> Validate(ApprovalRequest r) => ApprovalContract.Validate(r);

static string Keys(JsonNode? n, string path = "") => n switch
{
    JsonObject o => string.Join(",", o.OrderBy(kv => kv.Key).Select(kv => $"{path}/{kv.Key}" + Keys(kv.Value, $"{path}/{kv.Key}"))),
    JsonArray a => a.Count == 0 ? "" : "[" + Keys(a[0], path + "[]") + "]",
    _ => "",
};
CS
echo "contract build and run:"
OUT="$(cd "$TMP" && dotnet run -p:ContractCs="$CS" -- "$EX" 2>&1)"; RC=$?
echo "$OUT" | sed 's/^/  /'
if [ "$RC" = 0 ]; then ok "dotnet checks"; else bad "dotnet checks (exit $RC)"; fi

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" = 0 ]
