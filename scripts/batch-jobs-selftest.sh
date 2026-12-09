#!/bin/bash
# batch-jobs-selftest.sh — `pol batch-jobs list|run-next|cancel|promote` against a FAKE curl (no network): the doors, the exit
# codes (0 ok / 1 refused incl. a job that could not run / 2 unreachable or usage), --json verbatim, an entry name
# sent as ONE path segment, the long wait of run-next, the runner's last look in list, TLS never bypassed.
#   batch-jobs-selftest.sh [-v] [--help]
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERBOSE=0; case "${1:-}" in -v) VERBOSE=1 ;; --help|-h) sed -n '2,5p' "$0"; exit 0 ;; esac
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); [ "$VERBOSE" = 1 ] && printf '  ok   %s\n' "$1" || true; }
bad() { FAIL=$((FAIL+1)); printf '  MISS %s\n     expected: %s\n     got: %s\n' "$1" "$2" "${3//$'\n'/ | }"; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "…$2…" "$3" ;; esac; }
eq()  { [ "$2" = "$3" ] && ok "$1" || bad "$1" "$2" "$3"; }
no_insecure() { if grep -Eq '(^| )(-[a-zA-Z]*k[a-zA-Z]*|--insecure)( |$)' <<<"$2"; then bad "$1" "no -k / --insecure" "$2"; else ok "$1"; fi; }
S="$T/suite"; mkdir -p "$S"; touch "$S/setup-polari-security.sh"
BIN="$T/bin"; mkdir -p "$BIN"; LOG="$T/curl.log"; BODY="$T/curl-body"; CANNED="$T/canned"; CODE="$T/code"; CURLRC="$T/curlrc"
cat > "$BIN/curl" <<SH
#!/bin/bash
printf '%s\n' "\$*" >> "$LOG"
out=''; want_code=0; args=("\$@")
for ((i=0; i<\${#args[@]}; i++)); do case "\${args[i]}" in -o) out="\${args[i+1]}" ;; -w) want_code=1 ;; --data-binary) [ "\${args[i+1]}" = "@-" ] && cat > "$BODY" ;; esac; done
rc=\$(cat "$CURLRC" 2>/dev/null || echo 0); [ "\$rc" != 0 ] && { echo "curl: (\$rc) Failed to connect" >&2; exit "\$rc"; }
[ -n "\$out" ] && cat "$CANNED" > "\$out" || cat "$CANNED"
[ "\$want_code" = 1 ] && cat "$CODE"
exit 0
SH
chmod +x "$BIN/curl"
set_reply() { printf '%s' "$1" > "$CANNED"; echo "${2:-200}" > "$CODE"; echo "${3:-0}" > "$CURLRC"; : > "$LOG"; rm -f "$BODY"; }
pol() { ( env PATH="$BIN:$PATH" POL_SUITE_ROOT="$S" bash "$HERE/batch-jobs.sh" "$@" ); }
API=https://api.fake.invalid
E='q-mech-proof-recompute-cubby@1|down=0,0,-1|order=yes|jigs=solid-2'

set_reply '{"ok": true, "lease": {"status": "free", "holderRun": ""}, "entries": [{"name": "q-scale-sim-A-1", "simKind": "scale", "state": "done", "position": null, "notes": ""}, {"name": "'"$E"'", "simKind": "mech-proof-recompute", "state": "queued", "position": 1, "notes": "52 step(s) stored under another FreeCAD, to recompute under FreeCAD 1.1.4"}]}'
out=$(pol list --api $API 2>&1); rc=$?
eq  "list: exit 0" 0 "$rc"
has "list: GET /api/simulation-queue" "$API/api/simulation-queue" "$(cat "$LOG")"
has "list: nothing runs now" "running now: nothing" "$out"
has "list: a backend without the runner says so" "runner: this backend has none" "$out"
has "list: the waiting entry, its kind and its reason" "to recompute under FreeCAD 1.1.4" "$out"
eq  "list: the waiting entry is printed before the finished one" "queued" "$(printf '%s\n' "$out" | sed -n 2p | awk '{print $1}')"
no_insecure "list: TLS never bypassed" "$(cat "$LOG")"
out=$(pol list --api $API --json 2>&1); has "list --json: verbatim body" '"simKind": "mech-proof-recompute"' "$out"
set_reply '{"ok": true, "lease": {"status": "free"}, "entries": []}'
out=$(pol list --api $API 2>&1); has "list: no jobs says so" "(no batch jobs)" "$out"

set_reply '{"ok": true, "lease": {"status": "held", "holderRun": "run-7"}, "entries": [{"name": "'"$E"'", "simKind": "mech-proof-recompute", "state": "queued", "position": 1, "notes": ""}], "batchRunner": {"mode": "resources", "running": true, "everySeconds": 60.0, "at": "2026-12-08T15:00:00Z", "ran": [], "why": "memory: the job needs 300 MiB (profile row prf-cad-engines (declared)), the device has 600 MiB available, and 512 MiB stay free beside a job"}}'
out=$(pol list --api $API 2>&1)
has "list: a run that is going is named" "running now: a run (run-7)" "$out"
has "list: the runner is on, and how often it looks" "runner: on, a look every 60 s" "$out"
has "list: why the waiting job has not started, in the backend's words" "ran 0; memory: the job needs 300 MiB" "$out"
set_reply '{"ok": true, "lease": {"status": "free"}, "entries": [], "batchRunner": {"mode": "off", "running": false, "everySeconds": 60.0, "at": "", "ran": [], "why": "no look yet"}}'
out=$(pol list --api $API 2>&1); has "list: a runner that is off says how jobs run then" "runner: off (jobs wait for pol batch-jobs run-next)" "$out"
set_reply '{"ok": true, "lease": {"status": "free"}, "entries": [], "batchRunner": {"mode": "resources", "running": true, "everySeconds": 60.0, "at": "2026-12-08T15:01:00Z", "ran": [{"entry": "x", "ok": true}, {"entry": "y", "ok": true}], "why": "nothing waits"}}'
out=$(pol list --api $API 2>&1); has "list: what the last look ran" "ran 2; nothing waits" "$out"

set_reply '{"ok": true, "entry": "'"$E"'", "result": {"ok": true, "freecad": "1.1.4", "written": 2, "served": [{"step": "u/3", "record": "asm-proof:abc@freecad-1.1.4"}], "held": [{"step": "u/2", "record": "asm-proof:def@freecad-1.1.4"}], "failed": [{"step": "u/1", "error": "the worker stopped"}]}, "finish": {"nextHead": "q-scale-sim-B-3"}}'
out=$(pol run-next --api $API 2>&1); rc=$?
eq  "run-next: exit 0" 0 "$rc"
has "run-next: POST" "-X POST" "$(cat "$LOG")"
has "run-next: … the door" "$API/api/simulation-queue/pump" "$(cat "$LOG")"
has "run-next: waits for the run (an hour by default, not the two minutes of other verbs)" "--max-time 3600" "$(cat "$LOG")"
has "run-next: names the entry it ran" "ran $E" "$out"
has "run-next: a served recompute" "served   u/3  asm-proof:abc@freecad-1.1.4" "$out"
has "run-next: a held one" "held     u/2" "$out"
has "run-next: a failed step and its words" "failed   u/1  the worker stopped" "$out"
has "run-next: says what waits next" "next     q-scale-sim-B-3" "$out"
out=$(POL_BATCH_TIMEOUT=90 pol run-next --api $API 2>&1); has "run-next: POL_BATCH_TIMEOUT sets the wait" "--max-time 90" "$(cat "$LOG")"
set_reply '{"ok": true, "note": "queue is empty", "reconciled": {}}'
out=$(pol run-next --api $API 2>&1); rc=$?; eq "run-next: an empty queue is exit 0" 0 "$rc"; has "run-next: … and says so" "no batch job waits" "$out"
set_reply '{"ok": false, "error": "lease is held — nothing to pump"}'
out=$(pol run-next --api $API 2>/dev/null); rc=$?; err=$(pol run-next --api $API 2>&1 >/dev/null)
eq  "run-next: lease held (ok:false) -> exit 1" 1 "$rc"
has "run-next: … the backend's words on stderr" "lease is held" "$err"
set_reply '{"ok": false, "entry": "'"$E"'", "error": "run raised: boom", "outcome": "failed"}'
out=$(pol run-next --api $API --json 2>/dev/null); rc=$?
eq  "run-next: a failed run -> exit 1" 1 "$rc"
has "run-next --json: the body all the same" '"outcome": "failed"' "$out"

set_reply '{"ok": true, "cancelled": "x"}'
out=$(pol cancel "$E" --api $API 2>&1); rc=$?
eq  "cancel: exit 0" 0 "$rc"
has "cancel: the entry name is ONE path segment (| = , @ encoded)" "/api/simulation-queue/q-mech-proof-recompute-cubby%401%7Cdown%3D0%2C0%2C-1%7Corder%3Dyes%7Cjigs%3Dsolid-2/cancel" "$(cat "$LOG")"
out=$(pol promote "$E" --api $API 2>&1); has "promote: its door" "solid-2/promote" "$(cat "$LOG")"
set_reply '{"ok": false, "error": "no entry named nope"}' 404
out=$(pol cancel nope --api $API 2>/dev/null); rc=$?; eq "cancel: unknown entry (404) -> exit 1" 1 "$rc"
out=$(pol cancel --api $API 2>&1); rc=$?; eq "cancel with no entry: usage, exit 2" 2 "$rc"
set_reply '' 000 7
out=$(pol list --api $API 2>&1); rc=$?; eq "backend unreachable -> exit 2" 2 "$rc"
out=$(pol bogus --api $API 2>&1); rc=$?; eq "unknown verb: exit 2" 2 "$rc"
echo "$PASS/$((PASS+FAIL)) batch-jobs-selftest checks passed"; [ "$FAIL" -eq 0 ]
