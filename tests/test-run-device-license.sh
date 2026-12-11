#!/usr/bin/env bash
# Checks run.sh's license step, which gets the license through device sign-in: run.sh asks the license
# server for a short code, the person confirms it (and their email) in a browser, and run.sh polls until
# the server hands over the license. The email confirmed in the browser becomes the admin login.
#
# This extracts the license helpers and the license block straight from run.sh (not a copy) and runs them
# in a fresh bash under `set -euo pipefail` against a stub license server on 127.0.0.1 (python3
# http.server, a random free port) that answers from a scripted list. Nothing here starts the stack or
# touches the real .env or the real license server.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
PASS=0; FAIL=0
t()   { printf '  %s … ' "$1"; }
ok()  { echo "ok"; PASS=$((PASS+1)); }
bad() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }

if ! python3 -c 'print(1)' >/dev/null 2>&1; then echo "SKIP: no working python3 on PATH"; exit 0; fi

echo "run.sh device-sign-in license:"

t "run.sh is syntactically valid"
if bash -n run.sh; then ok; else bad "bash -n run.sh failed"; fi

HELPERS="$(awk '/^# ── license helpers/,/^# \(END LICENSE HELPERS\)$/' run.sh)"
BLOCK="$(awk '/^# ── license \(BEGIN LICENSE BLOCK\)/,/^# \(END LICENSE BLOCK\)$/' run.sh)"
# One function verbatim: a one-liner is its own line, otherwise everything up to the closing "}" line.
fn() { awk -v f="$1() {" 'index($0,f)==1{on=1; print; if ($0 ~ /}$/) exit; next} on{print; if ($0=="}") exit}' run.sh; }
FUNCS="$(for f in getenv setenv delenv strip_term_noise prompt email_valid; do fn "$f"; done)"
t "license helpers, license block and .env helpers are found in run.sh"
if printf '%s' "$HELPERS" | grep -q 'END LICENSE HELPERS' && printf '%s' "$BLOCK" | grep -q 'END LICENSE BLOCK' \
   && printf '%s' "$FUNCS" | grep -q '^delenv() {'; then ok
else bad "missing: helpers=$(printf '%s' "$HELPERS" | wc -l) block=$(printf '%s' "$BLOCK" | wc -l) delenv?"; echo; echo "$PASS passed, $FAIL failed"; exit 1; fi

t "the old trial / recovery / poll code is gone"
if ! grep -qE 'license_request|license_recover|license_poll|/api/licenses/trial' run.sh; then ok; else bad "old licensing code still in run.sh"; fi

WORK="$(mktemp -d)"
SPID=""
cleanup() { [ -n "$SPID" ] && kill "$SPID" 2>/dev/null; rm -rf "$WORK"; }
trap cleanup EXIT

# A license-shaped JWT for $1 (unsigned: run.sh only reads the payload; the studio verifies the signature).
jwt_for() {
  E="$1" python3 -c '
import base64,json,os,time
b=lambda d: base64.urlsafe_b64encode(json.dumps(d).encode()).decode().rstrip("=")
print(b({"alg":"RS256","typ":"JWT"})+"."+b({"email":os.environ["E"],"exp":int(time.time())+30*86400,"iss":"duplocloud-console"})+".c2ln")'
}
LICENSE="$(jwt_for dev@example.com)"
DEVCODE="dc_SECRET_poll_token_0123456789abcdefghijk"

# The stub license server. $1 = JSON list of [status, body] answers to /api/device/token/, served in order
# (the last one repeats). Every request is logged to $WORK/requests as "<epoch-float> <path> <body>".
cat > "$WORK/stub.py" <<'PY'
import json,os,sys,time
from http.server import BaseHTTPRequestHandler,HTTPServer
work=sys.argv[1]; answers=json.load(open(work+"/answers.json")); devcode=sys.argv[2]
class H(BaseHTTPRequestHandler):
    n=0
    def log_message(self,*a): pass
    def do_POST(self):
        body=self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
        with open(work+"/requests","a") as f: f.write("%.3f %s %s %s\n"%(time.time(),self.path,self.headers.get("User-Agent"),body))
        if self.path=="/api/device/code/":
            st,d=201,{"device_code":devcode,"user_code":"KXRD-7MPQ",
                      "verification_uri":"http://127.0.0.1/device/",
                      "verification_uri_complete":"http://127.0.0.1/device/?code=KXRD-7MPQ",
                      "expires_in":900,"interval":1}
            # An older or odd server that sends only the prefilled link: run.sh must still drop the code.
            if os.path.exists(work+"/complete_only"): del d["verification_uri"]
        elif self.path=="/api/device/token/" and os.path.exists(work+"/hold"):
            st,d=400,{"error":"authorization_pending","detail":"waiting"}   # held: stay pending until released
        elif self.path=="/api/device/token/":
            st,d=answers[min(H.n,len(answers)-1)]; H.n+=1
        else: st,d=404,{"detail":"not found"}
        raw=(d if isinstance(d,str) else json.dumps(d)).encode()
        self.send_response(st); self.send_header("Content-Type","application/json")
        self.send_header("Content-Length",str(len(raw))); self.end_headers(); self.wfile.write(raw)
s=HTTPServer(("127.0.0.1",0),H)
open(work+"/port","w").write(str(s.server_address[1]))
s.serve_forever()
PY

start_stub() { # answers-json
  [ -n "$SPID" ] && { kill "$SPID" 2>/dev/null; wait "$SPID" 2>/dev/null; }
  rm -f "$WORK/port" "$WORK/requests" "$WORK/hold" "$WORK/complete_only" "$WORK/browser"; printf '%s' "$1" > "$WORK/answers.json"
  python3 "$WORK/stub.py" "$WORK" "$DEVCODE" & SPID=$!
  for _ in $(seq 1 50); do [ -s "$WORK/port" ] && break; sleep 0.1; done
  PORT="$(cat "$WORK/port")"
}

# Runs the real helpers + license block in a fresh bash under set -euo pipefail, stdin not a terminal.
# $1 = initial .env contents; extra VAR=value pairs go in the environment (F_LICENSE, F_EMAIL, LICENSE_WAIT_SECS).
# Prints the block's stdout then "EMAIL=<value>" (only if it completed) and "rc=<status>"; stderr in $ERRF.
ERRF="$WORK/stderr"
run_block() { # envfile-contents [VAR=value …]
  local envc="$1"; shift
  printf '%s\n' "$envc" > "$WORK/.env"
  env "$@" WORK="$WORK" HELPERS="$HELPERS" BLOCK="$BLOCK" FUNCS="$FUNCS" bash -c '
    set -euo pipefail
    cd "$WORK"; ENV=.env
    NONINTERACTIVE="${NONINTERACTIVE:-0}"; F_LICENSE="${F_LICENSE:-}"; F_EMAIL="${F_EMAIL:-}"; RESET="${RESET:-0}"
    RUNTIME=""   # no container runtime here: studio_initialised goes by DUPLO_ADMIN_TOKEN alone
    eval "$FUNCS"; eval "$HELPERS"; eval "$BLOCK"
    echo "EMAIL=$EMAIL"' </dev/null 2>"$ERRF"
  echo "rc=$?"
}
envfile() { printf 'LICENSE_API_URL=http://127.0.0.1:%s\n%s' "$PORT" "${1-}"; }
token_polls() { grep -c ' /api/device/token/ ' "$WORK/requests" 2>/dev/null || echo 0; }

# ── happy path ────────────────────────────────────────────────────────────────
start_stub "[[400,{\"error\":\"authorization_pending\",\"detail\":\"waiting\"}],[400,{\"error\":\"authorization_pending\",\"detail\":\"waiting\"}],[200,{\"status\":\"approved\",\"license\":\"$LICENSE\",\"expires_at\":\"2027-01-01T00:00:00Z\",\"email\":\"dev@example.com\"}]]"
out="$(run_block "$(envfile 'LICENSE_TRIAL_UUID=11111111-2222-3333-4444-555555555555
LICENSE_RECOVERY_UUID=
LICENSE_REQUEST_EMAIL=old@example.com
Licensing__Token=')")"
t "pending, pending, approved → Licensing__Token written, EMAIL from the response"
if printf '%s' "$out" | grep -qx 'rc=0' && grep -qxF "Licensing__Token=$LICENSE" "$WORK/.env" \
   && printf '%s' "$out" | grep -qx 'EMAIL=dev@example.com'; then ok; else bad "out=$out stderr=$(cat "$ERRF")"; fi
t "polled three times, with the dev kit's User-Agent"
if [ "$(token_polls)" = 3 ] && grep -q ' /api/device/code/ duplo-ai-extension-devkit run.sh ' "$WORK/requests"; then ok
else bad "requests=$(cat "$WORK/requests")"; fi
t "prints the one-time code, then the page to open it on"
if printf '%s' "$out" | grep -qxF '    First copy your one-time code: KXRD-7MPQ' \
   && printf '%s' "$out" | grep -qxF '    Then open http://127.0.0.1/device/ in a browser and enter it.' \
   && [ "$(printf '%s' "$out" | grep -nF 'one-time code' | cut -d: -f1)" -lt "$(printf '%s' "$out" | grep -nF 'Then open' | cut -d: -f1)" ]
then ok; else bad "out=$out"; fi
t "the URL never carries the code"
if ! printf '%s' "$out" | grep -qF '?code='; then ok; else bad "out=$out"; fi
t "no terminal → no \"Press Enter\" prompt"
if ! printf '%s' "$out" | grep -qF 'Press Enter'; then ok; else bad "out=$out"; fi
t "LICENSE_TRIAL_UUID, LICENSE_RECOVERY_UUID and LICENSE_REQUEST_EMAIL lines are removed from .env"
if ! grep -qE '^(LICENSE_TRIAL_UUID|LICENSE_RECOVERY_UUID|LICENSE_REQUEST_EMAIL)=' "$WORK/.env"; then ok; else bad "$(cat "$WORK/.env")"; fi
t "the device code never reaches .env, stdout or stderr"
if ! grep -qF "$DEVCODE" "$WORK/.env" "$ERRF" && ! printf '%s' "$out" | grep -qF "$DEVCODE"; then ok; else bad "device code leaked"; fi

# ── slow_down ─────────────────────────────────────────────────────────────────
start_stub "[[400,{\"error\":\"authorization_pending\",\"detail\":\"\"}],[400,{\"error\":\"slow_down\",\"detail\":\"\"}],[200,{\"status\":\"approved\",\"license\":\"$LICENSE\",\"expires_at\":null,\"email\":\"dev@example.com\"}]]"
out="$(run_block "$(envfile)")"
t "slow_down → the next poll waits at least interval + 5 seconds"
gap="$(grep ' /api/device/token/ ' "$WORK/requests" | awk 'NR==2{a=$1} NR==3{b=$1} END{printf "%d", (b-a)}')"
if printf '%s' "$out" | grep -qx 'rc=0' && [ "${gap:-0}" -ge 6 ]; then ok; else bad "gap=$gap out=$out stderr=$(cat "$ERRF")"; fi

# ── access_denied ─────────────────────────────────────────────────────────────
start_stub '[[400,{"error":"access_denied","detail":"The request was denied in the browser."}]]'
out="$(run_block "$(envfile)")"
t "access_denied → prints the server's detail and exits 1, nothing written"
if printf '%s' "$out" | grep -qx 'rc=1' && grep -qF 'The request was denied in the browser.' "$ERRF" \
   && ! grep -q '^Licensing__Token=.' "$WORK/.env"; then ok; else bad "out=$out stderr=$(cat "$ERRF")"; fi

# ── other 4xx ─────────────────────────────────────────────────────────────────
start_stub '[[400,{"error":"invalid_grant","detail":"That device code is not valid."}]]'
out="$(run_block "$(envfile)")"
t "another 4xx (invalid_grant) → prints the detail and exits 1"
if printf '%s' "$out" | grep -qx 'rc=1' && grep -qF 'That device code is not valid.' "$ERRF"; then ok
else bad "out=$out stderr=$(cat "$ERRF")"; fi

# ── expired_token, non-interactive ────────────────────────────────────────────
start_stub '[[400,{"error":"expired_token","detail":"The code expired."}]]'
out="$(run_block "$(envfile)")"
t "expired_token with no terminal → exits 1 with \"run ./run.sh again\""
if printf '%s' "$out" | grep -qx 'rc=1' && grep -qF 'run ./run.sh again' "$ERRF"; then ok
else bad "out=$out stderr=$(cat "$ERRF")"; fi

# ── 5xx and 429 are transient ─────────────────────────────────────────────────
start_stub "[[500,\"<html>Bad gateway</html>\"],[429,{\"detail\":\"Request was throttled.\"}],[200,{\"status\":\"approved\",\"license\":\"$LICENSE\",\"expires_at\":null,\"email\":\"dev@example.com\"}]]"
out="$(run_block "$(envfile)")"
t "a 500 and a 429 are ridden out; the license still arrives"
if printf '%s' "$out" | grep -qx 'rc=0' && grep -qxF "Licensing__Token=$LICENSE" "$WORK/.env"; then ok
else bad "out=$out stderr=$(cat "$ERRF")"; fi

# ── deadline ──────────────────────────────────────────────────────────────────
start_stub '[[400,{"error":"authorization_pending","detail":""}]]'
out="$(run_block "$(envfile)" LICENSE_WAIT_SECS=2)"
t "LICENSE_WAIT_SECS caps the wait; timing out exits 1 with \"run ./run.sh again\""
if printf '%s' "$out" | grep -qx 'rc=1' && grep -qF 'run ./run.sh again' "$ERRF"; then ok
else bad "out=$out stderr=$(cat "$ERRF")"; fi

# ── a bad license from the server ─────────────────────────────────────────────
start_stub '[[200,{"status":"approved","license":"not-a-jwt","expires_at":null,"email":"dev@example.com"}]]'
out="$(run_block "$(envfile)")"
t "an approved response whose license isn't a JWT → not written, exit 1"
if printf '%s' "$out" | grep -qx 'rc=1' && ! grep -q '^Licensing__Token=not-a-jwt' "$WORK/.env"; then ok
else bad "out=$out stderr=$(cat "$ERRF")"; fi

# ── a reply that isn't from DuploCloud ────────────────────────────────────────
start_stub '[[403,"<html><body>Access denied by corporate proxy</body></html>"]]'
out="$(run_block "$(envfile)")"
t "a non-JSON 4xx → exit 1 with a proxy/firewall hint, not the HTML"
if printf '%s' "$out" | grep -qx 'rc=1' && grep -qF 'DuploCloud returned HTTP 403 (not a DuploCloud reply — a proxy or firewall?)' "$ERRF" \
   && ! grep -q 'corporate proxy' "$ERRF"; then ok; else bad "out=$out stderr=$(cat "$ERRF")"; fi

# ── the admin email is the token's claim ──────────────────────────────────────
start_stub "[[200,{\"status\":\"approved\",\"license\":\"$LICENSE\",\"expires_at\":null,\"email\":\"someone@else.com\"}]]"
out="$(run_block "$(envfile)")"
t "EMAIL comes from the license's claim; a different response email is warned about"
if printf '%s' "$out" | grep -qx 'rc=0' && printf '%s' "$out" | grep -qx 'EMAIL=dev@example.com' \
   && grep -qF 'sign-in was for someone@else.com, but the license is for dev@example.com' "$ERRF"; then ok
else bad "out=$out stderr=$(cat "$ERRF")"; fi

# ── a new license for another address on a studio already set up ──────────────
OLDLIC="$(jwt_for old@example.com)"
APPROVED="[[200,{\"status\":\"approved\",\"license\":\"$LICENSE\",\"expires_at\":null,\"email\":\"dev@example.com\"}]]"
start_stub "$APPROVED"
out="$(run_block "$(envfile 'Licensing__Token=
Authentication__LocalAdminEmail=old@example.com
Authentication__SuperUsers=old@example.com
DUPLO_ADMIN_TOKEN=tok')")"
t "initialised studio + browser license for another address → exit 1, token NOT saved, admin unchanged, both ways out named"
if printf '%s' "$out" | grep -qx 'rc=1' && grep -qx 'Licensing__Token=' "$WORK/.env" \
   && grep -qx 'Authentication__LocalAdminEmail=old@example.com' "$WORK/.env" \
   && grep -qx 'Authentication__SuperUsers=old@example.com' "$WORK/.env" \
   && grep -qF 'Your license is for dev@example.com, but this studio was set up for old@example.com' "$ERRF" \
   && grep -qE -- '\./run\.sh --reset +recreate' "$ERRF" && grep -qF -- './run.sh --reset-license' "$ERRF" \
   && ! grep -qF -- '--reset --license' "$ERRF" \
   && ! printf '%s' "$out" | grep -q 'Admin email is now'; then ok
else bad "out=$out stderr=$(cat "$ERRF") env=$(cat "$WORK/.env")"; fi

out="$(run_block "$(envfile "Licensing__Token=$OLDLIC
Authentication__LocalAdminEmail=old@example.com
DUPLO_ADMIN_TOKEN=tok")" F_LICENSE="$LICENSE")"
t "initialised studio + --license for another address → exit 1, previous token untouched, admin unchanged"
if printf '%s' "$out" | grep -qx 'rc=1' && grep -qxF "Licensing__Token=$OLDLIC" "$WORK/.env" \
   && grep -qx 'Authentication__LocalAdminEmail=old@example.com' "$WORK/.env" \
   && grep -qF 'Your license is for dev@example.com, but this studio was set up for old@example.com' "$ERRF" \
   && grep -qF -- './run.sh --reset --license <jwt>' "$ERRF" && ! grep -qE -- '\./run\.sh --reset +recreate' "$ERRF" \
   && ! grep -qF -- './run.sh --reset-license' "$ERRF"; then ok
else bad "out=$out stderr=$(cat "$ERRF") env=$(cat "$WORK/.env")"; fi

# A real --reset blanks the admin email and DUPLO_ADMIN_TOKEN (and the volumes) before the license block.
out="$(run_block "$(envfile "Licensing__Token=$LICENSE
Authentication__LocalAdminEmail=
DUPLO_ADMIN_TOKEN=")" RESET=1)"
t "after --reset → the admin is the license's address (no notice: the old admin was already blanked)"
if printf '%s' "$out" | grep -qx 'rc=0' && printf '%s' "$out" | grep -qx 'EMAIL=dev@example.com' \
   && ! printf '%s' "$out" | grep -q 'Admin email is now'; then ok
else bad "out=$out stderr=$(cat "$ERRF")"; fi

out="$(run_block "$(envfile "Licensing__Token=$OLDLIC
Authentication__LocalAdminEmail=
DUPLO_ADMIN_TOKEN=")" RESET=1 F_LICENSE="$LICENSE")"
t "the named way out, --reset --license <jwt>, stores that license and makes its address the admin"
if printf '%s' "$out" | grep -qx 'rc=0' && printf '%s' "$out" | grep -qx 'EMAIL=dev@example.com' \
   && grep -qxF "Licensing__Token=$LICENSE" "$WORK/.env"; then ok
else bad "out=$out stderr=$(cat "$ERRF")"; fi

start_stub "$APPROVED"
out="$(run_block "$(envfile 'Authentication__LocalAdminEmail=someone.else@example.com')")"
t "uninitialised studio + new license for another address → switched, token saved, with the notice"
if printf '%s' "$out" | grep -qx 'rc=0' && printf '%s' "$out" | grep -qx 'EMAIL=dev@example.com' \
   && grep -qxF "Licensing__Token=$LICENSE" "$WORK/.env" \
   && printf '%s' "$out" | grep -qF '==> Admin email is now dev@example.com (from your license; was someone.else@example.com).'; then ok
else bad "out=$out stderr=$(cat "$ERRF")"; fi

# ── a saved license makes no call, and never switches the admin ───────────────
start_stub '[[500,"should not be called"]]'
out="$(run_block "$(envfile "Licensing__Token=$LICENSE
Authentication__LocalAdminEmail=old@example.com
DUPLO_ADMIN_TOKEN=tok
LICENSE_TRIAL_UUID=11111111-2222-3333-4444-555555555555")")"
t "saved license for another address than the saved admin → no call, warning only, continues with the saved admin"
if printf '%s' "$out" | grep -qx 'rc=0' && printf '%s' "$out" | grep -qx 'EMAIL=old@example.com' && [ ! -s "$WORK/requests" ] \
   && grep -qxF "Licensing__Token=$LICENSE" "$WORK/.env" \
   && grep -qx 'Authentication__LocalAdminEmail=old@example.com' "$WORK/.env" \
   && grep -qF 'this license was issued to dev@example.com, not old@example.com' "$ERRF" \
   && ! printf '%s' "$out" | grep -q 'Admin email is now'; then ok
else bad "out=$out requests=$(cat "$WORK/requests" 2>/dev/null) stderr=$(cat "$ERRF")"; fi
t "an old saved LICENSE_TRIAL_UUID is removed on this path too"
if ! grep -q '^LICENSE_TRIAL_UUID=' "$WORK/.env"; then ok; else bad "$(cat "$WORK/.env")"; fi

out="$(run_block "$(envfile "Licensing__Token=$LICENSE")")"
t "saved license, no saved admin → no call, EMAIL from the token's email claim"
if printf '%s' "$out" | grep -qx 'rc=0' && printf '%s' "$out" | grep -qx 'EMAIL=dev@example.com' && [ ! -s "$WORK/requests" ]; then ok
else bad "out=$out stderr=$(cat "$ERRF")"; fi

out="$(run_block "$(envfile "Licensing__Token=$LICENSE
Authentication__LocalAdminEmail=dev@example.com")")"
t "the same saved admin email → no notice"
if printf '%s' "$out" | grep -qx 'rc=0' && ! printf '%s' "$out" | grep -q 'Admin email is now'; then ok; else bad "out=$out"; fi

out="$(run_block "$(envfile "Licensing__Token=$LICENSE
Authentication__LocalAdminEmail=Dev@Example.com")")"
t "a saved admin email differing only in case keeps its spelling (its login already exists), no notice"
if printf '%s' "$out" | grep -qx 'rc=0' && printf '%s' "$out" | grep -qx 'EMAIL=Dev@Example.com' \
   && ! printf '%s' "$out" | grep -q 'Admin email is now'; then ok; else bad "out=$out"; fi

# ── --license ─────────────────────────────────────────────────────────────────
OTHER="$(jwt_for other@example.com)"
out="$(run_block "$(envfile "Licensing__Token=$LICENSE")" F_LICENSE="$OTHER")"
t "--license <jwt> → stored, no call, EMAIL from its email claim"
if printf '%s' "$out" | grep -qx 'rc=0' && printf '%s' "$out" | grep -qx 'EMAIL=other@example.com' \
   && grep -qxF "Licensing__Token=$OTHER" "$WORK/.env" && [ ! -s "$WORK/requests" ]; then ok
else bad "out=$out stderr=$(cat "$ERRF")"; fi

# ── --email ───────────────────────────────────────────────────────────────────
out="$(run_block "$(envfile "Licensing__Token=$LICENSE")" F_EMAIL=typed@example.com)"
t "--email is ignored with a one-line notice"
if printf '%s' "$out" | grep -qx 'rc=0' && printf '%s' "$out" | grep -qx 'EMAIL=dev@example.com' \
   && grep -qF -- '--email is no longer needed: your admin email comes from the browser step.' "$ERRF"; then ok
else bad "out=$out stderr=$(cat "$ERRF")"; fi

t "run.sh no longer prompts for an admin email"
if ! grep -q "'Admin email'" run.sh; then ok; else bad "an 'Admin email' prompt is still in run.sh"; fi

# ── the Enter-to-open prompt (a real terminal, through a pty) ─────────────────
# A stub "browser" records each URL it is asked to open; run.sh finds it through $BROWSER.
printf '#!/bin/sh\nprintf "%%s\\n" "$1" >> "%s/browser"\n' "$WORK" > "$WORK/browser.sh"; chmod +x "$WORK/browser.sh"
cat > "$WORK/block.sh" <<'SH'
set -euo pipefail
cd "$WORK"; ENV=.env
NONINTERACTIVE="${NONINTERACTIVE:-0}"; F_LICENSE=""; F_EMAIL=""; RESET=0; RUNTIME=""
eval "$FUNCS"; eval "$HELPERS"; eval "$BLOCK"
echo "EMAIL=$EMAIL"
SH
# Runs block.sh with stdin and stdout on a pty. mode "enter": wait for the prompt, let at least two polls go
# by, report whether a browser opened before Enter, press Enter, then release the held approval. mode "plain":
# just run to the end. Prints the terminal output (\r stripped), BEFORE_ENTER=… (enter mode) and rc=….
cat > "$WORK/ttydrive.py" <<'PY'
import os,pty,select,subprocess,sys,time
work,mode,errf=sys.argv[1],sys.argv[2],sys.argv[3]
m,s=pty.openpty()
p=subprocess.Popen(["bash",work+"/block.sh"],stdin=s,stdout=s,stderr=open(errf,"w"),env=os.environ)
os.close(s); out=b""
def pump(t):
    global out
    r,_,_=select.select([m],[],[],t)
    if r:
        try: out+=os.read(m,4096)
        except OSError: pass
def until(cond,secs):
    end=time.time()+secs
    while time.time()<end and not cond(): pump(0.1)
    return cond()
polls=lambda: sum(" /api/device/token/ " in l for l in open(work+"/requests")) if os.path.exists(work+"/requests") else 0
before=""
if mode=="enter":
    until(lambda: b"Press Enter" in out,15); until(lambda: polls()>=2,15)
    before="yes" if os.path.exists(work+"/browser") else "no"
    os.write(m,b"\n"); until(lambda: os.path.exists(work+"/browser"),10)
    try: os.remove(work+"/hold")
    except FileNotFoundError: pass
until(lambda: p.poll() is not None,30)
pump(0.3)
if p.poll() is None: p.kill()
sys.stdout.write(out.decode("utf-8","replace").replace("\r",""))
if before: print("BEFORE_ENTER="+before)
print("rc=%s"%p.wait())
PY
run_tty() { # mode envfile-contents [VAR=value …]
  local mode="$1" envc="$2"; shift 2
  printf '%s\n' "$envc" > "$WORK/.env"
  env -u WAYLAND_DISPLAY "$@" WORK="$WORK" HELPERS="$HELPERS" BLOCK="$BLOCK" FUNCS="$FUNCS" BROWSER="$WORK/browser.sh" \
    python3 -I "$WORK/ttydrive.py" "$WORK" "$mode" "$ERRF"
}

start_stub "$APPROVED"; : > "$WORK/hold"
out="$(run_tty enter "$(envfile)" DISPLAY=:99)"
t "terminal + browser → \"Press Enter to open <url> in your browser\" after the code, URL without the code"
if printf '%s' "$out" | grep -qxF '    First copy your one-time code: KXRD-7MPQ' \
   && printf '%s' "$out" | grep -qF '    Press Enter to open http://127.0.0.1/device/ in your browser...' \
   && ! printf '%s' "$out" | grep -qF '?code='; then ok; else bad "out=$out stderr=$(cat "$ERRF")"; fi
t "nothing opens before Enter, and polling goes on while the prompt waits"
if printf '%s' "$out" | grep -qx 'BEFORE_ENTER=no' && [ "$(token_polls)" -ge 3 ]; then ok
else bad "out=$out polls=$(token_polls)"; fi
t "Enter opens the bare page (no ?code=) exactly once, and the license still arrives"
if [ "$(cat "$WORK/browser" 2>/dev/null)" = "http://127.0.0.1/device/" ] && printf '%s' "$out" | grep -qx 'rc=0' \
   && grep -qxF "Licensing__Token=$LICENSE" "$WORK/.env"; then ok
else bad "browser=$(cat "$WORK/browser" 2>/dev/null) out=$out stderr=$(cat "$ERRF")"; fi

start_stub "$APPROVED"
out="$(run_tty plain "$(envfile)" DISPLAY=:99 NONINTERACTIVE=1)"
t "-y on a terminal with a browser → no prompt, no browser, just the URL and the code"
if printf '%s' "$out" | grep -qx 'rc=0' && ! printf '%s' "$out" | grep -qF 'Press Enter' && [ ! -e "$WORK/browser" ] \
   && printf '%s' "$out" | grep -qxF '    First copy your one-time code: KXRD-7MPQ' \
   && printf '%s' "$out" | grep -qxF '    Then open http://127.0.0.1/device/ in a browser and enter it.'; then ok
else bad "out=$out browser=$(cat "$WORK/browser" 2>/dev/null) stderr=$(cat "$ERRF")"; fi

start_stub "$APPROVED"
out="$(run_tty plain "$(envfile)" -u DISPLAY)"
t "a terminal with no display (SSH, a cloud VM) → no prompt, no browser, just the URL and the code"
if printf '%s' "$out" | grep -qx 'rc=0' && ! printf '%s' "$out" | grep -qF 'Press Enter' && [ ! -e "$WORK/browser" ] \
   && printf '%s' "$out" | grep -qxF '    Then open http://127.0.0.1/device/ in a browser and enter it.'; then ok
else bad "out=$out stderr=$(cat "$ERRF")"; fi

# ── a server that only sends the prefilled link ───────────────────────────────
start_stub "$APPROVED"; : > "$WORK/complete_only"
out="$(run_block "$(envfile)")"
t "only verification_uri_complete from the server → the code is still stripped from the URL"
if printf '%s' "$out" | grep -qx 'rc=0' && printf '%s' "$out" | grep -qxF '    Then open http://127.0.0.1/device/ in a browser and enter it.' \
   && ! printf '%s' "$out" | grep -qF '?code='; then ok; else bad "out=$out stderr=$(cat "$ERRF")"; fi

# ── the console's refusal text is printed as sent ─────────────────────────────
DETAIL='Your company already has a DuploCloud license for this address. To add a seat, open My Licenses in the DuploCloud console or write to sales@duplocloud.com — we answer within one business day, and we can move an existing license to a new address, extend a trial, or set up a team plan that covers every engineer who builds agents on the dev kit. If you think this refusal is a mistake, reply to the email we sent when the license was first issued and include the one-time code you were shown.'
start_stub "[[400,{\"error\":\"access_denied\",\"detail\":\"$DETAIL\"}]]"
out="$(run_block "$(envfile)")"
t "access_denied → the console's detail is printed in full, unchanged, and nothing else follows"
if printf '%s' "$out" | grep -qx 'rc=1' && [ "$(cat "$ERRF")" = "  ✖ $DETAIL" ]; then ok
else bad "stderr=$(cat "$ERRF")"; fi

echo; echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
