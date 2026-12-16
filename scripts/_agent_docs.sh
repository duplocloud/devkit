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

# agent_docs_own_import <csproj> <dotnet args…>: prints the import that the project has in the place of ours, if any. It is
# read as the publish sees it, in Release.
agent_docs_own_import() {
  local csproj="$1" own; shift
  own="$(dotnet msbuild "$csproj" --nologo -getProperty:CustomAfterMicrosoftCommonTargets -p:Configuration=Release "$@")" \
    || { echo "$own" >&2; return 1; }
  # MSBuild's own default has this name and normally no file.
  case "$own" in */Custom.After.Microsoft.Common.targets) [ -e "$own" ] || own="" ;; esac
  echo "$own"
}

# agent_docs_prepare <extension-dir> <csproj> <sdk-version>: writes the docs and their controller, and sets AGENT_DOCS_PROPS for the
# publish. Only for build-extension.sh, which has the functions and the other variables that this uses.
agent_docs_prepare() {
  local dir="$1" project sdk_ver="$3" tfm work="$AGENT_DOCS_WORK" targets="$PWD/scripts/agent-docs/AgentDocs.targets"
  # The publish that follows shows the same warnings.
  local own props quiet=(--nologo -v q -clp:ErrorsOnly)
  project="$(basename "$2")"
  # Never empty: bash 3.2 fails on an empty array under set -u.
  AGENT_DOCS_PROPS=(-p:AgentDocsProject=)
  case "$(agent_docs_state "$dir")" in
    none)
      echo "WARNING: no agent-docs/guide.md, so this build has no agent docs (reference/24-agent-docs.md)" | agent_docs_log "$dir"
      return ;;
    template)
      echo "WARNING: agent-docs/guide.md still holds the template's text, so this build has no agent docs (reference/24-agent-docs.md)" \
        | agent_docs_log "$dir"
      return ;;
  esac

  tfm="$(target_framework_for "$sdk_ver")"
  require_dotnet_for "$tfm" "$sdk_ver"
  echo "==> [$sdk_ver] Writing the agent docs"
  props=(-p:TargetFramework="$tfm" -p:DuploSdkVersion="$sdk_ver" -p:DuploObfuscate=false)
  ( cd "$dir/backend" && dotnet restore "$project" "${quiet[@]}" "${props[@]}" ) || return 1
  own="$(cd "$dir/backend" && agent_docs_own_import "$project" "${props[@]}" "${OBFUSCATE_PROPS[@]}")" || return 1
  [ -z "$own" ] || {
    echo "ERROR: $dir: CustomAfterMicrosoftCommonTargets is set to $own, and a build with agent docs replaces it." >&2
    echo "       Use an <Import> in the .csproj instead." >&2
    return 1
  }
  # Not dotnet build, which always prints "Build succeeded".
  ( cd "$dir/backend" && dotnet msbuild "$project" -p:Configuration=AgentDocs -p:OutputPath="$work/bin/" "${quiet[@]}" "${props[@]}" \
      -p:AgentDocsProject="$project" -p:AgentDocsInputs="$work/inputs.txt" -p:CustomAfterMicrosoftCommonTargets="$targets" ) || return 1
  [ -s "$work/inputs.txt" ] || { echo "ERROR: $dir: the compile for the agent docs did not run $targets" >&2; return 1; }
  # The artifacts path keeps bin/ and obj/ out of scripts/.
  dotnet publish scripts/agent-docs/generator/agent-docs.csproj -c Release --artifacts-path "$work/generator" -o "$work/generator/out" \
    "${quiet[@]}" || return 1
  dotnet "$work/generator/out/agent-docs.dll" "$work/inputs.txt" "$dir" "$work" | agent_docs_log "$dir" || return 1

  AGENT_DOCS_PROPS=(-p:CustomAfterMicrosoftCommonTargets="$targets" -p:AgentDocsProject="$project" -p:AgentDocsSource="$work/AgentDocsController.g.cs"
    -p:AgentDocsVersions="$(cd "$dir" && pwd)/agent-docs/versions")
}
