#!/usr/bin/env bash
# Checks when extension-ci.yml deploys: runs the script of its "Check the secrets the deploy needs" step, taken from
# the workflow itself, against each mix of event, host secrets and SDK list, and checks when that step runs and
# that the signing and deploy steps read its output. Usage: ./tests/test-ci-deploy-gate.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
PASS=0; FAIL=0
t()   { printf '  %s … ' "$1"; }
ok()  { echo "ok"; PASS=$((PASS+1)); }
bad() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
WF=.github/workflows/extension-ci.yml
awk '/^      - name: Check the secrets the deploy needs$/ {s=1; next}
     s && /^      - / {exit}
     s && /^        run: \|$/ {r=1; next}
     r {if ($0 != "" && $0 !~ /^          /) exit; sub(/^          /, ""); print}' "$WF" > "$TMP/step.sh"
[ -s "$TMP/step.sh" ] || { echo "FAIL: found no script for the step in $WF"; exit 1; }

# gate <event> <host> <token> <sdk versions>: sets RC, OUT and RUN (the step's run output).
gate() {
  : > "$TMP/output"
  OUT="$(env GITHUB_EVENT_NAME="$1" DUPLO_HOST="$2" DUPLO_TOKEN="$3" DUPLO_SDK_VERSIONS="$4" \
    GITHUB_OUTPUT="$TMP/output" bash -e "$TMP/step.sh" 2>&1)"; RC=$?
  RUN="$(sed -n 's/^run=//p' "$TMP/output")"
}
deploys() { if [ "$RC" = 0 ] && [ "$RUN" = true ]; then ok; else bad "rc=$RC run=$RUN out=$OUT"; fi; }
skips()   { if [ "$RC" = 0 ] && [ -z "$RUN" ] && grep -q '::notice::DUPLO_HOST is not set' <<<"$OUT"; then ok; else bad "rc=$RC run=$RUN out=$OUT"; fi; }
fails()   { if [ "$RC" != 0 ] && [ -z "$RUN" ] && grep -q "::error::Deploying needs $1 set" <<<"$OUT"; then ok; else bad "rc=$RC run=$RUN out=$OUT"; fi; }

echo "ci-deploy-gate:"
t "push with a host deploys a feed build";              gate push https://h tok 1.2.2; deploys
t "push with a host deploys a host build";              gate push https://h tok ''; deploys
t "push with SDK versions and no host skips";           gate push '' '' $'1.1.13\n1.2.2'; skips
t "push with SDK versions and only a token skips";      gate push '' tok 1.2.2; skips
t "push with neither SDK versions nor a host fails";    gate push '' '' ''; fails "DUPLO_HOST DUPLO_TOKEN"
t "a blank SDK list counts as empty";                   gate push '' '' $' \r\n'; fails "DUPLO_HOST DUPLO_TOKEN"
t "push with a host and no token fails";                gate push https://h '' 1.2.2; fails DUPLO_TOKEN
t "manual deploy with no host fails";                   gate workflow_dispatch '' '' 1.2.2; fails "DUPLO_HOST DUPLO_TOKEN"

# step <name>: that step's lines in the workflow.
step() { awk -v n="      - name: $1" '$0 == n {s=1; print; next} s && /^      - / {exit} s' "$WF"; }
t "the check step carries the id the later steps read"
if step "Check the secrets the deploy needs" | grep -qx '        id: deploy'; then ok; else bad "no id: deploy"; fi
t "the check step runs only on a push or a manual deploy"
COND="$(step "Check the secrets the deploy needs" | awk '/^        if:/ {s=1} /^        run:/ {exit} s' | tr -s ' \n' ' ')"
WANT=" if: > steps.guard.outputs.build == 'true' && (github.event_name == 'push' || (github.event_name == 'workflow_dispatch' && inputs.deploy)) "
if [ "$COND" = "$WANT" ]; then ok; else bad "$COND"; fi
for n in "List built bundles" "Deploy all agents (hot-load to DuploCloud)"; do
  t "\"$n\" runs only when the check step says so"
  if step "$n" | grep -q "steps.deploy.outputs.run == 'true'"; then ok; else bad "$(step "$n" | grep -A2 'if:')"; fi
done

echo; echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
