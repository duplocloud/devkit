#!/usr/bin/env bash
# Tests for scripts/agent-docs: the generator writes an extension's docs from its compiled code, and the import
# builds them and their controller into the extension. Needs the .NET SDK, jq and curl. Usage: ./tests/test-agent-docs.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
dotnet --version >/dev/null 2>&1 || { echo "skipped: no dotnet"; exit 0; }

PASS=0; FAIL=0
t()   { printf '  %s … ' "$1"; }
ok()  { echo "ok"; PASS=$((PASS+1)); }
bad() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }

# Without these, MSBuild and the compiler leave processes running after the test.
export MSBUILDDISABLENODEREUSE=1 UseSharedCompilation=false
TMP="$(mktemp -d)"; HOST_PID=""
cleanup() { [ -z "$HOST_PID" ] || { kill "$HOST_PID"; wait "$HOST_PID"; } 2>/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT
TARGETS="$PWD/scripts/agent-docs/AgentDocs.targets"
FIXTURE="$PWD/tests/fixtures/agent-docs"
THINGS='/v1/aiservicedesk/user/data/workspaces/{workspaceId}/environment/extensions/things'
INPUTS="$TMP/inputs.txt"; EXT="$TMP/ext"; WORK="$TMP/work"; DOCS="$EXT/agent-docs/versions/0.2.0.json"

# build_with_import <csproj> <dotnet args…>: builds it in Release with the import.
build_with_import() { dotnet build "$@" -c Release --nologo -v q -p:CustomAfterMicrosoftCommonTargets="$TARGETS"; }

# compile_fixture: compiles a copy of the fixture and writes its DLL and references to $INPUTS.
compile_fixture() {
  mkdir "$TMP/src"; cp -R "$FIXTURE/backend" "$FIXTURE/shared" "$TMP/src/"; rm -rf "$TMP"/src/*/bin "$TMP"/src/*/obj
  build_with_import "$TMP/src/backend/Fixture.csproj" -p:AgentDocsProject=Fixture.csproj -p:AgentDocsInputs="$INPUTS" || return 1
  [ -s "$INPUTS" ] || { echo "the import wrote no inputs"; return 1; } # MSBuild ignores an import that does not exist.
}

# The artifacts path keeps bin/ and obj/ out of the checkout.
build_generator() {
  dotnet build scripts/agent-docs/generator/agent-docs.csproj -c Release --nologo -v q \
    --artifacts-path "$TMP/generator" -o "$TMP/generator/out"
}

build_host() {
  dotnet build tests/fixtures/agent-docs/host/host.csproj -c Release --nologo -v q --artifacts-path "$TMP/host" -o "$TMP/host/out"
}

for step in build_generator compile_fixture build_host; do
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
holds '.calls[1].body | . == {version:"integer", status:"string: One of open, closed.", assigneeEmails:["string"],
         kind:"0 (Small) | 1 (Big)", parent:{version:"integer", status:"string", assigneeEmails:["string"], kind:"0 (Small) | 1 (Big)",
           parent:{version:"integer", status:"string", assigneeEmails:["string"], kind:"0 (Small) | 1 (Big)", parent:"object"}}}'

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

t "a generic [ModelBinder] joins the form"
new_ext; add_call POST /v1/bodies/generic-binder; run; holds '.calls[3].body == {file:"file", thing:{id:"string"}}'

t "a [ModelBinder] without a binder changes nothing: beside a form it fails, and an interface is a service"
new_ext; add_call POST /v1/bodies/plain-binder-interface; run
if [ "$RC" = 0 ] && jq -e '.calls[3] | has("body") | not' "$DOCS" >/dev/null; then
  new_ext; add_call POST /v1/bodies/plain-binder; run
  refused_once "POST /v1/bodies/plain-binder" "thing" "[FromServices]" "[FromForm]" "agent-docs/calls.json"
else bad "rc=$RC err=$ERR docs=$(cat "$DOCS")"; fi

t "a text parameter that cannot be null is required; a list is not"
new_ext; add_call GET /v1/reading/required; add_call GET /v1/reading/oblivious; run
holds '[.calls[3].parameters[] | select(.required) | .name] == ["text","X-Trace","address"]
       and [.calls[4].parameters[].required] == [false]'

t "a type that a text can fill is a query value, not a body"
new_ext; add_call GET /v1/reading/simple; run
holds '(.calls[3] | has("body") | not) and [.calls[3].parameters[] | .in + " " + .name + " " + (.type | tojson)]
       == ["query cursor \"string\"", "query address \"string\"", "query money \"string\"", "query more [\"string\"]"]'

t "bytes without an attribute are the body"
new_ext; add_call POST /v1/reading/bytes; run; holds '.calls[3] | .body == "string" and (has("parameters") | not)'

t "query names: [ModelBinder(Name)], a name as the prefix of an object, and no JSON names"
new_ext; add_call GET '/v1/reading/names/{id}'; run; holds '[.calls[3].parameters[].name] == ["id","q","f.sort","f.max","sort","max"]'

t "form names and values follow model binding, not JSON"
new_ext; add_call POST /v1/reading/form; run
holds '.calls[3].body == {title:"string", given_name:"string", kind:"Small | Big", inner:{id:"string", hidden:"string", at:"string"},
         extra:{id:"string", hidden:"string", at:"string"}}'

t "a binder in a form reads one field, as JSON"
new_ext; add_call POST /v1/reading/json-in-form; add_call POST /v1/reading/generic-binder; run
holds '.calls[3].body == {thing:{renamed_id:"string", at:{value:"integer"}}} and .calls[4].body == {file:"file", part:{id:"string"}}'

t "an override keeps the binder and the field name of its base, unless it has the same attribute itself"
new_ext; add_call POST /v1/reading/base-files; run
holds '.calls[3].body == {files:["file"], resource:{renamed_id:"string", at:{value:"integer"}}}'

t "JSON fields: filled by the constructor, or marked with [JsonInclude]"
new_ext; add_call POST /v1/reading/members; run
holds '.calls[3].body == {filled:{full_name:"string", size:"integer"}, twoConstructors:{open:"string"}, chosen:{name:"string"},
         included:{kept:"string", field:"string", private:"string"}, struct:{open:"integer"}}'

t "enums in JSON are numbers, unless a converter reads names"
new_ext; add_call POST /v1/reading/enums; run
holds '.calls[3].body == {code:"200 (Ok) | 404 (Missing)", level:"Low | very-high", levels:["Low | very-high"],
         byProperty:"Ok | Missing", byGeneric:"Ok | Missing"}'

t "an enum with a converter of its own fails"
new_ext; add_call POST /v1/reading/own-enum; run
refused_once "POST /v1/reading/own-enum" "CodeConverter" "JsonStringEnumConverter" "agent-docs/calls.json"

t "BSON is free JSON"
new_ext; add_call POST /v1/reading/bson; run; holds '.calls[3].body == {document:"object", value:"object"}'

t "a method without a route takes it from the first definition, not from a class between them"
new_ext; add_call GET /v1/routes/original; run; res="$RC$ERR"
new_ext; add_call GET /v1/routes/between; run
if [ "$res" = 0 ] && ! grep -q '^  GET /v1/routes/between' <<<"$ERR"; then refused "not in the code: GET /v1/routes/between."; else bad "$res $ERR"; fi

t "[action] uses [ActionName] as it is written, and drops Async only from a method name"
new_ext; for name in from-base KeptAsync Cut; do add_call GET "/v1/routes/$name"; done; run; holds '.calls | length == 6'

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

t "an id that is not a plain name fails"
res=""
for v in '../x' 'a/b' 'a b' 'a"b' '{id}' '[controller]' '.hidden' $'a\n' ''; do
  new_ext; edit manifest.json --arg v "$v" '.id = $v'; run
  if [ "$RC" != 1 ] || ! grep -q "^ERROR: manifest.json: .*id" <<<"$ERR" || [ -e "$EXT/agent-docs/versions" ] || [ -e "$WORK" ]; then
    res="$res [$v: rc=$RC err=$ERR]"; fi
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

t "a version that differs from a committed file only in case fails where the disk ignores case"
new_ext; edit manifest.json '.version = "1.0.0-RC"'; mkdir "$EXT/agent-docs/versions"; echo old > "$EXT/agent-docs/versions/1.0.0-rc.json"
if [ -e "$EXT/agent-docs/versions/1.0.0-RC.json" ]; then
  run
  if [ "$(cat "$EXT/agent-docs/versions/1.0.0-rc.json")" = old ]; then refused_once "'1.0.0-RC'" "1.0.0-rc.json"; else bad "changed the committed file: $OUT $ERR"; fi
else
  run
  if [ "$RC" = 0 ] && [ "$(cat "$WORK/versions.txt")" = $'1.0.0-rc\n1.0.0-RC' ]; then ok; else bad "rc=$RC err=$ERR versions=$(cat "$WORK/versions.txt")"; fi
fi

# embed <csproj> <out-dir> <dotnet args…>: builds it with the docs of $EXT and the controller in $WORK.
embed() {
  local csproj="$1" out="$2"; shift 2
  build_with_import "$TMP/src/$csproj" -o "$out" -p:AgentDocsProject="$(basename "$csproj")" \
    -p:AgentDocsSource="$WORK/AgentDocsController.g.cs" -p:AgentDocsVersions="$EXT/agent-docs/versions" "$@"
}
# old_version <version>: adds a committed file with bytes that a text reader would change.
old_version() { mkdir -p "$EXT/agent-docs/versions"; printf '\357\273\277{"version": "%s", "text": "caf\303\251"}\r\n' "$1" > "$EXT/agent-docs/versions/$1.json"; }

t "the generated controller compiles with strict settings on both frameworks and language versions"
new_ext; old_version 0.1.0; run
res=""
frameworks="net8.0:disable:12"
[ "$(dotnet --version | cut -d. -f1)" -lt 10 ] || frameworks="$frameworks net8.0:enable:14 net10.0:enable:14 net10.0:disable:12"
for config in $frameworks; do
  IFS=: read -r tfm switch lang <<<"$config"
  # The restore that a build runs first ignores TargetFramework.
  OUT="$(dotnet restore "$TMP/src/shared/Shared.csproj" -p:TargetFramework="$tfm" 2>&1 \
    && embed shared/Shared.csproj "$TMP/strict" --no-restore -p:TargetFramework="$tfm" -p:Nullable="$switch" -p:ImplicitUsings="$switch" \
    -p:LangVersion="$lang" -p:TreatWarningsAsErrors=true -p:GenerateDocumentationFile=true -p:AnalysisMode=All 2>&1)" \
    && grep -qa "AgentDocs_com_2Eexample_2Eagent_2Ddocs_2Dfixture" "$TMP/strict/Shared.dll" || res="$res [$config: $OUT]"
done
if [ -z "$res" ]; then ok; else bad "$res"; fi

t "the folder of the generated source does not change the DLL or the pdb"
mv "$WORK" "$TMP/moved"; res=""
for folder in "$TMP/moved" "$WORK"; do
  rm -rf "$TMP/src/shared/obj"; [ "$folder" = "$TMP/moved" ] || mv "$TMP/moved" "$WORK"
  OUT="$(WORK="$folder" embed shared/Shared.csproj "$TMP/same-$(basename "$folder")" 2>&1)" || res="$OUT"
done
if [ -z "$res" ] && cmp "$TMP/same-moved/Shared.dll" "$TMP/same-work/Shared.dll" && cmp "$TMP/same-moved/Shared.pdb" "$TMP/same-work/Shared.pdb"
then ok; else bad "$res"; fi

t "the import writes no inputs for another project"
if OUT="$(build_with_import "$TMP/src/shared/Shared.csproj" -p:AgentDocsProject=Fixture.csproj -p:AgentDocsInputs="$TMP/other.txt" 2>&1)" \
   && [ ! -e "$TMP/other.txt" ] && grep -q '/Fixture.dll$' <<<"$(head -1 "$INPUTS")"; then ok; else bad "$OUT"; fi

# Two extensions in one host. The second patches an old line, and the two ids differ only in '-' and '_'.
# A file named *.fr.json must not end up in a French satellite assembly.
FIRST="$TMP/first-ext"; SECOND="$TMP/second-ext"
new_ext; printf '\nCafé.\n' >> "$EXT/agent-docs/guide.md"; old_version 0.1.0; run
t "the first extension builds"
if OUT="$(embed backend/Fixture.csproj "$FIRST" 2>&1)"; then ok; else bad "$OUT"; fi
cp -R "$EXT/agent-docs/versions" "$TMP/first-docs"

t "the import adds nothing to a referenced project"
if [ -f "$FIRST/Shared.dll" ] && grep -qa "agent-docs/0.2.0.json" "$FIRST/Fixture.dll" && ! grep -qa "AgentDocs_\|agent-docs/" "$FIRST/Shared.dll"
then ok; else bad "$(ls "$FIRST")"; fi

t "a referenced project keeps the import that it has in the same place"
if grep -qa "kept-own-import" "$FIRST/Shared.dll"; then ok; else bad "Own.targets did not run"; fi

t "an import of the project itself in that place is found, also when only Release has it"
res="$(
  . scripts/_agent_docs.sh
  release="$TMP/src/shared/Release.csproj"
  sed "s/ == ''\">\$(MSB/ == '' and '\$(Configuration)' == 'Release'\">\$(MSB/" "$TMP/src/shared/Shared.csproj" > "$release"
  for csproj in "$TMP/src/shared/Shared.csproj" "$release" "$TMP/src/backend/Fixture.csproj"; do echo "[$(basename "$(agent_docs_own_import "$csproj")")]"; done 2>&1
  grep -c "Configuration)' == 'Release'" "$release"; rm "$release"
)"
if [ "$res" = $'[Own.targets]\n[Own.targets]\n[]\n1' ]; then ok; else bad "$res"; fi

new_ext; edit manifest.json '.id = "com.example.agent-docs_fixture"'; old_version 0.3.0; old_version 0.1.0-rc.fr; run
t "the second extension builds"
if OUT="$(embed backend/Fixture.csproj "$SECOND" 2>&1)"; then ok; else bad "$OUT"; fi

dotnet "$TMP/host/out/host.dll" "$FIRST/Fixture.dll" "$SECOND/Fixture.dll" >"$TMP/host.log" 2>&1 & HOST_PID=$!
for _ in $(seq 1 150); do
  if grep -q '^listening ' "$TMP/host.log" || ! kill -0 "$HOST_PID" 2>/dev/null; then break; fi
  sleep 0.2
done
ADDRESS="$(sed -n 's/^listening //p' "$TMP/host.log")"
t "a host loads both extensions from a stream"
if [ -n "$ADDRESS" ]; then ok; else bad "$(cat "$TMP/host.log")"; fi

# get <id> <path>: STATUS, TYPE and the body in $TMP/body, for the user that $SIGN_IN names.
SIGN_IN="X-Test-User: ann"
get() {
  STATUS="$(curl -s --noproxy '*' --path-as-is --max-time 10 -o "$TMP/body" -w '%{http_code} %{content_type}' -H "$SIGN_IN" \
    "$ADDRESS/v1/aiservicedesk/extensions/$1/agent-docs$2")"
  TYPE="${STATUS#* }"; STATUS="${STATUS%% *}"
}
# serves <file>: the last answer is JSON with exactly the bytes of the file.
serves() { if [ "$STATUS" = 200 ] && [[ "$TYPE" = application/json* ]] && cmp -s "$TMP/body" "$1"; then ok; else bad "$STATUS $TYPE $(cat "$TMP/body")"; fi; }
A=com.example.agent-docs-fixture; B=com.example.agent-docs_fixture

t "all three addresses need a signed-in user"
res=""
for path in "" /versions /versions/0.1.0; do SIGN_IN="X-Nobody: 1" get "$A" "$path"; [ "$STATUS" = 401 ] || res="$res [$path: $STATUS]"; done
if [ -z "$res" ]; then ok; else bad "$res"; fi

t "the docs of the installed version, byte for byte"
get "$A" ""; serves "$TMP/first-docs/0.2.0.json"

t "the docs of an older version, byte for byte"
get "$A" /versions/0.1.0; serves "$TMP/first-docs/0.1.0.json"

t "the list of versions"
echo -n '{"installed":"0.2.0","versions":["0.2.0","0.1.0"]}' > "$TMP/list"; get "$A" /versions; serves "$TMP/list"

t "unknown versions are not found"
res=""
for v in 9.9.9 ..%2F0.1.0 ../0.1.0 0.1.0.json 0.3.0; do get "$A" "/versions/$v"; [ "$STATUS" = 404 ] || res="$res [$v: $STATUS]"; done
if [ -z "$res" ]; then ok; else bad "$res"; fi

t "the second extension serves its own docs, and the manifest's version is the installed one"
get "$B" ""; if [ "$(jq -r '.id + " " + .version' "$TMP/body")" = "$B 0.2.0" ]; then serves "$DOCS"; else bad "$STATUS $(cat "$TMP/body")"; fi

t "its list holds a newer version first, and a version that ends like a language"
echo -n '{"installed":"0.2.0","versions":["0.3.0","0.2.0","0.1.0-rc.fr"]}' > "$TMP/list"; get "$B" /versions; serves "$TMP/list"

t "a version that ends like a language is served"
get "$B" /versions/0.1.0-rc.fr; serves "$EXT/agent-docs/versions/0.1.0-rc.fr.json"

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
