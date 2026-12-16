#!/usr/bin/env bash
# Tests for scripts/agent-docs/generator, which writes an extension's docs from its compiled code.
# Needs the .NET SDK and jq. Usage: ./tests/test-agent-docs.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
dotnet --version >/dev/null 2>&1 || { echo "skipped: no dotnet"; exit 0; }

PASS=0; FAIL=0
t()   { printf '  %s … ' "$1"; }
ok()  { echo "ok"; PASS=$((PASS+1)); }
bad() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
FIXTURE="$PWD/tests/fixtures/agent-docs"
THINGS='/v1/aiservicedesk/user/data/workspaces/{workspaceId}/environment/extensions/things'
INPUTS="$TMP/inputs.txt"; EXT="$TMP/ext"; WORK="$TMP/work"; DOCS="$EXT/agent-docs/versions/0.2.0.json"

# compile_fixture: compiles the fixture and writes its DLL and references to $INPUTS.
compile_fixture() {
  cat > "$TMP/inputs.targets" <<'XML'
<Project>
  <Target Name="WriteAgentDocsInputs" AfterTargets="CoreCompile">
    <WriteLinesToFile File="$(AgentDocsInputs)" Overwrite="true"
                      Lines="@(IntermediateAssembly->'%(FullPath)');@(ReferencePath->'%(FullPath)')" />
  </Target>
</Project>
XML
  cp -R "$FIXTURE/backend" "$TMP/backend"; rm -rf "$TMP/backend/bin" "$TMP/backend/obj"
  dotnet build "$TMP/backend/Fixture.csproj" -c Release --nologo -v q \
    -p:CustomAfterMicrosoftCommonTargets="$TMP/inputs.targets" -p:AgentDocsInputs="$INPUTS"
}

# The artifacts path keeps bin/ and obj/ out of the checkout.
build_generator() {
  dotnet build scripts/agent-docs/generator/agent-docs.csproj -c Release --nologo -v q \
    --artifacts-path "$TMP/generator" -o "$TMP/generator/out"
}

for step in build_generator compile_fixture; do
  t "$step"
  if OUT="$("$step" 2>&1)"; then ok; else bad "$OUT"; echo; echo "passed $PASS, failed $FAIL"; exit 1; fi
done

# new_ext: a fresh copy of the fixture's manifest, guide and calls.
new_ext() { rm -rf "$EXT" "$WORK"; mkdir -p "$EXT"; cp "$FIXTURE/manifest.json" "$EXT/"; cp -R "$FIXTURE/agent-docs" "$EXT/"; }
run() { dotnet "$TMP/generator/out/agent-docs.dll" "$INPUTS" "$EXT" "$WORK" >"$TMP/out" 2>"$TMP/err"; RC=$?; OUT="$(cat "$TMP/out")"; ERR="$(cat "$TMP/err")"; }
# edit <file> <jq args…>: changes a JSON file of the copy in place.
edit() { local f="$EXT/$1"; shift; jq "$@" "$f" > "$TMP/edited" && mv "$TMP/edited" "$f"; }
# add_call <method> <path>: lists one more call in calls.json.
add_call() { edit agent-docs/calls.json --arg m "$1" --arg p "$2" '.calls += [{method:$m, path:$p, description:"x"}]'; }
# refused_once <text…>: refused, with a single line.
refused_once() { if [ "$(wc -l < "$TMP/err" | tr -d ' ')" = 1 ]; then refused "$@"; else bad "not one line: $ERR"; fi; }
# holds <jq filter>: the run passed, printed no error, and the filter is true for the written docs.
holds() {
  if [ "$RC" = 0 ] && [ -z "$ERR" ] && jq -e --arg things "$THINGS" "$1" "$DOCS" >/dev/null; then ok
  else bad "rc=$RC out=$OUT err=$ERR docs=$(cat "$DOCS" 2>/dev/null)"; fi
}
# refused <text…>: the run failed with ERROR and every text, without a stack trace, and wrote nothing.
refused() {
  local text
  for text in "ERROR: " "$@"; do
    grep -qF -- "$text" <<<"$ERR" || { bad "no '$text': rc=$RC out=$OUT err=$ERR"; return; }
  done
  if grep -q '^ *at ' <<<"$ERR"; then bad "stack trace: $ERR"; return; fi
  if [ "$RC" = 1 ] && [ ! -e "$DOCS" ] && [ ! -e "$WORK/versions.txt" ]; then ok; else bad "rc=$RC out=$OUT err=$ERR"; fi
}

new_ext; run
t "top-level fields"
if jq -e --rawfile guide "$EXT/agent-docs/guide.md" '.guide == $guide' "$DOCS" >/dev/null; then
  holds '.formatVersion == 1 and .id == "com.example.agent-docs-fixture" and .name == "Fixture" and .version == "0.2.0"
         and .summary == "Tracks things." and keys_unsorted == ["formatVersion","id","name","version","summary","guide","calls"]'
else bad "guide differs: rc=$RC err=$ERR"; fi

t "only the listed calls, in the order of calls.json"
holds '[.calls[] | .method + " " + .path]
       == ["GET " + $things, "PATCH " + $things + "/{id}", "GET /v1/aiservicedesk/admin/extensions/fixture/settings"]'

t "an inherited call has the parameters of its base and of its route"
holds '.calls[0].parameters | any(. == {name:"workspaceId", in:"path", type:"string", required:true})
       and any(. == {name:"page", in:"query", type:"integer", required:false}) and (map(.name) | index("filters") == null)'

t "query in calls.json adds a parameter"
holds '.calls[0].parameters | any(.name == "filters[kind]" and .in == "query" and .description == "Only this kind.")'

t "body shape"
holds '.calls[1].body | . == {version:"integer", status:"string: One of open, closed.", assigneeEmails:["string"], kind:"Small | Big",
         parent:{version:"integer", status:"string", assigneeEmails:["string"], kind:"Small | Big",
           parent:{version:"integer", status:"string", assigneeEmails:["string"], kind:"Small | Big", parent:"object"}}}'

t "changesData and adminOnly"
holds '[.calls[] | [.changesData, .adminOnly]] == [[false,false],[true,false],[false,true]]'

t "fields without a value are left out, and the rest keep their order"
holds '(.calls[0] | keys_unsorted == ["method","path","description","changesData","adminOnly","parameters","returns"])
       and (.calls[2] | keys_unsorted == ["method","path","description","changesData","adminOnly"])'

t "changesData in calls.json overrides the default"
new_ext; edit agent-docs/calls.json '.calls[1].changesData = false'; run; holds '.calls[1].changesData == false'

t "query in calls.json describes a parameter the code shows"
new_ext; edit agent-docs/calls.json '.calls[0].query = {page:"Starts at 1."}'; run
holds '[.calls[0].parameters[] | select(.name == "page")] == [{name:"page", in:"query", type:"integer", required:false, description:"Starts at 1."}]'

t "a note on a list field goes on its items"
new_ext; edit agent-docs/calls.json '.calls[1].body = {assigneeEmails:"An email."}'; run
holds '.calls[1].body.assigneeEmails == ["string: An email."]'

t "a call matches ignoring case, and keeps the code's spelling"
new_ext; edit agent-docs/calls.json '.calls[2].method = "get" | .calls[2].path |= ascii_upcase'; run
holds '.calls[2].method == "GET" and .calls[2].path == "/v1/aiservicedesk/admin/extensions/fixture/settings"'

t "a file upload"
new_ext; add_call POST "$THINGS/{id}/files"; run; holds '.calls[3].body == {file:"file"}'

t "path rules: constraints, defaults, catch-all, [controller], [action], ~/ and [Route] on a method"
new_ext; add_call GET '/v1/Rules/CleanPath/{id}/{size}/{code}/{rest}'; add_call GET /v1/elsewhere; add_call GET /v1/Rules/split; run
holds '.calls[3].parameters == [{name:"id",in:"path",type:"integer",required:true}, {name:"size",in:"path",type:"string",required:true},
         {name:"code",in:"path",type:"string",required:true}, {name:"rest",in:"path",type:"string",required:true}]'

t "parameter rules: required, renamed, list, header, services and enum"
new_ext; add_call GET /v1/Rules/sources; run
holds '.calls[3].parameters == [{name:"count",in:"query",type:"integer",required:true}, {name:"text",in:"query",type:"string",required:false},
         {name:"must",in:"query",type:"string",required:true}, {name:"q",in:"query",type:"string",required:false},
         {name:"tags",in:"query",type:["string"],required:false}, {name:"X-Trace",in:"header",type:"string",required:false},
         {name:"kind",in:"query",type:"Small | Big",required:false}]'

t "a form body joins its fields and files"
new_ext; add_call POST /v1/Rules/form; run; holds '.calls[3].body == {title:"string", picture:"file", more:["file"]}'

t "an object sent together with files is a field of the form"
new_ext; add_call POST /v1/Rules/with-files; run; holds '.calls[3].body == {files:["file"], thing:{id:"string"}}'

t "shapes of the other types"
new_ext; add_call POST /v1/Rules/shapes; run
holds '.calls[3].body == {renamed_field:"number", flag:"boolean", when:"date-time", key:"string", bytes:"string", map:"object",
         node:"object", things:[{id:"string"}]}'

t "an override that renames a parameter keeps the route, the source and the role of its base"
new_ext; add_call POST /v1/overrides; add_call PUT '/v1/overrides/{key}'; run
holds '(.calls[3] | .body == [{id:"string"}] and .adminOnly == false) and (.calls[4] | .body == [{id:"string"}] and .adminOnly == true)'

t "an override of one overload takes the route of that overload"
new_ext; add_call GET '/v1/overrides/by-number/{value}'; add_call GET '/v1/overrides/by-name/{value}'; run
holds '[.calls[3,4].parameters[0].type] == ["integer","string"]'

t "[FromBody] wins over a body without an attribute"
new_ext; add_call POST /v1/bodies/marked; run; holds '.calls[3].body == {id:"string"}'

t "a call with two bodies fails"
new_ext; add_call POST /v1/bodies/two; run; refused_once "POST /v1/bodies/two" "one, two" "agent-docs/calls.json"

t "a call with [FromBody] and a form file fails"
new_ext; add_call POST /v1/bodies/body-and-file; run; refused_once "POST /v1/bodies/body-and-file" "agent-docs/calls.json"

t "services are not part of the body"
new_ext; add_call POST /v1/bodies/keyed; add_call POST /v1/bodies/file-and-service; run
holds '(.calls[3] | has("body") | not) and .calls[4].body == {file:"file"}'

t "an interface that JSON or a binder can fill is the body"
new_ext; for kind in polymorphic derived converted bound loose-list; do add_call POST "/v1/bodies/$kind"; done; run
holds '[.calls[3:][].body] == [{name:"string"}, {name:"string"}, {name:"string"}, {name:"string"}, ["object"]]'

t "an object without an attribute next to a form file fails"
new_ext; add_call POST /v1/bodies/object-and-file; run
refused_once "POST /v1/bodies/object-and-file" "thing" "[FromServices]" "[FromForm]" "agent-docs/calls.json"

t "nested lists, a list of itself and a key-value pair"
new_ext; add_call POST /v1/bodies/lists; run
holds '.calls[3].body == {menu:[[["object"]]], grid:[[{id:"string"}]], pair:{key:"string", value:{id:"string"}}}'

t "a list of objects in the query gives no parameter"
new_ext; add_call GET /v1/bodies/query-list; run; holds '[.calls[3].parameters[].name] == ["text"]'

t "notes reach nested fields and the items of lists"
new_ext; add_call POST /v1/bodies/nested
edit agent-docs/calls.json '.calls[3].body = {"name":"A.", "spec.status":"B.", "spec.tags":"C.", "spec.deep.status":"D.", "parts.id":"E."}'; run
holds '.calls[3].body | [.name, .spec.status, .spec.tags[0], .spec.deep.status, .parts[0].id]
       == ["string: A.", "string: B.", "string: C.", "string: D.", "string: E."]'

t "a note on an unknown nested field or on an object fails and names the path"
res=""
for path in spec.nope nope.status name.status labels.team parts.nope spec spec.deep parts labels spec.deep.parent; do
  new_ext; add_call POST /v1/bodies/nested; edit agent-docs/calls.json --arg p "$path" '.calls[3].body = {($p):"x"}'; run
  if [ "$RC" != 1 ] || ! grep -q "^ERROR: agent-docs/calls.json: .*'$path'" <<<"$ERR"; then res="$res [$path: rc=$RC err=$ERR]"; fi
done
if [ -z "$res" ]; then ok; else bad "$res"; fi

t "a note below the third level fails and says so"
new_ext; add_call POST /v1/bodies/nested; edit agent-docs/calls.json '.calls[3].body = {"spec.deep.parent.status":"x"}'; run
refused_once "'spec.deep.parent.status'" "three levels"

t "a note on a key of a dictionary fails and says so"
new_ext; add_call POST /v1/bodies/nested; edit agent-docs/calls.json '.calls[3].body = {"labels.team":"x", "spec.labelled.labels.team":"x"}'; run
if [ "$(grep -c "has no fixed fields" <<<"$ERR")" = 2 ]; then refused "'labels.team'" "'spec.labelled.labels.team'"; else bad "rc=$RC err=$ERR"; fi

t "a call that two actions answer fails"
new_ext; add_call GET '/v1/matches/over/{id}'; run; refused_once "GET /v1/matches/over/{id}" "agent-docs/calls.json"

t "one action with the same route twice is one call"
new_ext; add_call GET /v1/matches/same; run; holds '.calls | length == 4'

t "classes that ASP.NET does not serve are left out"
new_ext; add_call GET /v1/nope; run
if grep -q "not-served" <<<"$ERR"; then bad "$ERR"; else refused "GET /v1/nope"; fi

t "adminOnly needs every allowed role to be an administrator"
new_ext; add_call DELETE /v1/Rules/admins; add_call DELETE /v1/Rules/everyone; run
holds '.calls[3].adminOnly == true and .calls[4].adminOnly == false'

t "an unknown call fails and lists the calls that exist"
new_ext; add_call GET /v1/nope; run
if [ "$(grep -cF "PATCH $THINGS/{id}" <<<"$ERR")" = 1 ]; then refused "GET /v1/nope" "agent-docs/calls.json"; else bad "rc=$RC err=$ERR"; fi

t "a misspelled key fails"
new_ext; edit agent-docs/calls.json '.calls[0].returs = "x"'; run; refused "'returs'" "agent-docs/calls.json"

t "a note on a field that does not exist fails"
new_ext; edit agent-docs/calls.json '.calls[1].body = {statuss:"x"}'; run; refused "'statuss'" "agent-docs/calls.json"

t "a note without text fails, in body and in query"
new_ext; edit agent-docs/calls.json '.calls[0].query = {page:null} | .calls[1].body = {status:null}'; run
refused "'page'" "'status'" "agent-docs/calls.json"

t "the same key twice in calls.json fails and is located"
new_ext; sed 's/"status": "One of/"status": "Old.", &/' "$FIXTURE/agent-docs/calls.json" > "$EXT/agent-docs/calls.json"; run
refused_once "calls[1].body.status" "agent-docs/calls.json"

t "query that names a path parameter fails"
new_ext; edit agent-docs/calls.json '.calls[0].query = {workspaceid:"x"}'; run; refused_once "'workspaceid'" "agent-docs/calls.json"

t "query keys that differ only in case fail"
new_ext; edit agent-docs/calls.json '.calls[0].query = {page:"x", Page:"y"}'; run; refused_once "'Page'" "agent-docs/calls.json"

t "a manifest with the same key twice fails"
new_ext; printf '{"id":"a","id":"b","name":"Fixture","version":"0.2.0"}' > "$EXT/manifest.json"; run; refused_once "manifest.json" "id"

t "a manifest that is not an object fails"
new_ext; echo '[]' > "$EXT/manifest.json"; run; refused_once "manifest.json"

t "a missing inputs.txt fails"
new_ext; mv "$INPUTS" "$TMP/kept"; run; mv "$TMP/kept" "$INPUTS"; refused_once "inputs.txt"

t "a missing reference fails and is named"
new_ext; cp "$INPUTS" "$TMP/kept"; grep -v 'Microsoft.AspNetCore.Mvc.Core.dll' "$TMP/kept" > "$INPUTS"; run; mv "$TMP/kept" "$INPUTS"
refused_once "Microsoft.AspNetCore.Mvc.Core"

t "the same call twice fails"
new_ext; edit agent-docs/calls.json '.calls += [.calls[0]]'; run; refused "GET $THINGS" "agent-docs/calls.json"

t "a missing description fails"
new_ext; edit agent-docs/calls.json 'del(.calls[1].description)'; run; refused "description" "agent-docs/calls.json"

t "invalid JSON fails"
new_ext; echo '{ "calls": [' > "$EXT/agent-docs/calls.json"; run; refused "agent-docs/calls.json"

t "a missing calls.json fails"
new_ext; rm "$EXT/agent-docs/calls.json"; run; refused "agent-docs/calls.json"

t "a guide without a paragraph fails"
new_ext; echo '# Fixture' > "$EXT/agent-docs/guide.md"; run; refused "agent-docs/guide.md"

t "a version that is not a safe file name fails"
res=""
for v in "../0.2.0" "0.2.0+build" ".hidden" $'0.2.0\n' ""; do
  new_ext; edit manifest.json --arg v "$v" '.version = $v'; run
  if [ "$RC" != 1 ] || ! grep -q '^ERROR: manifest.json' <<<"$ERR" || [ -e "$EXT/agent-docs/versions" ]; then res="$res [$v: rc=$RC err=$ERR]"; fi
done
if [ -z "$res" ]; then ok; else bad "$res"; fi

t "a summary on two lines becomes one"
new_ext; printf '# Fixture\n\nTracks\nthings.\n\nMore.\n' > "$EXT/agent-docs/guide.md"; run; holds '.summary == "Tracks things."'

t "HTML comments are not the summary"
new_ext; printf '<!-- Note to\n\nthe author. -->\n# Fixture\n\n<!-- More. -->\nTracks things.\n' > "$EXT/agent-docs/guide.md"; run
holds '.summary == "Tracks things."'

t "a long summary is cut with a warning"
new_ext; printf '# Fixture\n\n%0400d\n' 0 > "$EXT/agent-docs/guide.md"; run
if grep -q '^WARNING: .*300' <<<"$OUT"; then holds '.summary | length == 300 and endswith("0…")'; else bad "rc=$RC out=$OUT"; fi

t "large docs warn with their size"
new_ext; printf '\n%025000d\n' 0 >> "$EXT/agent-docs/guide.md"; run
size="$(wc -m < "$DOCS" | tr -d ' ')"
if grep -q "^WARNING: .*$size characters" <<<"$OUT"; then holds '.guide | length > 25000'; else bad "rc=$RC size=$size out=$OUT"; fi

t "the same input twice gives the same bytes and says so"
new_ext; run; first=$OUT; cp "$DOCS" "$TMP/first"; run
if [ "$RC" = 0 ] && cmp -s "$TMP/first" "$DOCS" && grep -q "up to date" <<<"$OUT" && ! grep -q "up to date\|WARNING" <<<"$first" \
   && [ "$(tail -c 1 "$DOCS" | od -An -tx1 | tr -d ' ')" = 0a ]; then ok; else bad "rc=$RC first=$first out=$OUT"; fi

t "an out of date file is rewritten with a warning"
edit agent-docs/versions/0.2.0.json '.summary = "old"'; run
if [ "$RC" = 0 ] && cmp -s "$TMP/first" "$DOCS" && grep -q "^WARNING: .*commit" <<<"$OUT"; then ok; else bad "rc=$RC out=$OUT"; fi

t "versions are listed newest first, and an older file is never changed"
new_ext; mkdir "$EXT/agent-docs/versions"
for v in 0.10.0 0.9.0 0.10.0-rc.1; do echo "old $v" > "$EXT/agent-docs/versions/$v.json"; done; run
if [ "$RC" = 0 ] && [ "$(cat "$WORK/versions.txt")" = $'0.10.0\n0.10.0-rc.1\n0.9.0\n0.2.0' ] \
   && [ "$(cat "$EXT/agent-docs/versions/0.9.0.json")" = "old 0.9.0" ] \
   && [ "$(cat "$EXT/agent-docs/versions/0.10.0.json")" = "old 0.10.0" ]; then ok
else bad "rc=$RC out=$OUT err=$ERR versions=$(cat "$WORK/versions.txt" 2>/dev/null)"; fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
