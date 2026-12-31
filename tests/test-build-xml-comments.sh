#!/usr/bin/env bash
# Tests that build-extension.sh ships the entry assembly's XML doc file (only that one) and the template's sample skill,
# and that doc-comment warnings never fail a warnings-as-errors build.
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
EXT2="samples/.test-build-xml-comments-twae"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP" "$EXT" "$EXT2"' EXIT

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

# A copy of the template that treats warnings as errors, keeps CS0169 muted in its own NoWarn, and carries a
# malformed /// comment and one of each other doc-comment mistake. EXTRA_CODE adds one more line to the class file.
twae_build() {
  rm -rf "$EXT2"; cp -R "$TEMPLATE" "$EXT2"
  rm -rf "$EXT2/dist" "$EXT2/backend/obj" "$EXT2/backend/bin" "$EXT2/frontend/node_modules" "$EXT2/frontend/dist"
  sed -i.bak 's|<Nullable>enable</Nullable>|<Nullable>enable</Nullable><TreatWarningsAsErrors>true</TreatWarningsAsErrors><NoWarn>$(NoWarn);CS0169</NoWarn>|' \
    "$EXT2/backend/Duplo.Extension.HelloWorld.csproj" && rm -f "$EXT2/backend/Duplo.Extension.HelloWorld.csproj.bak"
  printf '<x><y></x>' > "$EXT2/backend/BadDoc.xml"
  cat > "$EXT2/backend/DocProbe.cs" <<CS
namespace Duplo.Extension.HelloWorld;
/// <summary>Malformed <b> comment</summary>
internal sealed class DocProbe { private int _unused; ${EXTRA_CODE:-}
/// <summary><paramref name="nope"/> <typeparamref name="Q"/> <see cref="Not A Name("/></summary>
/// <typeparam name="T">t</typeparam><typeparam name="X">x</typeparam>
public void G<T, U>() {
/// misplaced
}
/// <typeparam name="T">t</typeparam><typeparam name="T">t</typeparam>
/// <param name="a">a</param><param name="a">a</param>
public void H<T>(int a) { }
/// <summary><see cref="Nope"/> <see cref="H(Nope)"/> <see cref="DocProbe.explicit operator Nope(DocProbe)"/></summary>
/// <param name="a">a</param><param name="nope">n</param>
public void I(int a, int b) { }
/// <include file="Missing.xml" path="//x"/><include path="//x"/><include file="BadDoc.xml" path="//x"/>
public static explicit operator int(DocProbe d) => 1; }
/// <summary><see cref="T"/></summary>
internal sealed class DocProbe<T> { }
CS
  env -u ARMDOT_LICENSE_FILE_PATH DUPLO_TARGET=remote DUPLO_HOST=http://stub.invalid DUPLO_TOKEN=t \
    DUPLO_SDK_VERSIONS="$SDK_VERSION" "$ROOT/scripts/build-extension.sh" --native "$EXT2" > "$TMP/build2.log" 2>&1
  RC2=$?
}

echo "warnings as errors:"
twae_build
t "TreatWarningsAsErrors with a malformed /// comment still builds, and the project's own NoWarn (CS0169) is kept"
[ "$RC2" = 0 ] && [ -f "$EXT2/dist/sdk-$SDK_VERSION/agent.zip" ] && ok || { bad "rc=$RC2"; grep -E 'error|warn' "$TMP/build2.log" | head -5; }

EXTRA_CODE='void M() { int z = 1; }' twae_build
t "a warning outside the doc-comment set (CS0219) still fails a TreatWarningsAsErrors build"
[ "$RC2" != 0 ] && grep -q 'CS0219' "$TMP/build2.log" && ok || bad "rc=$RC2, CS0219 not reported"

echo; echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" = 0 ]
