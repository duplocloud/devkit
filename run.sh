#!/usr/bin/env bash
# Interactive, idempotent setup + start for the DuploCloud Agent Dev Kit.
#
#   ./run.sh                       first run gets your license through device sign-in: it prints a one-time
#                                  code, then the page to enter it on (Press Enter opens it when there's a
#                                  browser). Enter the code and confirm your email
#                                  in the browser and the license is picked up automatically; the email you
#                                  confirm becomes your admin login. Then it prompts
#                                  for password/LLM provider and starts everything; later runs are
#                                  silent (no prompts). They also adopt any changed framework defaults
#                                  (image tags/platform) from .env.example, keeping your overrides.
#   ./run.sh --reset               wipe the DB + all configured values (incl. provider credentials) and
#                                  start fresh. This is the ONLY thing that clears credentials from .env —
#                                  normal restarts never touch them; use --reset to switch providers cleanly.
#                                  Your license is left alone: it is not stack state, and DuploCloud issues
#                                  exactly ONE per email address, so there is nothing to gain by discarding it.
#   ./run.sh --reset-license       forget the license too. Prints the JWT first: DuploCloud will NOT issue a
#                                  second one for this address. Restore it with --license <jwt>, or let a later
#                                  run sign in again in the browser, which hands back the same license for the
#                                  same address. A license for ANOTHER address on a studio already set up is
#                                  refused (nothing is stored and the run stops): the studio's admin is the old
#                                  address, so switching needs --reset too, which wipes the studio's data.
#   ./run.sh --license <jwt>       use a license JWT you already have (no licensing call is made). Its email
#                                  claim becomes the admin login.
#   ./run.sh --license <jwt> --password 'pw' --model anthropic --anthropic-key sk-...   non-interactive.
#                                  With -y and no license, a first run still needs the browser step: it prints
#                                  the code and URL (no Enter prompt, no browser) and waits up to the code's
#                                  lifetime (about 15 minutes).
#                                  (--email is still accepted but ignored: the admin email comes from the license.)
#   ./run.sh --model bedrock --aws-access-key-id AKIA... --aws-secret-access-key ... [--aws-session-token ...] [--aws-region us-west-2]
#   ./run.sh --model bedrock-instance-role [--aws-region us-east-1]   Bedrock via this EC2 instance's IAM role (no keys).
#   ./run.sh --model subscription --subscription-token sk-ant-oat01-...   run on your own Claude Code
#                                  subscription instead of a billed API key (mint the token with
#                                  `claude setup-token` on this machine). Local development only: it
#                                  authenticates as you and counts against your Claude Code limits.
#                                  Ticket titles are not generated on this path (title LLM is Bedrock-only).
#   ./run.sh --model gateway --gateway-url https://openrouter.ai/api --gateway-token sk-or-... [--gateway-model anthropic/claude-sonnet-5-5]
#                                  any Anthropic-compatible LLM gateway (OpenRouter, Bifrost, LiteLLM, …). Optional
#                                  Sets a 262144-token context window and a 200000 compact threshold (a gateway
#                                  usually serves model ids the CLI does not know, which otherwise have none);
#                                  override with --gateway-max-context-tokens N / --gateway-compact-window N, and
#                                  see --gateway-disable-betas 1 for Snowflake Cortex (see .env.example).
#
# Already running and just want to switch providers (e.g. Bedrock → an LLM gateway) without wiping the
# DB? Use ./scripts/switch-llm.sh instead of --reset — see its --help.
#
# On an EC2 host the provider prompt first probes whether the instance role can actually invoke Bedrock
# (scripts/detect-bedrock.sh) and, if so, offers that as a third, keyless option.
#
# On completion it has: obtained a license, whose email is your admin login (Licensing__Token in .env),
# pulled+started the stack, minted a permanent admin API token into .env
# (DUPLO_ADMIN_TOKEN), created an 'agent-dev' workspace (EXTENSION_DEV_WORKSPACE_ID), and installed the
# default agents from the registry (DEVKIT_EXTENSIONS). All values persist in .env.
set -euo pipefail
cd "$(dirname "$0")"
ENV=.env
. ./scripts/_runtime.sh          # → $RUNTIME (docker | podman); resolved in preflight
. ./scripts/_provider_gateway.sh
. ./scripts/_provider_subscription.sh
. ./scripts/_studio_api.sh

# ── flags ────────────────────────────────────────────────────────────────────
RESET=0; RESET_LICENSE=0; NONINTERACTIVE=0
F_EMAIL=""; F_PASSWORD=""; F_MODEL=""; F_ANTHROPIC=""; F_LICENSE=""
F_AWS_KEY=""; F_AWS_SECRET=""; F_AWS_TOKEN=""; F_AWS_REGION=""
F_GATEWAY_URL=""; F_GATEWAY_TOKEN=""; F_GATEWAY_MODEL=""
F_GATEWAY_DISABLE_BETAS=""; F_GATEWAY_MAX_CONTEXT=""; F_GATEWAY_COMPACT_WINDOW=""
F_SUBSCRIPTION_TOKEN=""; F_SUBSCRIPTION_MODEL=""
F_STUDIO_TAG=""; F_UI_TAG=""; F_AGENT_TAG=""
while [ $# -gt 0 ]; do
  case "$1" in
    --reset) RESET=1 ;;
    # Independent of --reset: the license is not stack state. Alone it re-licenses this install without
    # touching the DB; together with --reset it makes the wipe total.
    --reset-license) RESET_LICENSE=1 ;;
    --non-interactive|-y) NONINTERACTIVE=1 ;;
    # Accepted and ignored: the license server no longer takes terms_accepted, so there is nothing to
    # accept here. Kept parseable (rather than falling through to "Unknown flag") so an existing scripted
    # invocation doesn't start failing on an upgrade.
    --accept-terms) ;;
    --email) F_EMAIL="$2"; shift ;;
    --password) F_PASSWORD="$2"; shift ;;
    # ${2-} (not $2): with no operand at all, a bare $2 dies at "unbound variable" under `set -u` before
    # the -n test could print the friendly message this check exists for.
    --license) [ -n "${2-}" ] || { echo "--license needs a JWT." >&2; exit 1; }; F_LICENSE="$2"; shift ;;
    --model) F_MODEL="$2"; shift ;;
    --anthropic-key) F_ANTHROPIC="$2"; shift ;;
    --aws-access-key-id) F_AWS_KEY="$2"; shift ;;
    --aws-secret-access-key) F_AWS_SECRET="$2"; shift ;;
    --aws-session-token) F_AWS_TOKEN="$2"; shift ;;
    --aws-region) F_AWS_REGION="$2"; shift ;;
    --subscription-token) F_SUBSCRIPTION_TOKEN="$2"; shift ;;
    --subscription-model) F_SUBSCRIPTION_MODEL="$2"; shift ;;
    --gateway-url) F_GATEWAY_URL="$2"; shift ;;
    --gateway-token) F_GATEWAY_TOKEN="$2"; shift ;;
    --gateway-model) F_GATEWAY_MODEL="$2"; shift ;;
    --gateway-disable-betas) F_GATEWAY_DISABLE_BETAS="$2"; shift ;;
    --gateway-max-context-tokens) F_GATEWAY_MAX_CONTEXT="$2"; shift ;;
    --gateway-compact-window) F_GATEWAY_COMPACT_WINDOW="$2"; shift ;;
    --studio-tag) F_STUDIO_TAG="$2"; shift ;;
    --ui-tag) F_UI_TAG="$2"; shift ;;
    --agent-tag) F_AGENT_TAG="$2"; shift ;;
    -h|--help) sed -n '2,/^[^#]/p' "$0" | grep -E '^#( |$)' | sed 's/^#//'; exit 0 ;;
    *) echo "Unknown flag: $1" >&2; exit 1 ;;
  esac
  shift
done

# ── .env must exist before anything reads it ──────────────────────────────────
# Ahead of the prerequisite checks deliberately: runtime_resolve below reads RUNTIME from .env and then
# memoises its answer for the whole run. Creating .env after that point meant a first run on a box with
# both CLIs installed auto-detected docker and ignored RUNTIME=podman — set in .env or shipped in
# .env.example — for both podman preflights, `compose pull` and `compose up`. Needs neither python3 nor
# $RUNTIME, so it is safe this early.
[ -f "$ENV" ] || { [ -f .env.example ] && cp .env.example "$ENV" || touch "$ENV"; }

# ── prerequisites ────────────────────────────────────────────────────────────
# Checked here, after flag parsing (so --help still works on a bare machine) and before the first line
# that needs either one — setenv() below is already python3. Both are hard requirements, so report every
# problem in one pass rather than making the user re-run to discover the next one.
#
#   python3  every .env write and every JSON response in this script and in scripts/ is parsed with it.
#            No version floor: only the stdlib (json, sys, os, datetime, base64) is used, so anything
#            still called python3 is new enough.
#   RUNTIME  the whole stack, and every agent build, runs in containers. Which CLI drives them is
#            resolved by scripts/_runtime.sh (RUNTIME in the environment or .env, else auto-detected);
#            it must provide a v2-style `compose` subcommand. The standalone `docker-compose` v1 binary
#            is not used.
#
# The daemon-not-running case is a warning, not an error: `$RUNTIME compose pull` further down reports
# it far better than we can, and failing here would block the flag-only paths that never touch it.
MISSING=""
command -v python3 >/dev/null 2>&1 || MISSING="${MISSING}
  • python3 — not on PATH. macOS: brew install python3 (or install Xcode command line tools).
    Debian/Ubuntu: sudo apt-get install -y python3. RHEL/Amazon Linux: sudo dnf install -y python3."

# runtime_resolve must run in THIS shell, not a command substitution: it sets RUNTIME as a side effect,
# which a subshell would discard. So its diagnostics go straight to stderr rather than into $MISSING —
# the one-pass property is preserved by deferring the exit until python3 has been reported too.
RUNTIME_OK=1
runtime_resolve || RUNTIME_OK=0
if [ "$RUNTIME_OK" = 1 ] && ! "$RUNTIME" compose version >/dev/null 2>&1; then
  # The CLI exists but has no `compose` subcommand: Compose v1 only, or a plugin-less install. For
  # podman that usually means the podman-compose (or docker-compose) provider is missing, since podman
  # shells out to one rather than implementing compose itself.
  MISSING="${MISSING}
  • $RUNTIME compose — '$RUNTIME compose version' failed. A v2-style compose subcommand is required;
    the standalone docker-compose v1 binary is not enough.
      docker  — install the Compose v2 plugin, or upgrade Docker Desktop.
      podman  — it shells out to a compose provider rather than implementing compose itself.
                Podman Desktop can install one for you, or: brew install podman-compose"
  # Before reciting prerequisites, check whether another supported runtime is simply ready. Hit in
  # practice with RUNTIME=podman pinned in .env, podman's socket broken, and docker up with compose v2:
  # the advice above is all correct and all irrelevant when a working runtime is already installed.
  _calt="$(runtime_alternatives_compose)"
  _pinned="$(runtime_requested)"
  for _c in $_calt; do
    if [ -n "$_pinned" ]; then
      MISSING="${MISSING}
    $_c is installed, responding, and has compose. RUNTIME is currently pinned to '$_pinned' — that
    pin outranks auto-detection, which would have chosen $_c. Change it in .env:
        RUNTIME=$_c"
    else
      MISSING="${MISSING}
    $_c is installed, responding, and has compose. Set it in .env:
        echo 'RUNTIME=$_c' >> .env"
    fi
    MISSING="${MISSING}
    Set it in .env rather than per-command: run.sh, the build scripts, logs.sh and stop.sh each
    resolve the runtime independently, so a one-off on the command line leaves the next command on
    the other runtime."
  done
  unset _calt _pinned _c
fi
if [ -n "$MISSING" ]; then
  echo "This kit needs a couple of things that aren't here yet:$MISSING" >&2
  RUNTIME_OK=0
fi
[ "$RUNTIME_OK" = 1 ] || exit 1
# If the resolved runtime is not answering, say so — and if another supported one IS, name it. Detection
# is presence-based, so a stopped Docker Desktop alongside a healthy podman resolves to docker and then
# fails at 'Pulling images' with nothing pointing at the way out.
if ! "$RUNTIME" info >/dev/null 2>&1; then
  echo "Note: $RUNTIME doesn't look ready (daemon not running, or no connection) — sort that out before this gets to 'Pulling images'." >&2
  _alt="$(runtime_alternatives)"
  if [ -n "$_alt" ]; then
    for _a in $_alt; do
      echo "      $_a is installed and responding. To use it, set it in .env — every script reads it" >&2
      echo "      there, and a one-off on the command line would leave the next command elsewhere:" >&2
      echo "          echo 'RUNTIME=$_a' >> .env" >&2
    done
  fi
  unset _alt _a
fi

# Sized-VM check. Separate from the MISSING one-pass above because it needs RUNTIME already resolved,
# and it is a hard failure by design: an undersized podman machine does not stop the stack from coming
# up, it silently poisons every agent build later with an OOM kill that reports itself as a Go
# deadlock and 'exit status 137'. A no-op on docker and on a machine-less podman.
runtime_machine_check || exit 1

# Stale-amd64-pin preflight. Same shape and the same reason as the sized-VM check above: on Apple Silicon
# a podman machine without Rosetta hands amd64 binaries to QEMU, which cannot run the studio's .NET
# runtime — and every layer of that failure lies. The container reports "Up", /healthz simply never
# answers, and the wait loop further down burns 4.5 minutes before timing out. Catching it here turns all
# of that into one accurate message.
#
# Studio images publish arm64 now, so this fires only on an EXPLICIT amd64 STUDIO_PLATFORM — a stale .env
# the migration just below declined to touch, or a single-arch registry. A no-op on docker, on an amd64
# host, and whenever the platform is unset or already native.
#
# The migration retires the old amd64 pin first, so the users it targets are never stopped by this check.
# It also has to run before the adoption pass further down, which rewrites .env.defaults and would
# otherwise destroy the evidence it depends on.
runtime_migrate_studio_platform "$ENV" .env.defaults
runtime_rosetta_check || exit 1

# ── .env helpers (line-based; safe for tokens/keys with special chars) ────────
getenv() { grep -E "^$1=" "$ENV" 2>/dev/null | head -1 | cut -d= -f2- || true; }
# The compose project name, which prefixes every volume the stack owns. Compose derives it from the directory name
# unless COMPOSE_PROJECT_NAME says otherwise, lowercased and stripped to [a-z0-9_-].
compose_project() {
  local n; n="$(getenv COMPOSE_PROJECT_NAME)"; [ -n "${COMPOSE_PROJECT_NAME:-}" ] && n="$COMPOSE_PROJECT_NAME"
  [ -n "$n" ] || n="$(basename "$PWD")"
  printf '%s' "$n" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9_-]//g; s/^[_-]+//'
}
# Mongo takes its root password only when it initialises an empty data volume, so a volume from before
# MONGO_ROOT_PASSWORD existed still answers to the old fixed password, and a generated one would lock the studio out
# of it. Such a volume gets its password rotated in place: mongo is started alone, the root user's password is changed
# through the old one, and .env is written only once the database has taken the new value. The new value is kept in
# MONGO_ROOT_PASSWORD_PENDING from before the change until after the write, so a run that stops between the two picks
# the same value up next time, trying it first and the old password second, and never generates a third. The volume is
# looked up by its compose name, and a runtime that cannot list volumes stops the run too, since its empty answer would
# otherwise read as no volume. A --reset whose teardown worked leaves nothing here to find.
MONGO_OLD_PASSWORD=authpass
# mongo_eval <password> <js> [compose exec options…]: run one mongosh expression against the admin database, quietly.
mongo_eval() {
  local pw="$1" js="$2"; shift 2
  "$RUNTIME" compose exec -T "$@" mongo mongosh --quiet -u authuser -p "$pw" --authenticationDatabase admin --eval "$js" >/dev/null 2>&1
}
# ping needs no credentials, so this tells a mongod that is still starting apart from one that refuses a password.
mongo_ping() { "$RUNTIME" compose exec -T mongo mongosh --quiet --eval 'db.adminCommand({ping:1})' >/dev/null 2>&1; }
rotate_old_mongo_password() {
  local err pending answers="" i
  if ! err="$("$RUNTIME" volume ls -q 2>&1 >/dev/null)"; then
    echo "  ✖ $RUNTIME could not list volumes, so whether MongoDB's data volume predates the generated password is unknown:" >&2
    echo "    $err" >&2
    exit 1
  fi
  "$RUNTIME" volume inspect "$(compose_project)_mongo_data" >/dev/null 2>&1 || return 0
  pending="$(getenv MONGO_ROOT_PASSWORD_PENDING)"
  [ -n "$pending" ] || { pending="$(openssl rand -hex 32)"; setenv MONGO_ROOT_PASSWORD_PENDING "$pending"; }
  echo "==> MongoDB's data volume predates the generated password; rotating the root password in place…"
  # The image refuses to start with the root username set and the password empty, even over an initialised volume
  # where it applies neither, so the lone mongo gets the old password for this step. The full start below reads the
  # new one from .env.
  MONGO_ROOT_PASSWORD="$MONGO_OLD_PASSWORD" "$RUNTIME" compose up -d mongo >/dev/null 2>&1 \
    || { echo "  ✖ $RUNTIME could not start mongo to rotate its password." >&2; exit 1; }
  # Wait for mongod itself first. A large volume replaying on a slow disk can take minutes, and a password tried
  # before mongod listens looks the same as a wrong one.
  echo -n "    waiting for MongoDB to answer "
  for i in $(seq 1 300); do mongo_ping && break; echo -n "."; sleep 2; done
  if mongo_ping; then echo " up."; else
    echo " no answer."
    echo "  ✖ MongoDB did not answer within 10 minutes of starting. Its data is untouched; see '$RUNTIME compose logs mongo'" >&2
    echo "    and re-run once it comes up." >&2
    exit 1
  fi
  if mongo_eval "$pending" 'db.adminCommand({ping:1})'; then answers=pending
  elif mongo_eval "$MONGO_OLD_PASSWORD" 'db.adminCommand({ping:1})'; then answers=old
  fi
  case "$answers" in
    pending) ;;   # an earlier run changed it and stopped before writing .env
    old) mongo_eval "$MONGO_OLD_PASSWORD" 'db.getSiblingDB("admin").changeUserPassword("authuser", process.env.MONGO_NEW_PASSWORD)' \
           -e "MONGO_NEW_PASSWORD=$pending" \
           || { echo "  ✖ Changing MongoDB's root password failed. The old password still applies and MONGO_ROOT_PASSWORD was not written;" >&2
                echo "    MONGO_ROOT_PASSWORD_PENDING in .env holds the value the next run applies." >&2; exit 1; } ;;
    *) echo "  ✖ MongoDB answered to neither the old fixed root password nor the pending one." >&2
       echo "    If its root password was changed by hand, set MONGO_ROOT_PASSWORD in .env to it. Otherwise run" >&2
       echo "    ./run.sh --reset to recreate the database with a generated password." >&2
       exit 1 ;;
  esac
  setenv MONGO_ROOT_PASSWORD "$pending"
  setenv MONGO_ROOT_PASSWORD_PENDING ""
  echo "    done. MONGO_ROOT_PASSWORD in .env now holds the new password."
}
setenv() {
  python3 - "$ENV" "$1" "${2-}" <<'PY'
import sys
p,k,v=sys.argv[1],sys.argv[2],sys.argv[3]
# Strip CR/LF from the value before it ever reaches .env. A bare \r (e.g. from a CRLF-wrapped
# `openssl` build on Windows) renders as a wrapped line and can fail downstream validation; a bare
# \n would be worse — it writes a second, bare line with no '=' and breaks compose's env_file
# parsing for the whole stack. Every value stored here (tokens, keys, passwords, ids) is expected
# to be single-line, so this is a safe no-op on any value that was already clean.
v=v.replace("\r","").replace("\n","")
lines=open(p).read().splitlines()
out=[];found=False
for ln in lines:
    if ln.startswith(k+"="): out.append(f"{k}={v}");found=True
    else: out.append(ln)
if not found: out.append(f"{k}={v}")
open(p,"w").write("\n".join(out)+"\n")
PY
}
# Remove a key's line(s) from .env entirely — for keys nothing reads any more. setenv KEY "" would leave
# KEY= behind. A no-op (no rewrite) when the key isn't there.
delenv() {
  python3 - "$ENV" "$1" <<'PY'
import sys
p,k=sys.argv[1],sys.argv[2]
lines=open(p).read().splitlines()
out=[ln for ln in lines if not ln.startswith(k+"=")]
if out!=lines: open(p,"w").write("\n".join(out)+("\n" if out else ""))
PY
}
getfrom() { grep -E "^$2=" "$1" 2>/dev/null | head -1 | cut -d= -f2- || true; }

# ── license helpers ──────────────────────────────────────────────────────────
# A license is an RS256 JWT from the license server. We never verify its signature here —
# the studio does that with the server's published key (GET $LICENSE_API_URL/api/licenses/public-key/).
# These helpers only read the payload so we can warn about expiry and reject mis-pasted input.
fmt_ts() { python3 -c 'import sys,datetime;print(datetime.datetime.fromtimestamp(int(sys.argv[1]),datetime.timezone.utc).strftime("%Y-%m-%d %H:%M UTC"))' "$1" 2>/dev/null || printf '%s' "$1"; }
# Prints "<exp>\t<email>\t<iss>"; non-zero if the token isn't a parseable JWT.
jwt_claims() {
  T="$1" python3 - <<'PY' 2>/dev/null
import base64,json,os,re,sys
t=os.environ["T"]
# Validate the token EXACTLY as given — no .strip(), no normalization — so the bytes we validate are the
# bytes the caller stores. base64.urlsafe_b64decode() defaults to validate=False, which silently DISCARDS
# every character outside the base64url alphabet, so it happily "decoded" a token wrapped in quotes or
# broken across lines by a paste. Validating a normalized string while storing the raw one is what let a
# wrapped or quoted --license reach .env — an embedded newline there writes a bare line with no '=' and
# breaks compose's env_file parsing for the whole stack. (\Z, not $: Python's $ also matches just before a
# trailing newline, which would reopen exactly this hole for one character.)
if not re.match(r'^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\Z',t): sys.exit(1)
parts=t.split(".")
def seg(s): return json.loads(base64.urlsafe_b64decode(s+"="*(-len(s)%4)))
try: seg(parts[0]); p=seg(parts[1])
except Exception: sys.exit(1)
if not isinstance(p,dict): sys.exit(1)
# Strip tabs from each claim: a tab inside e.g. the email would shift the fields, so jwt_ok's `cut -f3`
# would read the issuer out of the email and accept a token it should have rejected.
def f(v): return str(v).replace("\t"," ")
print("%s\t%s\t%s"%(f(p.get("exp","")),f(p.get("email","")),f(p.get("iss",""))))
PY
}
# True if $1 looks like a license JWT: right shape, decodable payload, carries an email claim.
# We deliberately do NOT pin the issuer. This check exists to catch a truncated or mis-pasted token,
# not a forgery — it can't do the latter anyway, since verifying the signature is the studio's job with
# the server's published key. Pinning `iss` bought no security and did real damage: when the license
# server was rebranded (duplocloud-ai-studio → duplocloud-console) every freshly issued trial was
# rejected here AFTER the server had already spent that address on it.
jwt_ok() {
  local c; c="$(jwt_claims "$1")" || return 1
  [ -n "$(printf '%s' "$c" | cut -f2)" ]
}
# Warn (never fail) about an expired or soon-expiring license. Sets LICENSE_STATUS for the summary.
LICENSE_STATUS=""
license_warn_expiry() {
  local c exp now days
  if ! c="$(jwt_claims "$1")"; then
    LICENSE_STATUS="unreadable"
    echo "    ⚠ Licensing__Token in .env is not a readable JWT — replace it with ./run.sh --license <jwt>." >&2
    return 0
  fi
  exp="$(printf '%s' "$c" | cut -f1)"
  # Treat empty, non-numeric, and implausibly long exp values as "no expiry": anything past 64-bit makes
  # the `-le` test below print "integer expression expected" at the user, and a millisecond-epoch exp (13
  # digits) would date-format into a raw number like "1787691259000". 12 '?' rejects 12+ digits; a real
  # second-epoch is 10 digits today and 11 covers to the year 5138.
  case "$exp" in ''|*[!0-9]*|????????????*) LICENSE_STATUS="no expiry"; return 0 ;; esac
  now="$(date +%s)"
  if [ "$exp" -le "$now" ]; then
    LICENSE_STATUS="EXPIRED $(fmt_ts "$exp")"
    echo "    ⚠ License expired on $(fmt_ts "$exp") — contact DuploCloud to renew (it will not be re-issued for this email)." >&2
  else
    days=$(( (exp - now) / 86400 ))
    LICENSE_STATUS="valid"
    if [ "$days" -le 7 ]; then
      echo "    ⚠ License expires in $days day(s) — $(fmt_ts "$exp")." >&2
    fi
  fi
}
# Device sign-in. The license comes from a browser, the way `gh auth login` works: run.sh asks the license
# server for a short code, the person opens a page, confirms that code and their email address (proved with a
# code emailed to them), and run.sh polls until the server hands the license over. Nothing is created for
# anyone until the browser step is done, and the address confirmed there becomes this install's admin login.
#
# The poll token (device_code) is a bearer secret for exactly one license delivery. It lives only in this
# process: it is never written to .env or a log, and never printed. An interrupted run simply starts a new
# sign-in, and an address that already has a license gets the same license back.
#
# POST the start request. Always exits 0; prints exactly one tab-separated line:
#   OK<TAB><device_code><TAB><user_code><TAB><url-to-open><TAB><expires_in><TAB><interval>
#   ERR<TAB><message>               anything else, including transport failure
license_device_start() { # api-url
  U="$1" python3 - <<'PY'
import json,os,re,urllib.error,urllib.request
base=os.environ["U"].rstrip("/")
# One line per answer: collapse whitespace and drop control characters, so a stray \r or an escape sequence
# from an HTML error page can neither break the line nor rewrite the terminal.
def clean(x): return re.sub(r"[\x00-\x1f\x7f]","", " ".join(str(x).split()))
def out(*f): print("\t".join(clean(x) for x in f))
def num(v,default,lo,hi):
    try: v=int(v)
    except Exception: return default
    return min(max(v,lo),hi)
if not base.lower().startswith(("http://","https://")):
    out("ERR","could not reach %s (LICENSE_API_URL has no http:// or https:// scheme)"%base)
    raise SystemExit(0)
try:
    req=urllib.request.Request(base+"/api/device/code/",data=b"{}",
        headers={"Content-Type":"application/json","Accept":"application/json",
                 "User-Agent":"duplo-ai-extension-devkit run.sh"},method="POST")
    with urllib.request.urlopen(req,timeout=20) as r: d=json.loads(r.read() or b"{}")
    if not isinstance(d,dict): d={}
    dc=str(d.get("device_code") or ""); uc=str(d.get("user_code") or "")
    # The page to open, never the prefilled ?code= link: the person types the code from this terminal, so a
    # link someone else sends them can't carry a code for them to approve. Any query or fragment is dropped.
    url=re.split(r"[?#]",str(d.get("verification_uri") or d.get("verification_uri_complete") or ""),maxsplit=1)[0]
    if (re.match(r"^[A-Za-z0-9_-]{16,256}\Z",dc) and re.match(r"^[A-Za-z0-9-]{4,20}\Z",uc)
            and url.lower().startswith(("http://","https://"))):
        out("OK",dc,uc,url,num(d.get("expires_in"),900,10,3600),num(d.get("interval"),5,1,60))
    else:
        out("ERR","DuploCloud at %s answered without a usable sign-in code"%base)
except urllib.error.HTTPError as e:                    # must stay first — HTTPError subclasses URLError
    raw=e.read().decode("utf-8","replace")
    try: d=json.loads(raw)
    except Exception: d=None
    if e.code==429: out("ERR","DuploCloud is limiting sign-in requests from this address (HTTP 429) — wait a few minutes")
    # A body that isn't a JSON object didn't come from the license server: a proxy, firewall or SSO page.
    # Say that rather than printing a slice of its HTML.
    elif not isinstance(d,dict): out("ERR","DuploCloud returned HTTP %s (not a DuploCloud reply — a proxy or firewall?)"%e.code)
    else: out("ERR","DuploCloud returned HTTP %s: %s"%(e.code,clean(d.get("detail") or "no detail")[:400]))
except (urllib.error.URLError,OSError) as e:           # DNS, refused, timeout, TLS — we never got a reply
    out("ERR","could not reach DuploCloud at %s (%s)"%(base,e))
except Exception as e:                                 # we got a reply but couldn't parse it (proxy/SSO page)
    out("ERR","DuploCloud at %s returned a response we couldn't read (%s)"%(base,e))
PY
}
# POST one poll. The device code goes in the body (never the URL) and reaches python3 through the
# environment, not argv. Always exits 0; prints exactly one tab-separated line:
#   APPROVED<TAB><jwt><TAB><email>  the browser step is done — this is the only time the license is handed over
#   PENDING<TAB>                    not confirmed yet
#   SLOW<TAB>                       polled too fast: wait 5 seconds longer from now on
#   EXPIRED<TAB><detail>            the code expired (or its license was already collected) — start again
#   DENIED<TAB><detail>             refused in the browser, or by the account's sign-in policy
#   FAIL<TAB><detail>               any other 4xx: nothing waiting will fix it
#   ERR<TAB><message>               transient (network, 5xx, 429, unreadable reply) — keep polling
license_device_poll() { # device-code api-url
  DC="$1" U="$2" python3 - <<'PY'
import json,os,re,urllib.error,urllib.request
dc=os.environ["DC"]; base=os.environ["U"].rstrip("/")
def clean(x): return re.sub(r"[\x00-\x1f\x7f]","", " ".join(str(x).split()))
def out(*f): print("\t".join(clean(x) for x in f))
try:
    req=urllib.request.Request(base+"/api/device/token/",data=json.dumps({"device_code":dc}).encode(),
        headers={"Content-Type":"application/json","Accept":"application/json",
                 "User-Agent":"duplo-ai-extension-devkit run.sh"},method="POST")
    with urllib.request.urlopen(req,timeout=20) as r: d=json.loads(r.read() or b"{}")
    if not isinstance(d,dict): d={}
    tok=d.get("license")
    if str(d.get("status") or "").lower()=="approved" and tok: out("APPROVED",tok,d.get("email") or "")
    else: out("FAIL","DuploCloud reported the sign-in done but returned no license")
except urllib.error.HTTPError as e:                    # must stay first — HTTPError subclasses URLError
    raw=e.read().decode("utf-8","replace")
    try: d=json.loads(raw)
    except Exception: d=None
    if e.code==429 or e.code>=500: out("ERR","DuploCloud returned HTTP %s"%e.code); raise SystemExit(0)
    if not isinstance(d,dict):
        out("FAIL","DuploCloud returned HTTP %s (not a DuploCloud reply — a proxy or firewall?)"%e.code); raise SystemExit(0)
    # The console writes these messages for the person (they name sales@duplocloud.com or My Licenses), so
    # they are shown as sent; the cap only stops a runaway body.
    err=str(d.get("error") or ""); detail=clean(d.get("detail") or "")[:4000]
    if   err=="authorization_pending": out("PENDING","")
    elif err=="slow_down":     out("SLOW","")
    elif err=="expired_token": out("EXPIRED",detail or "the code expired")
    elif err=="access_denied": out("DENIED",detail or "the sign-in was refused")
    else: out("FAIL",detail or "DuploCloud returned HTTP %s"%e.code)
except (urllib.error.URLError,OSError) as e:           # DNS, refused, timeout, TLS — we never got a reply
    out("ERR","could not reach DuploCloud at %s (%s)"%(base,e))
except Exception as e:                                 # we got a reply but couldn't parse it (proxy/SSO page)
    out("ERR","DuploCloud at %s returned a response we couldn't read (%s)"%(base,e))
PY
}
# The command that opens a URL in a browser this machine can show, or nothing (and status 1) when there is
# no display (SSH, a devcontainer, a cloud VM, CI). It is called inside $(…), where stdout is never a
# terminal, so whether a person is at a terminal is the caller's check (can_open_browser).
browser_cmd() {
  local os; os="$(uname -s 2>/dev/null || true)"
  local wsl=0; grep -qi microsoft /proc/version 2>/dev/null && wsl=1
  [ -n "${DISPLAY:-}" ] || [ -n "${WAYLAND_DISPLAY:-}" ] || [ "$os" = Darwin ] || [ "$wsl" = 1 ] || return 1
  local c
  # `open` only on macOS: on Linux the same name is usually openvt.
  for c in "${BROWSER:-}" "$([ "$os" = Darwin ] && echo open)" "$([ "$wsl" = 1 ] && echo wslview)" xdg-open; do
    [ -n "$c" ] && command -v "$c" >/dev/null 2>&1 || continue
    printf '%s' "$c"; return 0
  done
  return 1
}
# True when a person is at this terminal (stdin and stdout) and a browser can be opened for them.
can_open_browser() { [ -t 0 ] && [ -t 1 ] && browser_cmd >/dev/null; }
# Open $1 with browser_cmd. Best effort and silent: the URL is on screen either way.
open_browser() { # url
  local c; c="$(browser_cmd)" || return 0
  ( "$c" "$1" >/dev/null 2>&1 & ) 2>/dev/null
  return 0
}
# Poll until the browser step is done. On success sets DEVICE_LIC and DEVICE_EMAIL and returns 0. Returns 1
# when the code expired (the server said so, or the wait ran out); exits on a refusal or any other 4xx.
# The wait follows the server's expires_in; LICENSE_WAIT_SECS overrides it (only to exercise the timeout).
# With a URL in $4 (the "Press Enter to open" prompt is on screen) the pause between polls listens for Enter
# instead of sleeping, so polling never stops while the prompt waits; Enter opens $4 once. The read is
# silent (-s) so the Enter doesn't break the "waiting..." line.
DEVICE_LIC=""; DEVICE_EMAIL=""
license_device_wait() { # device-code expires_in interval [url-to-open-on-Enter]
  local dc="$1" iv="$3" open_url="${4-}" deadline resp kind msg last="" waited=0 rc _line
  deadline=$(( $(date +%s) + ${LICENSE_WAIT_SECS:-$2} ))
  while [ "$(date +%s)" -lt "$deadline" ]; do
    if [ "$waited" = 0 ]; then waited=1; printf '    waiting'; fi
    printf '.'
    if [ -n "$open_url" ]; then
      rc=0; read -rs -t "$iv" _line || rc=$?
      if [ "$rc" = 0 ]; then open_browser "$open_url"; open_url=""; sleep "$iv"   # Enter: open, keep the pace
      elif [ "$rc" -le 128 ]; then open_url=""; sleep "$iv"                       # EOF: stop listening
      fi                                                                          # >128: timed out = the pause
    else
      sleep "$iv"
    fi
    resp="$(license_device_poll "$dc" "$LICENSE_API" || true)"
    kind="$(printf '%s' "$resp" | cut -f1)"; msg="$(printf '%s' "$resp" | cut -f2)"
    case "$kind" in
      APPROVED) echo " confirmed."
                DEVICE_LIC="$msg"; DEVICE_EMAIL="$(printf '%s' "$resp" | cut -f3)"
                return 0 ;;
      PENDING) ;;
      SLOW)    iv=$((iv + 5)) ;;
      EXPIRED) echo; return 1 ;;
      DENIED|FAIL) echo; echo "  ✖ $msg" >&2; exit 1 ;;
      # Network blips, 5xx, a 429: remember the last one and keep waiting. Only the deadline ends the loop.
      *) last="$msg" ;;
    esac
  done
  [ "$waited" = 1 ] && echo
  [ -n "$last" ] && echo "    (last response: $last)" >&2
  return 1
}
# The whole sign-in: start, show the code, wait. Offers a fresh code when one expires and someone is at the
# terminal to use it; otherwise says how to start over. On success sets DEVICE_LIC and DEVICE_EMAIL.
license_device_sign_in() {
  local resp kind dc uc url exp iv again
  while :; do
    resp="$(license_device_start "$LICENSE_API" || true)"
    kind="$(printf '%s' "$resp" | cut -f1)"
    if [ "$kind" != OK ]; then
      echo "  ✖ $(printf '%s' "$resp" | cut -f2)" >&2
      echo "    The dev kit is licensed and can't start without one — fix the above and re-run ./run.sh," >&2
      echo "    or supply a license you already have with ./run.sh --license <jwt>." >&2
      exit 1
    fi
    dc="$(printf '%s' "$resp" | cut -f2)"; uc="$(printf '%s' "$resp" | cut -f3)"; url="$(printf '%s' "$resp" | cut -f4)"
    exp="$(printf '%s' "$resp" | cut -f5)"; iv="$(printf '%s' "$resp" | cut -f6)"
    # Shown the way `gh auth login` does it: the code first, then the page. The URL never carries the code;
    # the person types it from here. Enter opens the page only when someone is at a terminal with a browser
    # and -y wasn't passed; otherwise (CI, SSH, a cloud VM) the URL is just printed.
    echo "==> To get your DuploCloud license, sign in from a browser."
    echo "    First copy your one-time code: $uc"
    if [ "$NONINTERACTIVE" != 1 ] && can_open_browser; then
      echo "    Press Enter to open $url in your browser..."
      license_device_wait "$dc" "$exp" "$iv" "$url" && return 0
    else
      echo "    Then open $url in a browser and enter it."
      license_device_wait "$dc" "$exp" "$iv" && return 0
    fi
    echo "  ✖ The code expired before it was confirmed." >&2
    if [ "$NONINTERACTIVE" != 1 ] && [ -t 0 ]; then
      again=""
      prompt again "The code expired. Start again? [Y/n]" || again=n
      case "$again" in [nN]*) echo "    Stopped. Run ./run.sh again when you're ready." >&2; exit 1 ;; esac
    else
      echo "    Nothing was issued — run ./run.sh again to get a new code." >&2
      exit 1
    fi
  done
}
# True when a studio has already been set up for the saved admin: its database holds that admin user, so the
# admin email can't simply change under it. DUPLO_ADMIN_TOKEN is minted only after a successful login as that
# admin; the MongoDB data volume covers a run that seeded the database and stopped before minting it.
studio_initialised() {
  [ -n "$(getenv DUPLO_ADMIN_TOKEN)" ] && return 0
  [ -n "${RUNTIME:-}" ] && "$RUNTIME" volume inspect "$(compose_project)_mongo_data" >/dev/null 2>&1
}
# (END LICENSE HELPERS)

# Portal password policy (backend): the admin password must be at least this long. A shorter one is
# accepted by the DB seed, but the first login then returns mustChangePassword instead of a token.
ADMIN_PW_MIN_LEN=12
# Refuses a --password that is too short when there is no saved password for it to replace. A saved one
# is taken as-is, so an existing install with a shorter password isn't locked out.
check_flag_password() { # flag_pw saved_pw
  if [ -n "$1" ] && [ -z "$2" ] && [ "${#1}" -lt "$ADMIN_PW_MIN_LEN" ]; then
    echo "--password must be at least $ADMIN_PW_MIN_LEN characters (portal password policy)." >&2
    return 1
  fi
  return 0
}

# ── pre-flight: --password length (run before --reset tears anything down or a license is requested) ──
# --reset blanks the saved password further down, so with --reset there is no saved password to keep.
PF_SAVED_PW=""; [ "$RESET" = 1 ] || PF_SAVED_PW="$(getenv Authentication__LocalAdminPassword)"
check_flag_password "$F_PASSWORD" "$PF_SAVED_PW" || exit 1

# ── pre-flight: license checks (run before ANYTHING is written) ───────────────
# A license is not re-issuable: the server issues exactly ONE trial per email address. It is, however,
# recoverable — signing in again in the browser with the same address hands back the same license — so a
# lost token costs a browser step, not the address.
# The --reset-license guard below is the one that MUST run here, ahead of the block it guards, while .env is
# still untouched — moving it after would mean refusing a clear that had already happened. The --license shape
# check is hoisted for a different reason: validating it here rather than where it's consumed is what lets
# the guard read `[ -n "$F_LICENSE" ]` as "a usable license was supplied"; validated later, a mistyped
# --license would blank the old token first and reject the new one second, leaving you with neither.
if [ -n "$F_LICENSE" ]; then
  jwt_ok "$F_LICENSE" || { echo "--license doesn't parse as a license JWT (expected three dot-separated segments whose payload carries an email claim)." >&2
    echo "  Pass the bare token only — no surrounding quotes, spaces, or line breaks. It is validated exactly as given, because it is stored exactly as given." >&2
    exit 1; }
fi
# --reset-license discards the JWT. That's fine when a human can read the token we echo and put it back, or
# sign in again in the browser to get it back, but not when no one is watching: a blind run has nobody to do
# the browser step. So refuse when we can't prompt (-y, or no tty) and no replacement license was supplied.
if [ "$RESET_LICENSE" = 1 ] && [ -z "$F_LICENSE" ]; then
  RESET_BLIND=""
  if [ "$NONINTERACTIVE" = 1 ]; then RESET_BLIND="--non-interactive was passed"
  elif [ ! -t 0 ]; then RESET_BLIND="stdin is not a terminal"; fi
  # Read here and again as OLDLIC in the --reset-license block below. Nothing between the two reads writes
  # Licensing__Token (the adopt-defaults block only touches $DEFAULT_KEYS), so the two agree by
  # construction — if that ever stops being true, this guard's "there is something here to clear" decision
  # and the value the clear block echoes would disagree.
  RESETLIC="$(getenv Licensing__Token)"
  if [ -n "$RESET_BLIND" ] && [ -n "$RESETLIC" ]; then
    echo "  ✖ --reset-license blanks Licensing__Token, and this run can't prompt you to paste it back ($RESET_BLIND)." >&2
    echo "    DuploCloud issues only ONE license per email address and will not re-issue this one:" >&2
    echo "    $RESETLIC" >&2
    echo "    Re-run with the same flags plus --license <jwt> (that value), or drop -y and run from a" >&2
    echo "    terminal, where a later run can get the same license back by signing in again in the browser." >&2
    echo "    (If you only meant to wipe the DB and start over, drop --reset-license: plain --reset keeps your license.)" >&2
    exit 1
  fi
fi

# ── adopt changed framework defaults from .env.example (survives dev-kit upgrades) ──
# Framework-shipped defaults (image tags, platform) live in .env.example and change on `upgrade_dev_kit.sh`,
# which never touches your .env. We adopt a new default into .env ONLY when you haven't diverged from the
# previously-applied default — a tag you pinned (--studio-tag/--ui-tag/--agent-tag or a hand-edit) is always
# kept. The last-applied defaults are remembered in .env.defaults (git-ignored) so we can tell "you changed
# it" from "the default changed". To re-track a pinned key, delete its line from .env (or .env.defaults).
DEFAULTS_LOCK=.env.defaults
DEFAULT_KEYS="STUDIO_TAG AGENT_TAG UI_TAG XTERM_TAG INSTALLER_TAG STUDIO_PLATFORM"   # add ports/DUPLO_TARGET here to track them too
if [ -f .env.example ]; then
  adopted=""
  for k in $DEFAULT_KEYS; do
    ex="$(getfrom .env.example "$k")"; [ -z "$ex" ] && continue        # only track keys the example ships non-blank
    base="$(getfrom "$DEFAULTS_LOCK" "$k")"
    cur="$(getenv "$k")"
    if [ -z "$cur" ] || [ "$cur" = "$base" ]; then                     # untouched by you → follow the example
      if [ "$cur" != "$ex" ]; then setenv "$k" "$ex"; adopted="$adopted $k=$ex"; fi
    fi                                                                  # else: your override → keep it
  done
  # Rewrite the lock to the current example defaults (the new baseline for next time).
  : > "$DEFAULTS_LOCK"
  for k in $DEFAULT_KEYS; do ex="$(getfrom .env.example "$k")"; [ -n "$ex" ] && printf '%s=%s\n' "$k" "$ex" >> "$DEFAULTS_LOCK"; done
  [ -n "$adopted" ] && echo "==> Adopted updated defaults from .env.example:$adopted"
fi

# ── --reset: wipe DB + configured values ──────────────────────────────────────
# Licensing__Token is deliberately NOT in the cleared-key list: a license is not stack state, nothing about a
# fresh DB invalidates it, and the server will not issue a second one for this address. Clearing it here would
# only mean a browser sign-in to fetch the identical string a moment later. --reset-license (below) is how you
# ask for it to actually go away. The admin email is cleared, but the license block sets it again from the
# license's email claim.
if [ "$RESET" = 1 ]; then
  echo "==> --reset: tearing down stack + volumes (DB, agents, file store)…"
  "$RUNTIME" compose down -v 2>/dev/null || true
  for k in Authentication__LocalAdminEmail Authentication__LocalAdminPassword Authentication__SuperUsers \
           DEVKIT_MODEL ANTHROPIC_API_KEY AWS_REGION AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN \
           CLAUDE_MODEL CLAUDE_EXTRA_MODELS "${GATEWAY_KEYS[@]}" "${SUBSCRIPTION_KEYS[@]}" \
           Encryption__MasterKey Authentication__JwtSharedSecret MONGO_ROOT_PASSWORD MONGO_ROOT_PASSWORD_PENDING Agent__ApiAuthToken DUPLO_ADMIN_TOKEN EXTENSION_DEV_WORKSPACE_ID \
           EXTENSION_DEV_PERMSET_ID EXTENSION_DEV_PERMSETGROUP_ID \
           QDRANT_PROVIDER_ID QDRANT_SCOPE_ID QDRANT_COLLECTION_ID; do
    setenv "$k" ""
  done
  # Also drop any _STASH_<KEY>= lines scripts/switch-llm.sh left behind for a provider swap — a reset
  # is meant to be total, and a stashed credential surviving it would quietly reappear on the next
  # ./scripts/switch-llm.sh back to that provider.
  for k in $(grep -oE '^_STASH_[A-Za-z0-9_]+' "$ENV" 2>/dev/null || true); do setenv "$k" ""; done
  # Don't advertise keeping the license when --reset-license is about to take it: the block below says so.
  if [ "$RESET_LICENSE" = 1 ]; then echo "    cleared configured values."
  else echo "    cleared configured values (your license is kept)."; fi
fi

# ── --reset-license: forget the license ───────────────────────────────────────
if [ "$RESET_LICENSE" = 1 ]; then
  # The pre-flight section above has already refused the cases where losing this token would be silent.
  OLDLIC="$(getenv Licensing__Token)"
  # On stderr, not stdout: this is the last chance to see the token before it's cleared, and it has to
  # survive `./run.sh --reset-license > some.log`. It isn't the only copy — signing in again in the browser
  # with the same address hands back the same license — but the server will never issue a second one.
  if [ -n "$OLDLIC" ]; then
    echo "==> Clearing your license. DuploCloud issues only ONE license per email address and won't" >&2
    echo "    re-issue it — restore this value with ./run.sh --license <jwt>, or let a later run" >&2
    echo "    get it back by signing in again in the browser with the same address:" >&2
    echo "    $OLDLIC" >&2
  fi
  # With --license, the old value stays until the license block stores the new one: a run that stops in
  # between (a crash, or a --license for another address on a studio already set up) must not leave the key
  # empty or holding a license the license block refused.
  if [ -n "$F_LICENSE" ]; then echo "    the --license value takes its place once the license step accepts it."
  else setenv Licensing__Token ""; echo "    cleared the license."; fi
fi

# `read` with no `-e` has no line editor to intercept special keys, so a terminal that sends an escape
# sequence during the prompt — an arrow key, a focus-in/out report, a bracketed-paste marker, a cursor
# position reply — lands as literal bytes in the captured string instead of being consumed. Observed
# concretely: an Up/Down arrow at the email prompt in a Windows Git-Bash/ConPTY session stored
# `<ESC>[A<ESC>[B` ahead of the typed address, which then silently mismatched every login attempt.
#
# The two shapes a terminal actually emits for this (ECMA-48 §5.4):
#   CSI   ESC '[' parameter-bytes(0-9:;<=>?) intermediate-bytes(0x20-0x2F) final-byte(0x40-0x7E)
#         e.g. ESC[A (Up), ESC[1;5C (Ctrl+Right), ESC[200~/ESC[201~ (bracketed paste), ESC[?25h (DEC
#         private mode) — the full parameter/intermediate byte ranges matter: matching only digits and
#         ';' (as an earlier version of this function did) leaves ':'/'<'/'='/'>' sequences half-eaten,
#         stripping the ESC but not the rest, which corrupts the value in a different way.
#   SS3   ESC 'O' letter — the form some terminals use for arrow/function keys in "application keypad"
#         mode instead of CSI.
# A sequence this doesn't recognize, or a lone ESC with no sequence at all, still loses its ESC (and any
# other C0/DEL byte) to the catch-all `[:cntrl:]` pass below — POSIX's standard control-character class,
# portable across GNU/BSD/MSYS tr without relying on octal-range or \x escape syntax that differs between
# them. None of this can ever remove intentionally-typed content: ESC/C0/DEL are not characters a person
# can put in an email, password or API key by typing — confirmed against UTF-8, and against values
# containing literal '[', '\', '$', '#' unrelated to any escape sequence.
strip_term_noise() { # value
  local s="$1" esc=$'\033'
  s="$(printf '%s' "$s" | sed -E "s/${esc}(\[[0-9:;<=>?]*[ -/]*[@-~]|O[A-Za-z])//g")"
  printf '%s' "$s" | tr -d '[:cntrl:]'
}
# Every interactive prompt in this script goes through here — a value typed at ANY other `read` site
# would bypass strip_term_noise entirely, which is exactly how the email and LLM-provider prompts
# originally missed it (a review caught both). `-e` (readline) is the first line of defense: it
# interprets an arrow key, Home/End, or a bracketed-paste sequence as editing input instead of
# inserting the raw bytes, so in the common case nothing reaches strip_term_noise to clean up at all.
# It's kept behind it anyway as a second line of defense for whatever readline doesn't bind for a
# given $TERM/terminfo, or a sequence sent outside of readline's own escape-key window.
prompt() { # var label [secret]
  local __v __rc=0
  if [ "${3-}" = secret ]; then read -res -p "$2: " __v || __rc=$?; echo >&2
  else read -re -p "$2: " __v || __rc=$?
  fi
  printf -v "$1" '%s' "$(strip_term_noise "$__v")"
  return "$__rc"
}
# A new admin password is typed blind and the database keeps whatever the first run stores (a later
# .env edit can't change it), so a typo here locks the user out until ./run.sh --reset. Ask twice and
# require a match; refuse empty. Both entries go through prompt(), so both are sanitized identically.
# EOF (no tty, Ctrl-D) returns non-zero instead of looping forever.
prompt_new_password() { # var label
  local __p1 __p2
  while :; do
    prompt __p1 "$2" secret || return
    [ -n "$__p1" ] || { echo "  Password cannot be empty." >&2; continue; }
    [ "${#__p1}" -ge "$ADMIN_PW_MIN_LEN" ] || { echo "  Password must be at least $ADMIN_PW_MIN_LEN characters (portal password policy)." >&2; continue; }
    prompt __p2 "Confirm $2" secret || return
    [ "$__p1" = "$__p2" ] && break
    echo "  Passwords do not match — try again." >&2
  done
  printf -v "$1" '%s' "$__p1"
}
# ── resolve a value: flag > .env > prompt ─────────────────────────────────────
resolve() { # flagval envkey label [secret]
  local cur="$1" envkey="$2" label="$3" secret="${4-}"
  [ -z "$cur" ] && cur="$(getenv "$envkey")"
  if [ -z "$cur" ]; then
    [ "$NONINTERACTIVE" = 1 ] && { echo "Missing $envkey — pass its flag (non-interactive)." >&2; exit 1; }
    prompt cur "$label" "$secret"
  fi
  printf '%s' "$cur"
}

# The Bedrock model id the dev kit runs on — also what detect-bedrock.sh probes, so a successful
# probe proves invoke permission on the exact model the agent will call (not just "some" Bedrock access).
# BEDROCK_EXTRA_MODELS are offered alongside it in the ticket LLM picker (not probed — a missing Opus
# inference profile shows up as a failed ticket, not a failed setup).
BEDROCK_PROBE_MODEL="us.anthropic.claude-sonnet-5-5"
BEDROCK_EXTRA_MODELS="us.anthropic.claude-opus-5-5"

echo "==> Setup (prompts appear only for values not already set)…"
# Very basic email sanity check: name@example.com (no spaces).
email_valid() { printf '%s' "$1" | grep -qE '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'; }

# ── license (BEGIN LICENSE BLOCK) ────────────────────────────────────────────
# The dev kit is licensed. The license is a JWT stored as Licensing__Token, which the studio container reads
# through docker-compose's env_file (→ Licensing:Token). A run with no license gets one through device
# sign-in (license_device_sign_in above): the person confirms a short code and their email in a browser.
# The license's email is this install's admin login, so there is no admin-email prompt: the email claim of
# the license (the address confirmed in the browser, or the one a --license token carries) is written to
# Authentication__LocalAdminEmail and Authentication__SuperUsers below, so the license and the login can never
# disagree. Two exceptions (see below): a NEW license for another address on a studio already set up for
# another admin is refused and the run stops, and a saved license that disagrees with the saved admin only warns.
# The license server is a built-in default, not a shipped .env key — the studio defaults to the same host
# on its side. Setting LICENSE_API_URL in .env still overrides it, for when DuploCloud says to point
# somewhere else; nothing writes that key, so it stays yours once you add it.
LICENSE_API="$(getenv LICENSE_API_URL)"; [ -z "$LICENSE_API" ] && LICENSE_API="https://console.duplocloud.com"
[ -n "$F_EMAIL" ] && echo "--email is no longer needed: your admin email comes from the browser step." >&2
# Handles from the old emailed-link flow, which nothing reads any more. Removed outright (setenv KEY "" would
# leave a blank line behind for every install that ever had them).
for k in LICENSE_TRIAL_UUID LICENSE_RECOVERY_UUID LICENSE_REQUEST_EMAIL; do delenv "$k"; done
OLD_ADMIN_EMAIL="$(getenv Authentication__LocalAdminEmail)"
LIC="$(getenv Licensing__Token)"
# A license obtained on THIS run (--license, or the browser) is held in NEW_LIC and written only after the
# admin-email check below, which may refuse it. A saved license is never refused: it is what the studio runs on.
NEW_LIC=""
if [ -n "$F_LICENSE" ]; then
  # Shape already checked in pre-flight (before --reset-license could blank the token it replaces).
  NEW_LIC="$F_LICENSE"
elif [ -n "$LIC" ]; then
  # Silent on the happy path: a license that is present and fine is not news. license_warn_expiry prints
  # only when something is actually wrong (unreadable, expiring, expired).
  license_warn_expiry "$LIC"
else
  license_device_sign_in
  # Shape-check before it lands in .env: an unusable value written here would be sticky, since every later
  # run short-circuits on a non-empty Licensing__Token.
  jwt_ok "$DEVICE_LIC" || {
    echo "  ✖ DuploCloud returned something that isn't a readable license JWT — not writing it to .env." >&2
    printf '    It said: %.200s\n' "${DEVICE_LIC:-<empty>}" >&2
    echo "    Re-run ./run.sh (signing in again hands back the same license), or contact DuploCloud." >&2
    exit 1; }
  NEW_LIC="$DEVICE_LIC"
fi
# The admin email is the license's email claim: that is what the studio enforces. A token we can't read keeps
# whatever admin email .env already has (license_warn_expiry has already said the token needs replacing).
EMAIL="$(jwt_claims "${NEW_LIC:-$LIC}" | cut -f2 || true)"
if [ -n "$DEVICE_EMAIL" ] && [ -n "$EMAIL" ] && [ "$DEVICE_EMAIL" != "$EMAIL" ]; then
  echo "    ⚠ DuploCloud said the sign-in was for $DEVICE_EMAIL, but the license is for $EMAIL — using $EMAIL." >&2
fi
[ -n "$EMAIL" ] || EMAIL="$OLD_ADMIN_EMAIL"
if ! email_valid "$EMAIL"; then
  echo "  ✖ Couldn't read a usable email address from your license ('${EMAIL:-<empty>}'), and it is your admin login." >&2
  echo "    Supply a license with ./run.sh --license <jwt>, or blank Licensing__Token in .env and re-run ./run.sh" >&2
  echo "    to sign in again in the browser." >&2
  exit 1
fi
# Addresses are compared ignoring case. The console lower-cases every address, so a license's email claim is
# always lower-case, while an admin email typed into an older dev kit may not be: an install whose admin is
# Andy@Example.com keeps that spelling, because that is the login already in its studio's database.
if [ -n "$OLD_ADMIN_EMAIL" ] && [ "$OLD_ADMIN_EMAIL" != "$EMAIL" ]; then
  if [ "$(printf '%s' "$OLD_ADMIN_EMAIL" | tr '[:upper:]' '[:lower:]')" = "$(printf '%s' "$EMAIL" | tr '[:upper:]' '[:lower:]')" ]; then
    EMAIL="$OLD_ADMIN_EMAIL"
  elif [ -z "$NEW_LIC" ]; then
    # The saved license and the saved admin disagree (an install from before the admin email came from the
    # license). Warn, as before, and change nothing: switching the admin under a running studio breaks it.
    echo "    ⚠ this license was issued to $EMAIL, not $OLD_ADMIN_EMAIL — the studio enforces the license's email claim." >&2
    EMAIL="$OLD_ADMIN_EMAIL"
  elif [ "$RESET" != 1 ] && studio_initialised; then
    # A new license for another address on a studio set up for OLD. Switching the admin here would break the
    # install: the studio's admin user, DUPLO_ADMIN_TOKEN and the workspace permissions all belong to OLD, so
    # the login below would fail. Store nothing and stop; signing in again hands back the same license.
    echo "==> Your license is for $EMAIL, but this studio was set up for $OLD_ADMIN_EMAIL. Nothing was changed." >&2
    echo "    Either:" >&2
    if [ -n "$F_LICENSE" ]; then
      # Plain --reset would keep the saved (old) token and bring the old admin straight back, wiping the
      # studio for nothing. With --reset the old admin is blanked, so this --license is stored and becomes it.
      echo "      ./run.sh --reset --license <jwt>  recreate the studio's admin as $EMAIL with this license" >&2
      echo "                                        (agents and data in the studio are wiped), or" >&2
      echo "      ./run.sh (without --license)      keep this studio as it is; its admin stays $OLD_ADMIN_EMAIL." >&2
    else
      echo "      ./run.sh --reset          recreate the studio's admin as $EMAIL (you confirm it in the browser" >&2
      echo "                                again; agents and data in the studio are wiped), or" >&2
      echo "      ./run.sh --reset-license  sign in again and confirm $OLD_ADMIN_EMAIL in the browser, to keep" >&2
      echo "                                this studio as it is." >&2
    fi
    exit 1
  else
    echo "==> Admin email is now $EMAIL (from your license; was $OLD_ADMIN_EMAIL)."
  fi
fi
if [ -n "$NEW_LIC" ]; then
  setenv Licensing__Token "$NEW_LIC"; LIC="$NEW_LIC"
  [ -n "$F_LICENSE" ] && echo "==> License set from --license."
  license_warn_expiry "$LIC"
fi
# (END LICENSE BLOCK)

# Not resolve(): a password typed here is new (flag and .env are both empty), so it is confirmed.
# A short --password was already refused in pre-flight (check_flag_password).
SAVED_PW="$(getenv Authentication__LocalAdminPassword)"
PASSWORD="$F_PASSWORD"; [ -z "$PASSWORD" ] && PASSWORD="$SAVED_PW"
if [ -z "$PASSWORD" ]; then
  [ "$NONINTERACTIVE" = 1 ] && { echo "Missing Authentication__LocalAdminPassword — pass --password (non-interactive)." >&2; exit 1; }
  prompt_new_password PASSWORD 'Admin password' || { echo "No password provided — re-run with --password <pw>." >&2; exit 1; }
fi
MODEL="$F_MODEL"; [ -z "$MODEL" ] && MODEL="$(getenv DEVKIT_MODEL)"
if [ -z "$MODEL" ]; then
  [ "$NONINTERACTIVE" = 1 ] && { echo "Missing DEVKIT_MODEL — pass --model 1|2|3|4|5|anthropic|bedrock|gateway|bedrock-instance-role|subscription." >&2; exit 1; }
  # On an EC2 dev box the instance profile is usually already allowed to invoke Bedrock, in which
  # case no keys are needed at all — offer that as option 4 but never preselect it. Options 1–3 are
  # fixed regardless of the probe so `--model 3` always means the same thing on every machine.
  echo "==> Checking for AWS Bedrock access via an EC2 instance role…" >&2
  BEDROCK_AVAILABLE=0; BEDROCK_REASON=""; BEDROCK_REGION=""; AWS_ROLE=""; CONTAINER_IMDS=""
  # Every pipeline here needs `|| true`: this script runs under `set -euo pipefail`, and a grep that
  # matches nothing exits 1, which pipefail propagates and set -e turns into a silent abort. The probe
  # legitimately produces no output at all when it can't run (e.g. no python3 on a bare laptop), so
  # without these guards the script would die right here instead of falling back to the key-based menu.
  # Detection is strictly an optimisation — it must never be able to stop you starting the stack.
  IR_OUT="$(./scripts/detect-bedrock.sh "$BEDROCK_PROBE_MODEL" 2>/dev/null || true)"
  IR_VARS="$(printf '%s\n' "$IR_OUT" | grep -E '^(BEDROCK_AVAILABLE|BEDROCK_REGION|AWS_ROLE|CONTAINER_IMDS)=' \
             | sed -E 's/^([A-Z_]+)=(.*)$/\1="\2"/' || true)"
  [ -n "$IR_VARS" ] && eval "$IR_VARS"
  if [ "$BEDROCK_AVAILABLE" != 1 ]; then
    BEDROCK_REASON="$(printf '%s\n' "$IR_OUT" | grep -E '^BEDROCK_REASON=' | cut -d= -f2- | cut -c1-120 || true)"
    [ -n "$BEDROCK_REASON" ] || BEDROCK_REASON="probe produced no result (missing python3?)"
  fi
  # CONTAINER_IMDS is ok | blocked | unknown:<why>. Only a definite `blocked` withholds option 3 —
  # that one means the container test ran and failed (the hop limit), so the role would break at
  # runtime. `unknown:` means we couldn't run the test at all (no runtime yet, daemon down, busybox
  # not pullable); the role itself is proven, so offer it with the caveat rather than hiding a
  # working option because our own check couldn't execute.
  if [ "$BEDROCK_AVAILABLE" = 1 ] && [ "$CONTAINER_IMDS" != blocked ]; then
    IMDS_CAVEAT=""
    case "$CONTAINER_IMDS" in
      ok) printf '    ✔ instance role %s can invoke Bedrock in %s (no keys needed)\n' "$AWS_ROLE" "$BEDROCK_REGION" >&2 ;;
      *)  IMDS_CAVEAT=" — unverified from a container: ${CONTAINER_IMDS#unknown:}"
          printf '    ✔ instance role %s can invoke Bedrock in %s (no keys needed)\n' "$AWS_ROLE" "$BEDROCK_REGION" >&2
          printf '      could not confirm containers can reach IMDS (%s); if the agent later fails to\n' "${CONTAINER_IMDS#unknown:}" >&2
          printf '      authenticate, raise the IMDSv2 hop limit to 2 (see README).\n' >&2 ;;
    esac
    printf 'Select LLM provider:\n  1) anthropic (API key)\n  2) bedrock (AWS keys)\n  3) LLM gateway (OpenRouter, Bifrost, LiteLLM, … — any Anthropic-compatible endpoint)\n  4) bedrock via this EC2 instance role — %s @ %s, no keys%s\n  5) Claude Code subscription (your own, via `claude setup-token`)\n' \
      "$AWS_ROLE" "$BEDROCK_REGION" "$IMDS_CAVEAT" >&2
    gateway_menu_note
    prompt MODEL 'Enter 1, 2, 3, 4 or 5'
  else
    if [ "$BEDROCK_AVAILABLE" = 1 ]; then
      # Host reached IMDS but a container couldn't — almost always the IMDSv2 PUT-response hop limit
      # of 1. Offering the role here would produce a stack that starts and fails on every turn.
      echo "    ✗ instance role works on the host, but containers can't reach IMDS (hop limit) — see below." >&2
      echo "      Fix: aws ec2 modify-instance-metadata-options --instance-id <id> --http-put-response-hop-limit 2" >&2
    else
      echo "    ✗ no usable instance-role Bedrock access${BEDROCK_REASON:+ ($BEDROCK_REASON)}." >&2
    fi
    printf 'Select LLM provider:\n  1) anthropic (API key)\n  2) bedrock (AWS keys)\n  3) LLM gateway (OpenRouter, Bifrost, LiteLLM, … — any Anthropic-compatible endpoint)\n  5) Claude Code subscription (your own, via `claude setup-token`)\n' >&2
    gateway_menu_note
    prompt MODEL 'Enter 1, 2, 3 or 5'
  fi
fi
MODEL="$(printf '%s' "$MODEL" | tr '[:upper:]' '[:lower:]')"
# accept numeric from menu/--model/.env
case "$MODEL" in 1) MODEL=anthropic;; 2) MODEL=bedrock;; 3) MODEL=gateway;; 4) MODEL=bedrock-instance-role;; 5) MODEL=subscription;; esac

setenv Authentication__LocalAdminEmail "$EMAIL"
setenv Authentication__LocalAdminPassword "$PASSWORD"
setenv Authentication__SuperUsers "$EMAIL"
setenv DEVKIT_MODEL "$MODEL"
setenv AIStudio__IsMasterDisabled true

# ── the dev-kit's default agents ──────────────────────────────────────────
# DUPLOAI-4813: a fresh dev kit comes up with the agents people start from already installed from the agent
# registry. This list is the one place to add more, and it drives the install further down, once the stack is up:
# each entry is a MANIFEST id — the license catalog's manifest_id, which the installer keys installs on. Never the
# agent's UUID (it matches no catalog entry and the install fails not-entitled) and never the catalog's display id
# (renameable). No @version: the script refreshes the catalog, installs the build the installer offers with
# pin:false (so it keeps following registry updates), and waits for the installer to report it installed
# (EXT_INSTALL_TIMEOUT, default 300s).
DEVKIT_EXTENSIONS=(
  com.duplocloud.cloud-setup   # Cloud Setup, the ticket's Cloud Deployment Agent (manifest id; its agent id 99104691-… is not an install key)
)
# DUPLOAI-5854: the studio serves these ids with isDefault, so the portal's Get Started page doesn't take one for an
# agent you installed. Written here, before `compose up`, because the studio reads .env only when its container is
# created. Checked first: bash 3.2 (macOS) under set -u aborts on "${DEVKIT_EXTENSIONS[*]}" when the list is empty.
if [ ${#DEVKIT_EXTENSIONS[@]} -eq 0 ]; then
  setenv Extensions__DefaultIds ""
else
  setenv Extensions__DefaultIds "$(IFS=,; printf '%s' "${DEVKIT_EXTENSIONS[*]}")"
fi

# getenv always succeeds (it ends in `|| true`), so a blank UI_PORT needs an explicit check — an
# `$(getenv UI_PORT || echo 4200)` fallback never fires and would store "http://localhost:". 4200 is the
# same blank-UI_PORT default as below and in docker-compose.yml.
if [ -z "$(getenv Authentication__FrontendBaseUrl)" ]; then
  FB_PORT="$(getenv UI_PORT)"; [ -n "$FB_PORT" ] || FB_PORT=4200
  setenv Authentication__FrontendBaseUrl "http://localhost:$FB_PORT"
fi
# Stable secrets: generate once; --reset already blanked them so they regenerate on a fresh DB.
# -d '\r\n', not just '\n': the MSYS2/mingw64 openssl that ships with Git for Windows wraps base64
# output at 64 chars using CRLF line endings, not bare LF. Stripping only '\n' left a stray '\r'
# embedded mid-key, which rendered as a wrapped line in .env and failed the backend's key validation.
[ -n "$(getenv Encryption__MasterKey)" ] || setenv Encryption__MasterKey "$(openssl rand -base64 96 | tr -d '\r\n')"
[ -n "$(getenv Authentication__JwtSharedSecret)" ] || setenv Authentication__JwtSharedSecret "$(openssl rand -hex 32)"
# The studio sends this as a bearer on every agent call and the agent rejects any call without it. Both read .env.
[ -n "$(getenv Agent__ApiAuthToken)" ] || setenv Agent__ApiAuthToken "$(openssl rand -hex 32)"

if [ "$MODEL" = anthropic ]; then
  KEY="$(resolve "$F_ANTHROPIC" ANTHROPIC_API_KEY 'Anthropic API key' secret)"
  setenv ANTHROPIC_API_KEY "$KEY"
  setenv CLAUDE_MODEL "claude-sonnet-5-5"
  setenv CLAUDE_EXTRA_MODELS "claude-opus-5-5"
  # A gateway URL left over from a previous provider choice would make the agent send this key to the
  # gateway instead of api.anthropic.com (key + URL = "proxy in front of Anthropic"). Warn, don't clear.
  [ -z "$(getenv ANTHROPIC_BASE_URL)" ] || echo "    note: ANTHROPIC_BASE_URL is still set in .env — the agent will send your Anthropic key THERE, not to api.anthropic.com. Clear it (or ./run.sh --reset) unless that's intended."
  # Existing AWS creds/region in .env are left untouched (only --reset clears them). The region default
  # is still needed: the agent's title LLM is Bedrock-only, and a valid region keeps its client from
  # crash-looping on a malformed endpoint. With no AWS creds the title call no-ops (caught).
  [ -n "$(getenv AWS_REGION)" ] || setenv AWS_REGION "us-east-1"
elif [ "$MODEL" = bedrock-instance-role ]; then
  # No static keys: the agent's credential chain falls through to IMDS and picks up the instance
  # role. Empty AWS_ACCESS_KEY_ID/AWS_SECRET_ACCESS_KEY (which compose always passes) do NOT
  # short-circuit that chain, so we deliberately blank them rather than unsetting them.
  #
  # This arm (and gateway's ANTHROPIC_API_KEY blank) still blanks credentials outside --reset. That is
  # not credential hygiene (the other arms deliberately leave .env alone) — it is load-bearing: a leftover
  # static key, Anthropic key or gateway URL would win the precedence chain and the instance role would
  # never be consulted.
  RG="$F_AWS_REGION"
  # Re-runs are silent: a region already in .env is reused without re-probing (same as the other
  # providers, which aren't re-validated either). --reset or a blank AWS_REGION forces a fresh probe.
  [ -z "$RG" ] && [ -z "${BEDROCK_REGION:-}" ] && RG="$(getenv AWS_REGION)"
  if [ -z "$RG" ]; then
    # Probe when --model was passed directly (the menu path already resolved a region).
    if [ -z "${BEDROCK_REGION:-}" ]; then
      echo "==> Verifying instance-role Bedrock access…"
      # Unlike the menu path, failing here is correct — you asked for this provider explicitly, so we
      # refuse rather than silently fall back. But still guard the greps (see the note above) so the
      # failure is a clear message and not an abort with no output.
      if ! IR_OUT="$(./scripts/detect-bedrock.sh "$BEDROCK_PROBE_MODEL" 2>/dev/null)"; then
        WHY="$(printf '%s\n' "$IR_OUT" | grep -E '^BEDROCK_REASON=' | cut -d= -f2- || true)"
        echo "Instance-role Bedrock access is not available: ${WHY:-probe produced no result (missing python3?)}" >&2
        echo "Use --model anthropic or --model bedrock with explicit keys." >&2; exit 1
      fi
      IR_VARS="$(printf '%s\n' "$IR_OUT" | grep -E '^(BEDROCK_REGION|AWS_ROLE|CONTAINER_IMDS)=' \
                 | sed -E 's/^([A-Z_]+)=(.*)$/\1="\2"/' || true)"
      [ -n "$IR_VARS" ] && eval "$IR_VARS"
      # Same ok|blocked|unknown:<why> distinction as the menu: refuse only a proven block. An
      # unverifiable check is not evidence of a problem, and you asked for this provider explicitly.
      case "${CONTAINER_IMDS:-}" in
        ok) ;;
        blocked) echo "Containers cannot reach IMDS (IMDSv2 hop limit) — raise --http-put-response-hop-limit to 2, or use explicit keys." >&2; exit 1 ;;
        *) echo "    note: could not verify container IMDS access (${CONTAINER_IMDS#unknown:}) — proceeding. If the agent fails to authenticate, raise the IMDSv2 hop limit to 2." >&2 ;;
      esac
    fi
    RG="$BEDROCK_REGION"
  fi
  for k in AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN ANTHROPIC_API_KEY ANTHROPIC_BASE_URL; do setenv "$k" ""; done
  setenv AWS_REGION "$RG"
  setenv CLAUDE_MODEL "$BEDROCK_PROBE_MODEL"
  setenv CLAUDE_EXTRA_MODELS "$BEDROCK_EXTRA_MODELS"
  echo "    using EC2 instance role${AWS_ROLE:+ ($AWS_ROLE)} for Bedrock in $RG — no keys stored in .env."
elif [ "$MODEL" = bedrock ]; then
  AK="$(resolve "$F_AWS_KEY" AWS_ACCESS_KEY_ID 'AWS access key id')"
  SK="$(resolve "$F_AWS_SECRET" AWS_SECRET_ACCESS_KEY 'AWS secret access key' secret)"
  ST="$F_AWS_TOKEN"; [ -z "$ST" ] && ST="$(getenv AWS_SESSION_TOKEN)"
  RG="$F_AWS_REGION"; [ -z "$RG" ] && RG="$(getenv AWS_REGION)"; [ -z "$RG" ] && RG="us-west-2"
  setenv AWS_ACCESS_KEY_ID "$AK"; setenv AWS_SECRET_ACCESS_KEY "$SK"; setenv AWS_SESSION_TOKEN "$ST"; setenv AWS_REGION "$RG"
  setenv CLAUDE_MODEL "$BEDROCK_PROBE_MODEL"
  setenv CLAUDE_EXTRA_MODELS "$BEDROCK_EXTRA_MODELS"
  # The agent picks its provider by precedence ANTHROPIC_API_KEY → gateway → Azure → Bedrock (docker-compose.yml),
  # so a leftover Anthropic key silently wins over Bedrock. We no longer clear it (only --reset does) — warn.
  [ -z "$(getenv ANTHROPIC_API_KEY)" ] || echo "    note: ANTHROPIC_API_KEY is still set in .env — the agent prefers it over Bedrock. Clear it (or ./run.sh --reset) to force Bedrock."
  [ -z "$(getenv ANTHROPIC_BASE_URL)" ] || echo "    note: ANTHROPIC_BASE_URL is still set in .env — the agent prefers a gateway over Bedrock. Clear it (or ./run.sh --reset) to force Bedrock."
elif [ "$MODEL" = gateway ]; then
  # Prompts, validation and the load-bearing ANTHROPIC_API_KEY blank all live in scripts/_provider_gateway.sh.
  provider_gateway_configure || exit 1
elif [ "$MODEL" = subscription ]; then
  # Prompt, validation and the load-bearing ANTHROPIC_API_KEY/ANTHROPIC_BASE_URL blanks live in
  # scripts/_provider_subscription.sh.
  provider_subscription_configure || exit 1
else
  echo "Unknown model '$MODEL' (use anthropic, bedrock, gateway, bedrock-instance-role, or subscription)." >&2; exit 1
fi

# Optional image-tag overrides
[ -n "$F_STUDIO_TAG" ] && setenv STUDIO_TAG "$F_STUDIO_TAG"
[ -n "$F_UI_TAG" ] && setenv UI_TAG "$F_UI_TAG"
[ -n "$F_AGENT_TAG" ] && setenv AGENT_TAG "$F_AGENT_TAG"
for v in STUDIO_TAG UI_TAG; do
  [ -n "$(getenv "$v")" ] || { echo "  .env: $v is not set (pass --${v%_TAG}-tag or set in .env)." >&2; exit 1; }
done

# ── start the stack ───────────────────────────────────────────────────────────
# Name the runtime here, not only when something breaks: auto-detect is presence-based and docker-first,
# so on a box with both installed the choice is otherwise invisible until it goes wrong.
echo "==> Using $(runtime_label)"
# A .env from before the mongo password existed has no line for it, and compose warns about an unset variable on
# the pull, so the pull is given whatever .env holds, blank included.
echo "==> Pulling images…"; MONGO_ROOT_PASSWORD="$(getenv MONGO_ROOT_PASSWORD)" "$RUNTIME" compose pull
# The mongo password is settled here, after the pull and every prompt, so a studio already running from before the
# upgrade keeps a password that works until the start below recreates it with the new one. An install that kept the
# old fixed password by hand, as the dev tags once offered, is treated as having none, so it rotates as well.
[ "$(getenv MONGO_ROOT_PASSWORD)" != "$MONGO_OLD_PASSWORD" ] || setenv MONGO_ROOT_PASSWORD ""
[ -n "$(getenv MONGO_ROOT_PASSWORD)" ] || rotate_old_mongo_password
[ -n "$(getenv MONGO_ROOT_PASSWORD)" ] || setenv MONGO_ROOT_PASSWORD "$(openssl rand -hex 32)"
# The installer mounts extensions/. A bind source the runtime has to create comes out root-owned under rootful docker
# on Linux, which neither fetch-terraform-extension.sh below nor a build could then write.
mkdir -p extensions
echo "==> Starting…"; "$RUNTIME" compose up -d

STUDIO_PORT="$(getenv STUDIO_PORT)"; [ -z "$STUDIO_PORT" ] && STUDIO_PORT=60021
UI_PORT="$(getenv UI_PORT)"; [ -z "$UI_PORT" ] && UI_PORT=4200
API="http://localhost:$STUDIO_PORT"
# Everything below configures the local stack. Pin the target so a remote DUPLO_TARGET/DUPLO_BASE in .env or the
# shell cannot redirect the register-* scripts (they would rewrite the remote platform's agents and LLM mapping).
export DUPLO_TARGET=local DUPLO_BASE="$API"
# Watch the container while waiting (DUPLOAI-6145): a studio that crashes on start must be reported with its exit
# code and log, not left to a dot loop and a login failure that blames the password. The baseline is the restart
# count now, since restart: unless-stopped turns a crash into a restart and an old container may carry some.
STUDIO_RESTARTS0="$(runtime_service_state duplo-ai-studio | awk '{print $3}')"
echo -n "==> Waiting for studio at $API "
STUDIO_UP=0; STUDIO_WAIT_START=$SECONDS
for _ in $(seq 1 90); do
  curl -fsS --max-time 4 "$API/healthz" >/dev/null 2>&1 && { STUDIO_UP=1; echo " ready."; break; }
  STUDIO_STATE="$(runtime_service_state duplo-ai-studio)"
  if runtime_service_died "${STUDIO_RESTARTS0:-0}" "$STUDIO_STATE"; then
    echo " failed."
    echo "The studio container stopped while starting." >&2
    runtime_service_report duplo-ai-studio "$STUDIO_STATE"
    echo "  Fix the cause above, then re-run ./run.sh. This is not a password problem, so don't --reset." >&2
    exit 1
  fi
  echo -n "."; sleep 3
done
if [ "$STUDIO_UP" != 1 ]; then
  # A crash can leave the container "Up" (see runtime_rosetta_check), so a timeout gets the same report.
  echo " timed out."
  echo "The studio did not answer $API/healthz within $(( SECONDS - STUDIO_WAIT_START )) seconds." >&2
  runtime_service_report duplo-ai-studio "$(runtime_service_state duplo-ai-studio)"
  echo "  Fix the cause above, then re-run ./run.sh. This is not a password problem, so don't --reset." >&2
  exit 1
fi

# ── permanent admin token (idempotent) ────────────────────────────────────────
# admin/agents is the agent name; admin/extensions is the same endpoint on a platform that predates it. A token is
# good if either answers 2xx, so a stack built from an older platform image still passes.
token_ok() {
  local r
  for r in admin/agents admin/extensions; do
    curl -fsS -o /dev/null --max-time 6 "$API/v1/aiservicedesk/$r" -H "Authorization: Bearer $1" 2>/dev/null && return 0
  done
  return 1
}
TOK="$(getenv DUPLO_ADMIN_TOKEN)"
if [ -z "$TOK" ] || ! token_ok "$TOK"; then
  echo "==> Minting permanent admin API token…"
  # curl's exit status is kept: a studio that is down or timing out must not be reported as a bad password,
  # because that message points at --reset, which wipes the DB. The token lookup ends in `|| true` so a
  # response without access_token can't abort silently under set -euo pipefail (DUPLOAI-5693).
  LOGIN_RC=0
  LOGIN_RESP="$(curl -sS --max-time 10 -w '\n%{http_code}' -X POST "$API/api/Account/PasswordLogin" -H "Content-Type: application/json" \
        --data "$(E="$EMAIL" P="$PASSWORD" python3 -c 'import json,os;print(json.dumps({"username":os.environ["E"],"password":os.environ["P"]}))')")" || LOGIN_RC=$?
  if [ "$LOGIN_RC" != 0 ]; then
    echo "Studio at $API is not reachable (curl exit $LOGIN_RC) — this is not a password problem, so don't --reset." >&2
    echo "  Check \`${RUNTIME:-docker} compose ps\` and \`${RUNTIME:-docker} compose logs studio\`, then re-run ./run.sh." >&2
    exit 1
  fi
  LOGIN_CODE="${LOGIN_RESP##*$'\n'}"; LOGIN_BODY="${LOGIN_RESP%$'\n'*}"
  JWT="$(printf '%s' "$LOGIN_BODY" | python3 -c 'import sys,json;print(json.load(sys.stdin)["access_token"])' 2>/dev/null || true)"
  if [ -z "$JWT" ]; then
    case "$LOGIN_CODE" in
      5??) echo "Studio at $API returned HTTP $LOGIN_CODE on login — a studio error, not a password problem, so don't --reset." >&2
           echo "  Check \`${RUNTIME:-docker} compose logs studio\`, then re-run ./run.sh." >&2 ;;
      *)   echo "Login failed for $EMAIL (HTTP $LOGIN_CODE) — check the admin email/password (./run.sh --reset to re-enter)." >&2
           case "$LOGIN_BODY" in *mustChangePassword*)
             echo "  The portal wants this password changed: it does not meet the portal password policy." >&2 ;; esac ;;
    esac
    exit 1
  fi
  # (END LOGIN)
  # The server caps active API tokens per user (10). Each mint whose plaintext is lost from .env (a
  # --reset, a fresh .env, a partial run) leaves a stale active token, so re-runs eventually hit the cap
  # and minting 400s. Revoke our own prior 'dev-kit-admin' tokens first so a fresh mint always has room.
  curl -fsS --max-time 10 "$API/v1/aiservicedesk/user/data/apitokens" -H "Authorization: Bearer $JWT" 2>/dev/null \
    | python3 -c 'import sys,json
for t in (json.load(sys.stdin) or []):
    if t.get("name")=="dev-kit-admin" and t.get("isActive"): print(t["id"])' 2>/dev/null \
    | while read -r tid; do
        [ -n "$tid" ] && curl -fsS -o /dev/null -X DELETE "$API/v1/aiservicedesk/user/data/apitokens/$tid" -H "Authorization: Bearer $JWT" 2>/dev/null || true
      done
  RESP="$(curl -sS --max-time 10 -X POST "$API/v1/aiservicedesk/user/data/apitokens" \
        -H "Authorization: Bearer $JWT" -H "Content-Type: application/json" \
        --data '{"name":"dev-kit-admin","expiresAt":null}' 2>/dev/null)"
  PERM="$(printf '%s' "$RESP" | python3 -c 'import sys,json;print(json.load(sys.stdin).get("plainToken",""))' 2>/dev/null)"
  [ -n "$PERM" ] || { echo "Failed to mint API token. Server said: ${RESP:-<no response>}" >&2; exit 1; }
  setenv DUPLO_ADMIN_TOKEN "$PERM"; TOK="$PERM"
  echo "    stored DUPLO_ADMIN_TOKEN (never-expiring)."
else
  echo "==> Existing DUPLO_ADMIN_TOKEN is valid — keeping it."
fi

# ── agent-dev workspace (idempotent, never deleted) ──────────────────────────
WS="$(getenv EXTENSION_DEV_WORKSPACE_ID)"
# Reads the workspace's real name, not just whether the id is valid — an older stack may still be on
# the pre-rename 'extension-dev', and the status line below must report what the platform actually has,
# not assume the new name.
ws_name() {
  [ -n "$1" ] || return 0
  curl -fsS --max-time 6 "$API/v1/aiservicedesk/admin/data/workspaces/$1" -H "Authorization: Bearer $TOK" 2>/dev/null \
    | python3 -c 'import sys,json
try:
    d=json.load(sys.stdin); print(d.get("data",d).get("name",""))
except Exception:
    pass' 2>/dev/null || true
}
WS_NAME="$(ws_name "$WS")"
if [ -z "$WS_NAME" ]; then
  # Find existing by name, else create. Checks the pre-rename 'extension-dev' name too, so a stack set up
  # before the agent-dev rename reuses its workspace instead of getting a second one alongside it.
  read -r WS WS_NAME <<<"$(curl -fsS --max-time 8 "$API/v1/aiservicedesk/admin/data/workspaces" -H "Authorization: Bearer $TOK" 2>/dev/null \
      | python3 -c 'import sys,json
d=json.load(sys.stdin); items=d.get("data",{}); items=items.get("items",items) if isinstance(items,dict) else items
items=items or []
w=next((w for w in items if w.get("name")=="agent-dev"),
    next((w for w in items if w.get("name")=="extension-dev"), None))
print((w["id"]+" "+w["name"]) if w else "")' 2>/dev/null || true)"
  if [ -z "$WS" ]; then
    echo "==> Creating 'agent-dev' workspace…"
    # Everything after this needs the workspace, so a refused create (most often an expired license —
    # the studio answers 400 license_limit_exceeded) stops here with the server's reason, not a traceback.
    WS="$(studio_create_id "$API/v1/aiservicedesk/admin/data/workspaces" '{"name":"agent-dev"}')" \
      || { echo "Could not create the agent-dev workspace — fix the cause above and re-run ./run.sh." >&2; exit 1; }
    WS_NAME="agent-dev"
  fi
  setenv EXTENSION_DEV_WORKSPACE_ID "$WS"
fi
echo "    $WS_NAME workspace: $WS"

# ── UI workspace access (idempotent) ─────────────────────────────────────────
# The UI's accessible-tenants list is permission-set based (no SuperUser bypass), so the admin user
# needs an explicit permission set granting the workspace + a group assigning them to it. Without this
# the login lands on /app/auth/no-tenant-access even though the admin token can hit the APIs.
data_exists() { [ -n "$1" ] && curl -fsS -o /dev/null --max-time 6 "$API/v1/aiservicedesk/admin/data/$2/$1" -H "Authorization: Bearer $TOK" 2>/dev/null; }
# Name uniqueness is enforced on create, so if the .env id is stale but the DB still holds the record
# (e.g. .env hand-edited without --wipe) look it up by name before creating — mirrors the workspace block.
data_id_by_name() { # collection name
  curl -fsS --max-time 8 "$API/v1/aiservicedesk/admin/data/$1" -H "Authorization: Bearer $TOK" 2>/dev/null \
    | N="$2" python3 -c 'import sys,json,os
d=json.load(sys.stdin); items=d.get("data",{}); items=items.get("items",items) if isinstance(items,dict) else items
print(next((x["id"] for x in (items or []) if x.get("name")==os.environ["N"]), ""))' 2>/dev/null || true
}
PS="$(getenv EXTENSION_DEV_PERMSET_ID)"
if ! data_exists "$PS" permissionset; then
  PS="$(data_id_by_name permissionset agent-dev-access)"
  # Pre-rename fallback: reuse a stack's existing 'extension-dev-access' instead of creating a second one.
  [ -z "$PS" ] && PS="$(data_id_by_name permissionset extension-dev-access)"
  if [ -z "$PS" ]; then
    echo "==> Creating 'agent-dev-access' permission set…"
    PS="$(studio_create_id "$API/v1/aiservicedesk/admin/data/permissionset" \
        "$(W="$WS" python3 -c 'import json,os;print(json.dumps({"name":"agent-dev-access","allowedWorkspaces":[{"workspaceId":os.environ["W"]}]}))')")" \
      || echo "    (permission set not created — UI access to the workspace must be granted by hand)" >&2
  fi
  [ -n "$PS" ] && setenv EXTENSION_DEV_PERMSET_ID "$PS"
fi
PSG="$(getenv EXTENSION_DEV_PERMSETGROUP_ID)"
if ! data_exists "$PSG" permissionsetgroup; then
  PSG="$(data_id_by_name permissionsetgroup agent-dev-group)"
  # Pre-rename fallback: reuse a stack's existing 'extension-dev-group' instead of creating a second one.
  [ -z "$PSG" ] && PSG="$(data_id_by_name permissionsetgroup extension-dev-group)"
  if [ -z "$PSG" ]; then
    echo "==> Assigning $EMAIL to the permission set…"
    PSG="$(studio_create_id "$API/v1/aiservicedesk/admin/data/permissionsetgroup" \
        "$(P="$PS" E="$EMAIL" python3 -c 'import json,os;print(json.dumps({"name":"agent-dev-group","permissionSets":[os.environ["P"]],"userStringHandle":[os.environ["E"]]}))')")" \
      || echo "    (permission set group not created — assign $EMAIL to the permission set by hand)" >&2
  fi
  [ -n "$PSG" ] && setenv EXTENSION_DEV_PERMSETGROUP_ID "$PSG"
fi
echo "    UI access granted to $EMAIL (permission set $PS) — re-login if the workspace isn't listed yet (the assignment is cached)."

# ── register + attach the agent to the agent-dev workspace (idempotent) ──────
# Provisioning tickets are assigned from the workspace's agent list, so the workspace needs an agent.
echo "==> Registering + attaching the AI agent to $WS_NAME workspace…"
./scripts/register-agent.sh "$WS" || echo "    (agent registration failed — run DUPLO_TARGET=local ./scripts/register-agent.sh $WS manually)"

# ── starter devops skill + persona, attached to the workspace (idempotent) ───────
# A workspace with no persona gives the agent no role, so seed one worked example of the
# Skill → Persona → Workspace chain. Both are adopted by name on later runs, never rewritten, so
# whatever you edit in the UI survives. Non-fatal, like the agent/LLM/KB registrations around it.
PERSONA_LINE=""
echo "==> Registering + attaching 'devops' persona to $WS_NAME workspace…"
if ./scripts/register-persona.sh "$WS"; then
  PERSONA_LINE="
  Persona   devops (skill: devops) → attached — edit both under AI Admin → Skills / Personas"
else
  echo "    (persona registration failed — run DUPLO_TARGET=local ./scripts/register-persona.sh $WS manually)"
fi

# ── vendor the Terraform agent's source (idempotent, never fatal) ────────────
# Puts the real, shipping Terraform agent's SOURCE in extensions/terraform — no .git, no upstream,
# theirs to edit. Deliberately non-fatal: a private/unreachable source repo, or no network, must not
# stop the platform from coming up. The getting started walkthrough for it is coming soon.
TF_EXT_LINE=""
if [ -d extensions/terraform ]; then
  TF_EXT_LINE="
  Terraform extensions/terraform (source, already present — yours to edit)"
elif ./scripts/fetch-terraform-extension.sh; then
  TF_EXT_LINE="
  Terraform extensions/terraform (source vendored — build + load it with ./scripts/build-extension.sh)"
else
  echo "    (Terraform agent not vendored — re-run ./scripts/fetch-terraform-extension.sh when you can reach the repo)"
fi

# ── register the model the agent runs on as the System default (every provider) ───
# The studio registers no LLM model of its own, so without this the ticket LLM picker has nothing to
# offer whichever provider you picked. register-llm.sh reads CLAUDE_MODEL + CLAUDE_EXTRA_MODELS from .env
# — already set above to the right ids per provider (bare claude-* for direct Anthropic, us.anthropic.*
# for either Bedrock mode) — so the same call registers the correct variants, makes them the only System
# models, and CLAUDE_MODEL the default.
LLM_LINE=""
case "$MODEL" in
  anthropic)             LLM_DESC="direct Anthropic" ;;
  bedrock)               LLM_DESC="AWS Bedrock" ;;
  gateway)               LLM_DESC="LLM Gateway" ;;
  subscription)          LLM_DESC="Claude Code subscription" ;;
  bedrock-instance-role) LLM_DESC="AWS Bedrock via EC2 instance role" ;;
esac
echo "==> Registering $(getenv CLAUDE_MODEL) ($LLM_DESC) as the System default LLM…"
if LLM_PROVIDER_LABEL="$LLM_DESC" ./scripts/register-llm.sh; then
  LLM_LINE="
  LLM       System default → $(getenv CLAUDE_MODEL) ($LLM_DESC)"
  [ -z "$(getenv CLAUDE_EXTRA_MODELS)" ] || LLM_LINE="$LLM_LINE; also available: $(getenv CLAUDE_EXTRA_MODELS)"
else
  echo "    (LLM registration failed — run DUPLO_TARGET=local ./scripts/register-llm.sh manually)"
fi

# ── wire the local Qdrant into a usable Knowledge Base (idempotent) ───────────
# Non-fatal on purpose, like the agent and LLM registrations above: a Knowledge Base that failed to
# configure must never stop the platform coming up.
KB_LINE=""
echo "==> Configuring Qdrant knowledge base…"
KB_RC=0
./scripts/register-qdrant.sh "$WS" || KB_RC=$?
case "$KB_RC" in
  0) KB_LINE="
  KB        collection devkit-docs on local-qdrant (uploads need AWS Bedrock — see docs/configuration.md)" ;;
  # 3 = provider and scope created, collection skipped (no embedding model seeded yet). Not a failure,
  # but the collection does not exist, so the banner must not claim it.
  3) KB_LINE="
  KB        local-qdrant registered; collection skipped — re-run DUPLO_TARGET=local ./scripts/register-qdrant.sh" ;;
  *) echo "    (knowledge base setup failed — run DUPLO_TARGET=local ./scripts/register-qdrant.sh manually)" ;;
esac

# ── install the dev-kit's default agents (idempotent, never fatal) ─────────
# DEVKIT_EXTENSIONS is defined above, before the stack starts (see "the dev-kit's default agents"). An id the
# catalog doesn't list or offers no version of is skipped; one already current, pinned or being installed is left
# alone. Non-fatal, like the KB step above: an agent that failed to install must never stop the platform
# coming up.
EXT_LINE=""
echo "==> Installing default agents…"
# Checked first: bash 3.2 (macOS) under set -u aborts on "${DEVKIT_EXTENSIONS[@]}" when the list is empty.
if [ ${#DEVKIT_EXTENSIONS[@]} -eq 0 ]; then
  echo "    (DEVKIT_EXTENSIONS is empty — nothing to install)"
elif ./scripts/install-extensions.sh "${DEVKIT_EXTENSIONS[@]}"; then
  EXT_LINE="
  Agent ${DEVKIT_EXTENSIONS[*]} → installed or skipped, see the output above"
else
  echo "    (agent install incomplete — re-run ./scripts/install-extensions.sh ${DEVKIT_EXTENSIONS[*]})"
fi

# ── where to open the portal ──────────────────────────────────────────────────
# Authentication__FrontendBaseUrl is the configured portal address, so a customised host shows up in the
# banner instead of a localhost link a browser elsewhere can't use. A stored localhost URL, though, is only
# ever run.sh's own default (written once, above): it goes stale when UI_PORT is moved — the fix
# docs/troubleshooting.md gives for a port clash — and is "http://localhost:" on installs whose UI_PORT was
# blank at that first write. So localhost always follows the current UI_PORT; any other host is shown as-is.
portal_url() { # stored-FrontendBaseUrl ui-port
  local u="${1%/}"
  case "$u" in
    ''|http://localhost:*|http://127.0.0.1:*) printf 'http://localhost:%s' "$2" ;;
    *) printf '%s' "$u" ;;
  esac
}
PORTAL_URL="$(portal_url "$(getenv Authentication__FrontendBaseUrl)" "$UI_PORT")"
# The studio wait above says nothing about the UI container, so check it before telling anyone to open it.
# Probed on localhost:$UI_PORT — what this machine can reach — whatever address the banner shows. Short and
# non-fatal: a slow UI gets a warning in the final message, not a failed run.
PORTAL_UP=0
echo -n "==> Waiting for the portal at http://localhost:$UI_PORT "
for _ in $(seq 1 10); do
  curl -fsS -o /dev/null --max-time 3 "http://localhost:$UI_PORT/" 2>/dev/null && { PORTAL_UP=1; echo " ready."; break; }
  echo -n "."; sleep 3
done
[ "$PORTAL_UP" = 1 ] || echo " not answering yet."

# The last thing the run prints: what to open, and how to sign in. It goes after the build/deploy tips on
# purpose — a URL inside the status block scrolled off behind them and was easy to miss.
portal_open_message() { # url email up(0|1)
  local url="$1" email="$2" up="$3" port
  echo
  echo "==> Open the portal in your browser:  $url"
  echo "    Sign in as $email with the admin password you set."
  [ "$up" = 1 ] || echo "    ⚠ The portal isn't answering yet — give it a minute; if it still won't load, see docs/troubleshooting.md."
  # Over SSH, localhost is the remote machine, not the browser's. Say how to tunnel the port across.
  case "$url" in
    http://localhost:*|http://127.0.0.1:*)
      if [ -n "${SSH_CONNECTION-}" ]; then
        port="${url##*:}"; port="${port%%/*}"
        echo "    (You're on SSH. From your own machine run:  ssh -L $port:localhost:$port <user>@<this-host>  — then open the URL there.)"
      fi ;;
  esac
  return 0
}

PROVIDER_DESC="$MODEL"
[ "$MODEL" = bedrock-instance-role ] && PROVIDER_DESC="bedrock via EC2 instance role${AWS_ROLE:+ ($AWS_ROLE)} @ $(getenv AWS_REGION) — no keys in .env"
[ "$MODEL" = gateway ] && PROVIDER_DESC="LLM gateway @ $(getenv ANTHROPIC_BASE_URL)"
[ "$MODEL" = subscription ] && PROVIDER_DESC="Claude Code subscription (model $(getenv CLAUDE_MODEL)) — your own token, local dev only"

cat <<EOF

✔ Platform ready (provider: $PROVIDER_DESC)
  UI        $PORTAL_URL     (login: $EMAIL)
  API       $API
  Workspace $WS_NAME  ($WS)  ·  AI agent registered + attached
  Token     DUPLO_ADMIN_TOKEN set in .env (permanent)
  License   ${LICENSE_STATUS:-set in .env} (Licensing__Token)$PERSONA_LINE$LLM_LINE$KB_LINE$EXT_LINE$TF_EXT_LINE

Build & deploy your agent (scripts read the target from .env — no DUPLO_BASE= prefix needed):
  ./scripts/build-extension.sh  extensions/<name>               # your agents live in extensions/<name>/
  # the installer service loads each build in extensions/<name>/dist/ by itself, within about 20 seconds
  # without the installer, or on a remote target: ./scripts/deploy-extension.sh extensions/<name>/dist/agent.zip
  # or build every agent:        ./scripts/build-all.sh
  # or build a bundled sample:   ./scripts/build-extension.sh samples/helloworld
  #   then load it, since the installer reads only extensions/:
  #   ./scripts/deploy-extension.sh samples/helloworld/dist/agent.zip
  # re-attach the agent to another workspace: DUPLO_TARGET=local ./scripts/register-agent.sh <workspace-id>
  # attach the devops persona elsewhere:       DUPLO_TARGET=local ./scripts/register-persona.sh <workspace-id>
EOF
portal_open_message "$PORTAL_URL" "$EMAIL" "$PORTAL_UP"
