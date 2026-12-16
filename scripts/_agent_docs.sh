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
