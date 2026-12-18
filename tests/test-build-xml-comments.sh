#!/usr/bin/env bash
# Tests that build-extension.sh ships the entry assembly's XML doc file (only that one) and the template's sample skill.
# Runs a REAL native build of a temp copy of the template against the SDK feed (SDK_VERSION, default 1.1.13).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

PASS=0; FAIL=0
t()   { printf '  %s … ' "$1"; }
ok()  { echo "ok"; PASS=$((PASS+1)); }
bad() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }

ROOT="$PWD"
SDK_VERSION="${SDK_VERSION:-1.1.13}"
TEMPLATE=".claude/skills/duplo-extension-dev/templates/helloworld"
EXT="samples/.test-build-xml-comments"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP" "$EXT"' EXIT

rm -rf "$EXT"; cp -R "$TEMPLATE" "$EXT"
rm -rf "$EXT/dist" "$EXT/backend/obj" "$EXT/backend/bin" "$EXT/frontend/node_modules" "$EXT/frontend/dist"

echo "build: $TEMPLATE against SDK $SDK_VERSION (real build, about 30s)"
env -u ARMDOT_LICENSE_FILE_PATH DUPLO_TARGET=remote DUPLO_HOST=http://stub.invalid DUPLO_TOKEN=t \
  DUPLO_SDK_VERSIONS="$SDK_VERSION" "$ROOT/scripts/build-extension.sh" --native "$EXT" > "$TMP/build.log" 2>&1
RC=$?
ZIP="$EXT/dist/sdk-$SDK_VERSION/agent.zip"

t "the build succeeds and writes the bundle"
[ "$RC" = 0 ] && [ -f "$ZIP" ] && ok || { bad "rc=$RC"; tail -20 "$TMP/build.log"; }

if [ -f "$ZIP" ]; then
  unzip -q -o "$ZIP" -d "$TMP/pkg"
  XML="$TMP/pkg/backend/Duplo.Extension.HelloWorld.xml"

  t "backend/<entry>.xml ships beside the DLL"
  [ -f "$XML" ] && ok || bad "missing $XML"

  t "no other XML file ships in backend/"
  other=$(ls "$TMP/pkg/backend"/*.xml 2>/dev/null | grep -v 'Duplo.Extension.HelloWorld.xml$' || true)
  [ -z "$other" ] && ok || bad "extra XML: $other"

  t "the XML carries the action's summary"
  grep -q 'Returns a greeting' "$XML" 2>/dev/null && ok || bad "summary not in the XML"

  t "the XML names the action's member"
  grep -q 'HelloWorldsController.GetGreeting' "$XML" 2>/dev/null && ok || bad "member not in the XML"

  t "the sample skill ships as skills/helloworld/SKILL.md"
  [ -f "$TMP/pkg/skills/helloworld/SKILL.md" ] && ok || bad "missing skills/helloworld/SKILL.md"

  t "the manifest lists the sample skill folder"
  jq -e '.skills[] | select(.folder == "com.duplocloud.helloworld/0.1.0/skills/helloworld")' \
    "$TMP/pkg/manifest.json" >/dev/null 2>&1 && ok || bad "skills[] has no helloworld entry"
fi

echo; echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" = 0 ]
