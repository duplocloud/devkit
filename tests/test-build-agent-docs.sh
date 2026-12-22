#!/usr/bin/env bash
# Tests for the agent docs steps of scripts/build-extension.sh, run on a copy of samples/helloworld with dotnet, npm and
# curl stubbed, so it needs no network and no .NET. Usage: ./tests/test-build-agent-docs.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

PASS=0; FAIL=0
t()   { printf '  %s … ' "$1"; }
ok()  { echo "ok"; PASS=$((PASS+1)); }
bad() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }

ROOT="$PWD"
EXT="samples/.test-build-agent-docs"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP" "$ROOT/$EXT"' EXIT
mkdir -p "$TMP/bin" "$TMP/sdkfeed"
CALLS="$TMP/calls"
IMPORT="-p:CustomAfterMicrosoftCommonTargets=$ROOT/scripts/agent-docs/AgentDocs.targets"

echo pkg > "$TMP/sdkfeed/Duplocloud.AiHelpdesk.Sdk.1.0.6.nupkg"
( cd "$TMP/sdkfeed" && zip -q "$TMP/sdk.zip" ./*.nupkg )

cat > "$TMP/bin/curl" <<EOF
#!/usr/bin/env bash
out=""; url=""
while [ \$# -gt 0 ]; do case "\$1" in -o) out=\$2; shift ;; http*) url=\$1 ;; esac; shift; done
case "\$url" in
  */sdk-version) printf '{"version":"1.0.6"}' > "\$out"; printf 200 ;;
  */sdk-bundle)  cp "$TMP/sdk.zip" "\$out" ;;
esac
EOF

# dotnet: records each call. The docs compile writes the inputs file, as the import does, unless STUB_NO_INPUTS=1; the
# generator writes its files and one warning, or fails with STUB_GENERATOR_FAILS=1; a publish writes the bundle's DLLs.
# STUB_OWN_IMPORT is the project's own import.
cat > "$TMP/bin/dotnet" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" = --version ] && { echo 10.0.404; exit 0; }
echo "dotnet \$*" >> "$CALLS"
case "\$*" in *-getProperty:*) echo "\${STUB_OWN_IMPORT:-/sdk/Custom.After.Microsoft.Common.targets}"; exit 0 ;; esac
out=""; inputs=""; prev=""
for a in "\$@"; do
  [ "\$prev" = -o ] && out=\$a; prev=\$a
  case "\$a" in -p:AgentDocsInputs=*) inputs=\${a#*=} ;; esac
done
case "\$*" in
  *agent-docs.dll\ *)
    [ "\${STUB_GENERATOR_FAILS:-}" != 1 ] || { echo "ERROR: agent-docs/calls.json: not in the code" >&2; exit 1; }
    [ -f "\$2" ] && mkdir -p "\$3/agent-docs/versions" && echo '{}' > "\$3/agent-docs/versions/0.1.0.json" \
      && echo '// controller' > "\$4/AgentDocsController.g.cs" && echo "WARNING: the docs are long" ;;
  *_sdkbaseline.csproj*) mkdir -p "\$out" && echo dll > "\$out/Duplo.Ai.Common.dll" ;;
  build\ *|msbuild\ *)
    # dotnet build always ends with this summary; dotnet msbuild does not.
    [ "\$1" != build ] || echo "Build succeeded."
    [ "\${STUB_NO_INPUTS:-}" = 1 ] || echo /ext.dll > "\$inputs" ;;
  publish\ Duplo.Extension.HelloWorld.csproj*)
    for a in "\$@"; do case "\$a" in -p:AgentDocsSource=*) [ -f "\${a#*=}" ] || { echo "no controller at \$a" >&2; exit 1; } ;; esac; done
    mkdir -p "\$out" && echo dll > "\$out/Duplo.Ai.Common.dll" && echo dll > "\$out/Duplo.Extension.HelloWorld.dll" ;;
esac
EOF

cat > "$TMP/bin/npm" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "run build" ] && mkdir -p dist && echo js > dist/remoteEntry.js
exit 0
EOF
chmod +x "$TMP/bin/curl" "$TMP/bin/dotnet" "$TMP/bin/npm"
export PATH="$TMP/bin:$PATH"

# run_build <guide: none|template|ready> [env...]: builds a fresh copy of the sample. LOG and RC hold the result.
# OLD_ZIP=1 leaves a bundle of an earlier build in dist/.
run_build() {
  local guide="$1"; shift
  rm -rf "$EXT"; : > "$CALLS"
  cp -R samples/helloworld "$EXT"
  rm -rf "$EXT/dist" "$EXT/backend/obj" "$EXT/backend/bin" "$EXT/frontend/node_modules" "$EXT/frontend/dist"
  [ -z "${OLD_ZIP:-}" ] || { mkdir "$EXT/dist"; echo old > "$EXT/dist/agent.zip"; }
  case "$guide" in
    none) rm -rf "$EXT/agent-docs" ;;
    ready) printf '# Hello world\n\nSays hello.\n' > "$EXT/agent-docs/guide.md" ;;
  esac
  LOG="$(env -u ARMDOT_LICENSE_FILE_PATH -u GITHUB_ACTIONS DUPLO_TARGET=remote DUPLO_HOST=http://stub.invalid DUPLO_TOKEN=t \
    "$@" "$ROOT/scripts/build-extension.sh" --native "$EXT" 2>&1)"; RC=$?
}
fail() { bad "${1:-} rc=$RC calls=$(cat "$CALLS") log=$(tail -8 <<<"$LOG")"; }

compiles()    { grep -E '^dotnet (ms)?build Duplo.Extension.HelloWorld.csproj ' "$CALLS" | grep -v -- -getProperty; }
generators()  { grep 'agent-docs.dll ' "$CALLS"; }
publishes()   { grep '^dotnet publish Duplo.Extension.HelloWorld.csproj ' "$CALLS"; }
# count <text>: how many lines of stdin hold it.
count() { grep -cF -- "$1"; }
# work_dir: the folder the docs compile wrote to.
work_dir() { compiles | sed -nE 's|.* -p:AgentDocsInputs=([^ ]+)/inputs\.txt .*|\1|p'; }
# warns_once <text>: exactly one warning, with the text, and the build as it is without docs.
warns_once() {
  [ "$RC" = 0 ] && [ -f "$EXT/dist/agent.zip" ] && [ "$(count WARNING <<<"$LOG")" = 1 ] && grep WARNING <<<"$LOG" | grep -qF -- "$1" \
    && [ -z "$(compiles)" ] && ! grep -q 'agent-docs\.\|AgentDocsSource' "$CALLS" && [ "$(publishes | wc -l | tr -d ' ')" = 1 ] \
    && [ ! -e "$EXT/agent-docs/versions" ] && ! grep -q CustomAfterMicrosoftCommonTargets "$CALLS"
}

echo "build agent docs:"

t "no guide: one warning that names the guide, no docs steps, the bundle as before"
run_build none
if warns_once agent-docs/guide.md; then ok; else fail; fi

t "template guide: the warning says the guide still holds the template's text"
run_build template
if warns_once "agent-docs/guide.md still holds the template's text"; then ok; else fail; fi

t "on GitHub Actions the warning is an annotation"
run_build none GITHUB_ACTIONS=true
if [ "$RC" = 0 ] && grep -q "^::warning::$EXT.*agent-docs/guide.md" <<<"$LOG" && ! grep -q WARNING <<<"$LOG"; then ok; else fail; fi

t "with a guide: compile, generator, restore, publish, in this order"
run_build ready
order="$(sed -nE -e 's/^dotnet msbuild .* -getProperty.*/look/p' -e 's/^dotnet (ms)?build Duplo.*/compile/p' -e 's/^dotnet publish .*agent-docs\.csproj.*/build-generator/p' \
  -e 's/^dotnet [^ ]*agent-docs\.dll .*/generate/p' -e 's/^dotnet (restore|publish) Duplo.*/\1/p' "$CALLS" | tr '\n' ' ')"
if [ "$RC" = 0 ] && [ -f "$EXT/dist/agent.zip" ] && [ "$order" = "restore look compile build-generator generate restore publish " ]
then ok; else fail "order=$order"; fi

t "the compile is in the AgentDocs configuration, without obfuscation, and writes outside backend/"
if compiles | grep -F -- '-p:Configuration=AgentDocs ' | grep -F -- '-p:DuploObfuscate=false' | grep -F -- '-p:TargetFramework=net8.0' \
     | grep -F -- '-p:AgentDocsProject=Duplo.Extension.HelloWorld.csproj' | grep -qF -- "$IMPORT" \
   && [ "$(work_dir | cut -c1)" = / ] && compiles | grep -qF -- "-p:OutputPath=$(work_dir)/bin/" && [[ "$(work_dir)" != "$ROOT"/* ]]; then ok; else fail; fi

t "the generator is built outside scripts/"
if grep 'agent-docs.csproj' "$CALLS" | grep -F -- "--artifacts-path $(work_dir)/" | grep -qF -- "-o $(work_dir)/"; then ok; else fail; fi

t "only the publish has the docs, with absolute paths"
if publishes | grep -F -- "$IMPORT" \
     | grep -F -- "-p:AgentDocsSource=$(work_dir)/AgentDocsController.g.cs" | grep -F -- '-p:AgentDocsProject=Duplo.Extension.HelloWorld.csproj' \
     | grep -qF -- "-p:AgentDocsVersions=$ROOT/$EXT/agent-docs/versions" && [ "$(count AgentDocsSource < "$CALLS")" = 1 ] \
   && [ "$(count '-p:CustomAfterMicrosoftCommonTargets=/' < "$CALLS")" = 2 ]; then ok; else fail; fi

t "the baseline publish has no AgentDocs property"
if grep _sdkbaseline "$CALLS" | grep -q publish && ! grep _sdkbaseline "$CALLS" | grep -q AgentDocs; then ok; else fail; fi

t "a warning of the generator is shown, and names the extension"
if grep -q "^WARNING: $EXT: the docs are long" <<<"$LOG"; then ok; else fail; fi

t "no temp folder is left"
if [ -n "$(work_dir)" ] && [ ! -e "$(work_dir)" ]; then ok; else fail; fi

t "a warning of the generator is an annotation on GitHub Actions"
run_build ready GITHUB_ACTIONS=true
if [ "$RC" = 0 ] && grep -q "^::warning::$EXT: the docs are long" <<<"$LOG" && ! grep -q WARNING <<<"$LOG"; then ok; else fail; fi

t "two SDK versions: one compile and one generator run, with the newest, and both publishes have the docs"
run_build ready DUPLO_SDK_VERSIONS=1.0.10,1.0.9
if [ "$RC" = 0 ] && [ "$(compiles | wc -l | tr -d ' ')" = 1 ] && [ "$(generators | wc -l | tr -d ' ')" = 1 ] \
   && compiles | grep -qF -- '-p:DuploSdkVersion=1.0.10 ' && [ "$(publishes | count "-p:AgentDocsSource=$(work_dir)/")" = 2 ] \
   && [ -f "$EXT/dist/sdk-1.0.9/agent.zip" ] && [ -f "$EXT/dist/sdk-1.0.10/agent.zip" ]; then ok; else fail; fi

t "the compile uses the framework of the newest SDK"
run_build ready DUPLO_SDK_VERSIONS=1.2.0,1.1.9
if [ "$RC" = 0 ] && compiles | grep -F -- '-p:DuploSdkVersion=1.2.0 ' | grep -qF -- '-p:TargetFramework=net10.0 '; then ok; else fail; fi

t "a pre-release is older than its release"
run_build ready DUPLO_SDK_VERSIONS=1.2.0,1.2.0-rc.1
if [ "$RC" = 0 ] && compiles | grep -qF -- '-p:DuploSdkVersion=1.2.0 '; then ok; else fail; fi

t "a pre-release of a newer version is the newest"
run_build ready DUPLO_SDK_VERSIONS=1.3.0-rc.1,1.2.0
if [ "$RC" = 0 ] && compiles | grep -qF -- '-p:DuploSdkVersion=1.3.0-rc.1 '; then ok; else fail; fi

t "a failing generator fails the build, with no bundle and no temp folder left"
run_build ready STUB_GENERATOR_FAILS=1
if [ "$RC" = 1 ] && grep -q "ERROR: agent-docs/calls.json" <<<"$LOG" && [ -z "$(find "$EXT/dist" -name agent.zip 2>/dev/null)" ] \
   && [ -z "$(publishes)" ] && [ -n "$(work_dir)" ] && [ ! -e "$(work_dir)" ]; then ok; else fail; fi

t "a compile that worked prints no summary above the generator's error"
if ! grep -q "Build succeeded" <<<"$LOG"; then ok; else fail; fi

t "a failing generator leaves no bundle of an earlier build"
OLD_ZIP=1 run_build ready STUB_GENERATOR_FAILS=1
if [ "$RC" = 1 ] && [ ! -e "$EXT/dist/agent.zip" ]; then ok; else fail; fi

t "a compile that wrote no inputs fails the build and says why"
run_build ready STUB_NO_INPUTS=1
if [ "$RC" = 1 ] && grep -q "^ERROR: $EXT.*AgentDocs.targets" <<<"$LOG" && [ -z "$(generators)" ] && [ -z "$(publishes)" ]
then ok; else fail; fi

t "a project with an import of its own in that place fails before the compile, and the message says what to use"
run_build ready STUB_OWN_IMPORT=/ext/own.targets
if [ "$RC" = 1 ] && grep -q "^ERROR: $EXT: CustomAfterMicrosoftCommonTargets.*/ext/own.targets" <<<"$LOG" && grep -q '<Import>' <<<"$LOG" \
   && [ -z "$(compiles)" ] && [ -z "$(publishes)" ]; then ok; else fail; fi

t "the import is looked for with the properties of the publish"
if grep -- '-getProperty:CustomAfterMicrosoftCommonTargets ' "$CALLS" | grep -F -- '-p:Configuration=Release ' | grep -F -- '-p:DuploSdkVersion=1.0.6 ' \
   | grep -qF -- '-p:TargetFramework=net8.0 '; then ok; else fail; fi

t "a licensed build: the compile has no license, the publish has the license and the docs, no temp folder is left"
echo k > "$TMP/lic.key"
run_build ready ARMDOT_LICENSE_FILE_PATH="$TMP/lic.key" DUPLO_ARMDOT_DIR="$ROOT/tests/fixtures/armdot-config"
if [ "$RC" = 0 ] && compiles | grep -F -- '-p:DuploObfuscate=false' | grep -vq 'DuploObfuscate=true\|ArmDotLicenseFile' \
   && grep -- -getProperty "$CALLS" | grep -q 'DuploObfuscate=true -p:ArmDotLicenseFile' \
   && publishes | grep -F -- '-p:DuploObfuscate=true' | grep -qF -- '-p:AgentDocsSource=' && [ ! -e "$(work_dir)" ]; then ok; else fail; fi

t "both container launches pass GITHUB_ACTIONS on"
if grep -qF -- '- GITHUB_ACTIONS=${GITHUB_ACTIONS:-}' docker-compose.yml && grep -qF -- '-e "GITHUB_ACTIONS=${GITHUB_ACTIONS:-}"' scripts/_builder.sh
then ok; else bad "docker-compose.yml or scripts/_builder.sh"; fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
