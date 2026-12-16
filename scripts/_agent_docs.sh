#!/usr/bin/env bash
# Helpers for an extension's agent docs (agent-docs/guide.md). Sourced, defines functions only.

# agent_docs_state <extension-dir>: prints none (no guide), template (the guide still holds the template's
# AGENT-DOCS-TEMPLATE marker) or ready.
agent_docs_state() {
  local guide="$1/agent-docs/guide.md"
  if [ ! -f "$guide" ]; then echo none
  elif grep -q 'AGENT-DOCS-TEMPLATE' "$guide"; then echo template
  else echo ready
  fi
}

# agent_docs_log <extension-dir>: passes lines through, with the extension's name in each warning and, on GitHub
# Actions, each warning as an annotation.
agent_docs_log() {
  local prefix="WARNING: " line
  [ "${GITHUB_ACTIONS:-}" != true ] || prefix="::warning::"
  while IFS= read -r line; do
    case "$line" in
      "WARNING: "*) echo "$prefix$1: ${line#WARNING: }" ;;
      *) echo "    $line" ;;
    esac
  done
}

# agent_docs_prepare <extension-dir> <csproj> <sdk-version> <target-framework>: writes the docs and their controller, and sets
# AGENT_DOCS_IMPORT and AGENT_DOCS_PROPS. Only for build-extension.sh, which has require_dotnet_for and AGENT_DOCS_WORK.
agent_docs_prepare() {
  local dir="$1" project sdk_ver="$3" tfm="$4" work="$AGENT_DOCS_WORK" targets="$PWD/scripts/agent-docs/AgentDocs.targets"
  # The publish that follows shows the same warnings.
  local props quiet=(--nologo -v q -clp:ErrorsOnly)
  project="$(basename "$2")"
  # Never empty: bash 3.2 fails on an empty array under set -u.
  AGENT_DOCS_PROPS=(-p:AgentDocsProject=) AGENT_DOCS_IMPORT=""
  case "$(agent_docs_state "$dir")" in
    none)
      echo "WARNING: no agent-docs/guide.md, so this build has no agent docs (reference/24-agent-docs.md)" | agent_docs_log "$dir"
      return ;;
    template)
      echo "WARNING: agent-docs/guide.md still holds the template's text, so this build has no agent docs (reference/24-agent-docs.md)" \
        | agent_docs_log "$dir"
      return ;;
  esac

  require_dotnet_for "$tfm" "$sdk_ver"
  echo "==> [$sdk_ver] Writing the agent docs"
  props=(-p:TargetFramework="$tfm" -p:DuploSdkVersion="$sdk_ver" -p:DuploObfuscate=false)
  # The import is an environment variable here and in the publish: as a -p: property it would silently replace the value
  # that a project or a referenced one sets itself. Not dotnet build, which always prints "Build succeeded".
  ( cd "$dir/backend" && dotnet restore "$project" "${quiet[@]}" "${props[@]}" \
      && CustomAfterMicrosoftCommonTargets="$targets" dotnet msbuild "$project" -p:Configuration=AgentDocs \
           -p:OutputPath="$work/bin/" "${quiet[@]}" "${props[@]}" -p:AgentDocsProject="$project" -p:AgentDocsInputs="$work/inputs.txt" ) || return 1
  [ -s "$work/inputs.txt" ] || {
    echo "ERROR: $dir: the compile for the agent docs did not run $targets." >&2
    echo "       If the project sets CustomAfterMicrosoftCommonTargets, use an <Import> in the .csproj instead." >&2
    return 1
  }
  # The artifacts path keeps bin/ and obj/ out of scripts/.
  dotnet publish scripts/agent-docs/generator/agent-docs.csproj -c Release --artifacts-path "$work/generator" -o "$work/generator/out" \
    "${quiet[@]}" || return 1
  dotnet "$work/generator/out/agent-docs.dll" "$work/inputs.txt" "$dir" "$work" | agent_docs_log "$dir" || return 1

  AGENT_DOCS_IMPORT="$targets"
  AGENT_DOCS_PROPS=(-p:AgentDocsProject="$project" -p:AgentDocsSource="$work/AgentDocsController.g.cs"
    -p:AgentDocsVersions="$(cd "$dir" && pwd)/agent-docs/versions")
}
