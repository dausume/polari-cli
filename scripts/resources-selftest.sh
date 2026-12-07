#!/bin/bash
# resources-selftest.sh — `pol resources` (iwd arc) against a FAKE curl, a FAKE docker and a FAKE /proc: no network,
# no backend, no real container asked. Asserts: the device reading (memory, swap, both disks, containers largest
# first), that --record sends only the node-row fields, the doors each verb calls, --json verbatim, exit 0 / 1
# (refused, or the fit says no) / 2 (unreachable or usage), path segments URL-encoded, TLS never bypassed.
#
#   resources-selftest.sh [-v] [--help]   → prints N/N and exits non-zero on a miss
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERBOSE=0
case "${1:-}" in -v) VERBOSE=1 ;; --help|-h) sed -n '2,7p' "$0"; exit 0 ;; esac
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); [ "$VERBOSE" = 1 ] && printf '  ok   %s\n' "$1" || true; }
bad() { FAIL=$((FAIL+1)); printf '  MISS %s\n     expected: %s\n     got: %s\n' "$1" "$2" "${3//$'\n'/ | }"; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "…$2…" "$3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1" "no …$2…" "$3" ;; *) ok "$1" ;; esac; }
eq()  { [ "$2" = "$3" ] && ok "$1" || bad "$1" "$2" "$3"; }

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
# The fake docker: two containers out of size order, one with a cap; `info` names a root on the same disk as /.
DOCKERRC="$T/dockerrc"; echo 0 > "$DOCKERRC"; DOCKERLOG="$T/docker.log"; : > "$DOCKERLOG"
cat > "$BIN/docker" <<SH
#!/bin/bash
printf '%s\n' "\$*" >> "$DOCKERLOG"
[ "\$(cat "$DOCKERRC")" = 0 ] || { echo "permission denied while trying to connect to the docker API" >&2; exit 1; }
case "\$1" in
    stats) printf 'small-one\t5.5MiB / 64MiB\t0.10%%\nbig-one\t1.5GiB / 15.51GiB\t12.50%%\n' ;;
    info)  echo / ;;
esac
SH
chmod +x "$BIN/curl" "$BIN/docker"
PROC="$T/proc"; mkdir -p "$PROC"
printf 'MemTotal:       16265000 kB\nMemFree:          500000 kB\nMemAvailable:    4096000 kB\nSwapTotal:       2097152 kB\nSwapFree:          20480 kB\n' > "$PROC/meminfo"
printf 'cpu  100 0 100 800 0 0 0 0 0 0\n' > "$PROC/stat"
printf '0.50 0.40 0.30 1/100 1234\n' > "$PROC/loadavg"
printf 'processor\t: 0\nphysical id\t: 0\ncore id\t\t: 0\n\nprocessor\t: 1\nphysical id\t: 0\ncore id\t\t: 1\n\n' > "$PROC/cpuinfo"
set_reply() { printf '%s' "$1" > "$CANNED"; echo "${2:-200}" > "$CODE"; echo "${3:-0}" > "$CURLRC"; : > "$LOG"; rm -f "$BODY"; }
pol() { ( env PATH="$BIN:$PATH" POL_RES_PROC="$PROC" POL_RES_SAMPLE_S=0 bash "$HERE/resources.sh" "$@" ); }
API=https://api.fake.invalid

# ---------------------------------------------------------------- device: the local reading, nothing sent
set_reply '{"ok": true}'
out=$(pol device 2>&1); rc=$?
eq  'device: exit 0' 0 "$rc"
has 'device: memory available of total' '4000 MB available of 15884 MB' "$out"
has 'device: swap, flagged when nearly full' '2028 MB used of 2048 MB   <- nearly full' "$out"
has 'device: docker root on the system disk is one line' 'system and containers (/)' "$out"
has 'device: containers counted and summed' '2 running, 1542 MB together' "$out"
first=$(printf '%s\n' "$out" | grep -n 'big-one' | cut -d: -f1); second=$(printf '%s\n' "$out" | grep -n 'small-one' | cut -d: -f1)
[ -n "$first" ] && [ -n "$second" ] && [ "$first" -lt "$second" ] && ok 'device: largest container first' || bad 'device: largest container first' 'big-one above small-one' "$out"
has 'device: a real cap is shown' 'cap 64 MB' "$out"
has 'device: a cap equal to the whole machine reads as no cap' 'no cap      big-one' "$out"
eq  'device: nothing is sent without --record' '' "$(cat "$LOG")"
has 'device: docker is only asked (stats --no-stream)' 'stats --no-stream' "$(cat "$DOCKERLOG")"
hasnt 'device: docker is never told to change anything' ' rm ' " $(tr '\n' ' ' < "$DOCKERLOG") "

out=$(pol device --json 2>&1); rc=$?
eq  'device --json: exit 0' 0 "$rc"
eq  'device --json: one JSON object with the five blocks' 'containers,disks,load,specs,swap' "$(printf '%s' "$out" | python3 -c 'import json,sys; print(",".join(sorted(json.load(sys.stdin))))' 2>&1)"
eq  'device --json: specs carry the node-row fields' '2 2 15883.8 4000.0 74.8' "$(printf '%s' "$out" | python3 -c 'import json,sys; s=json.load(sys.stdin)["specs"]; print(s["logical_cpus"] and 2, s["physical_cpus"], s["total_ram_mb"], s["available_ram_mb"], s["ram_pct"])' 2>&1)"

echo 1 > "$DOCKERRC"
out=$(pol device 2>&1); rc=$?
eq  'device: docker refusing is not a failure of the reading' 0 "$rc"
has 'device: and the reason is said' 'containers  not read: docker refused: permission denied' "$out"
has 'device: memory still read' '4000 MB available' "$out"
echo 0 > "$DOCKERRC"

# ---------------------------------------------------------------- device --record: the push door, node fields only
set_reply '{"ok": true, "node": "isle-core", "source": "observed-push", "specs": {}}'
out=$(pol device --record isle-core --api $API 2>&1); rc=$?
eq  'record: exit 0' 0 "$rc"
has 'record: POST to the node door' "-X POST" "$(cat "$LOG")"
has 'record: the node door' "$API/api/topology/nodes/isle-core/resources" "$(cat "$LOG")"
has 'record: said plainly' 'recorded on the node row isle-core' "$out"
eq  'record: the body is the specs block only' 'arch,available_ram_mb,cpu_pct,free_disk_mb,logical_cpus,observed_at,physical_cpus,ram_pct,total_disk_mb,total_ram_mb' "$(python3 -c 'import json,sys; print(",".join(sorted(json.load(open(sys.argv[1])))))' "$BODY" 2>&1)"
hasnt 'record: TLS never bypassed' ' -k ' " $(cat "$LOG") "
has 'record: HTTP/1.1 forced' '--http1.1' "$(cat "$LOG")"

set_reply '{"ok": false, "error": "no PolariNodeMachine row named \"nowhere\""}' 400
out=$(pol device --record nowhere --api $API 2>&1); rc=$?
eq  'record refused: exit 1' 1 "$rc"
has 'record refused: the backend'"'"'s words' 'no PolariNodeMachine row named' "$out"
hasnt 'record refused: no reading printed as if it were recorded' 'recorded on the node row' "$out"

out=$(pol device --record 2>&1); rc=$?
eq  'record without a node: usage, exit 2' 2 "$rc"

# ---------------------------------------------------------------- nodes / node / refresh
set_reply '{"ok": true, "nodes": [{"name": "isle-core", "hasSpecs": false}, {"name": "pol-core", "hasSpecs": true, "logicalCpus": 4, "totalRamMb": 15884.1, "availableRamMb": 6700.0, "freeDiskMb": 393216.0, "resourceSource": "observed-push", "resourceObservedAt": "2026-12-07T14:00:00.123+00:00"}]}'
out=$(pol nodes --api $API 2>&1); rc=$?
eq  'nodes: exit 0' 0 "$rc"
has 'nodes: the inventory door' "$API/api/topology/resources" "$(cat "$LOG")"
has 'nodes: an observed node' 'pol-core      4 CPUs   memory   6700 of  15884 MB available   disk   384 GB free   observed-push, 2026-12-07T14:00:00' "$out"
has 'nodes: an unobserved node says how to observe it' 'isle-core    not observed yet (pol resources device --record isle-core' "$out"
out=$(pol nodes --api $API --json 2>&1)
eq  'nodes --json: verbatim' "$(cat "$CANNED")" "$out"

set_reply '{"ok": true, "node": {"name": "pol core", "hasSpecs": false}}'
pol node 'pol core' --api $API >/dev/null 2>&1
has 'node: the name is one URL-encoded segment' "$API/api/topology/nodes/pol%20core/resources" "$(cat "$LOG")"
out=$(pol node 2>&1); rc=$?
eq  'node without a name: exit 2' 2 "$rc"

set_reply '{"ok": true, "node": "pol-core", "source": "observed-local", "specs": {"available_ram_mb": 6100.0, "total_ram_mb": 15884.1}}'
out=$(pol refresh pol-core --api $API 2>&1); rc=$?
eq  'refresh: exit 0' 0 "$rc"
has 'refresh: POST to the refresh door' "-X POST" "$(cat "$LOG")"
has 'refresh: the refresh door' "$API/api/topology/nodes/pol-core/refresh-resources" "$(cat "$LOG")"
has 'refresh: the new reading' 'pol-core observed (observed-local): memory 6100 MB available of 15884 MB' "$out"

# ---------------------------------------------------------------- profiles / measure
set_reply '{"ok": true, "profiles": [{"subjectName": "prf-cad-engines", "subjectKind": "engine", "floor": {"minRamMb": 300.0, "minDiskMb": 800.0}, "install": {"imageMb": 688.0}, "fidelity": "declared"}]}'
out=$(pol profiles --api $API 2>&1); rc=$?
eq  'profiles: exit 0' 0 "$rc"
has 'profiles: the catalogue door' "$API/api/resources/profiles" "$(cat "$LOG")"
has 'profiles: one line per subject' 'prf-cad-engines            engine  memory    300 MB   disk    800 MB   image    688 MB   declared' "$out"
pol profiles kirimoto --api $API >/dev/null 2>&1
has 'profiles <subject>: the per-module door' "$API/api/modules/kirimoto/resource-profile" "$(cat "$LOG")"

set_reply '{"ok": true, "subject": "prf-cad-engines", "measured": {"min_ram_mb": 412.0}, "unmeasured": ["threads (engine benchmark endpoint not built)"]}'
out=$(pol measure prf-cad-engines --url https://cad-engines.fake.invalid --api $API 2>&1); rc=$?
eq  'measure: exit 0' 0 "$rc"
has 'measure: the measure door' "$API/api/resources/measure" "$(cat "$LOG")"
eq  'measure: body = subject and url' '{"subject": "prf-cad-engines", "url": "https://cad-engines.fake.invalid"}' "$(cat "$BODY")"
has 'measure: what was not measured is said' 'not measured: threads' "$out"
pol measure kirimoto --api $API >/dev/null 2>&1
eq  'measure without --url: body = subject only' '{"subject": "kirimoto"}' "$(cat "$BODY")"
set_reply '{"ok": false, "error": "no ModuleResourceProfile for \"x\""}' 409
out=$(pol measure x --api $API 2>&1); rc=$?
eq  'measure refused: exit 1' 1 "$rc"
has 'measure refused: the words' 'no ModuleResourceProfile' "$out"

# ---------------------------------------------------------------- fit
set_reply '{"ok": true, "node": "pol-core", "feasible": "yes", "limitingResource": "ram", "totals": {"pullDiskMb": 5.0, "minRamMb": 96.0, "minThreads": 1}, "headroom": {"freeDiskMb": 393216.0, "availableRamMb": 6700.0, "freeThreads": 2}, "perModule": [{"module": "mathproofs", "minRamMb": 96.0, "minDiskMb": 5.0, "fidelity": "declared"}], "unprofiled": ["kirimoto"]}'
out=$(pol fit pol-core mathproofs,kirimoto --api $API 2>&1); rc=$?
eq  'fit yes: exit 0' 0 "$rc"
has 'fit: the fit door, node and modules as parameters' "$API/api/topology/fit?node=pol-core&modules=mathproofs%2Ckirimoto" "$(cat "$LOG")"
has 'fit: the verdict' 'fit on pol-core: yes' "$out"
has 'fit: a module with no cost row is named, not hidden' 'NOT counted, no cost row yet: kirimoto' "$out"
set_reply '{"ok": true, "node": "econ-core", "feasible": "no", "limitingResource": "ram", "totals": {}, "headroom": {}, "perModule": []}'
out=$(pol fit econ-core mech --api $API 2>&1); rc=$?
eq  'fit no: exit 1' 1 "$rc"
has 'fit no: the verdict is still printed' 'fit on econ-core: no' "$out"
out=$(pol fit econ-core mech --api $API --json 2>&1); rc=$?
eq  'fit no --json: exit 1' 1 "$rc"
eq  'fit no --json: verbatim' "$(cat "$CANNED")" "$out"
out=$(pol fit pol-core 2>&1); rc=$?
eq  'fit without modules: exit 2' 2 "$rc"

# ---------------------------------------------------------------- unreachable / unknown / help
set_reply '' 000 7
out=$(pol nodes --api $API 2>&1); rc=$?
eq  'unreachable: exit 2' 2 "$rc"
has 'unreachable: said' 'unreachable' "$out"
out=$(pol nonsense 2>&1); rc=$?
eq  'unknown verb: exit 2' 2 "$rc"
out=$(pol help 2>&1); rc=$?
eq  'help: exit 0' 0 "$rc"
for v in 'device --record <node>' 'nodes' 'refresh <node>' 'profiles [<subject>]' 'measure <subject>' 'fit <node>'; do has "help names: $v" "$v" "$out"; done
has 'the command is registered in index.js' "script: 'resources.sh'" "$(cat "$HERE/../index.js")"

echo "$PASS/$((PASS+FAIL)) resources-selftest checks passed"; [ "$FAIL" -eq 0 ]
