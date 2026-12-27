#!/bin/bash
# resources-selftest.sh — `pol resources` (iwd arc) against a FAKE curl, a FAKE docker and a FAKE /proc: no network,
# no backend, no real container asked. Asserts: the device reading (memory, swap, both disks, containers largest
# first), that --record sends only the node-row fields, the doors each verb calls, --json verbatim, exit 0 / 1
# (refused, or the fit says no) / 2 (unreachable or usage), path segments URL-encoded, TLS never bypassed.
# `tools` (iwd-7a): fake programs on a fake PATH; which wanted programs are here (PATH, knob, stated path), that
# --record sends the whole reading to the record solution, that a solution's refusal is exit 1.
#
#   resources-selftest.sh [-v] [--help]   → prints N/N and exits non-zero on a miss
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERBOSE=0
case "${1:-}" in -v) VERBOSE=1 ;; --help|-h) sed -n '2,9p' "$0"; exit 0 ;; esac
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
out=''; want_code=0; args=("\$@"); n=\$(wc -l < "$LOG"); canned="$CANNED"; [ -f "$CANNED.\$n" ] && canned="$CANNED.\$n"
for ((i=0; i<\${#args[@]}; i++)); do case "\${args[i]}" in -o) out="\${args[i+1]}" ;; -w) want_code=1 ;; --data-binary) [ "\${args[i+1]}" = "@-" ] && { cat > "$BODY"; cp "$BODY" "$BODY.\$n"; } ;; esac; done
rc=\$(cat "$CURLRC" 2>/dev/null || echo 0); [ "\$rc" != 0 ] && { echo "curl: (\$rc) Failed to connect" >&2; exit "\$rc"; }
[ -n "\$out" ] && cat "\$canned" > "\$out" || cat "\$canned"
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
set_reply() { printf '%s' "$1" > "$CANNED"; echo "${2:-200}" > "$CODE"; echo "${3:-0}" > "$CURLRC"; : > "$LOG"; rm -f "$BODY" "$BODY".* "$CANNED".*; }
# then_reply N BODY — the Nth call after set_reply answers BODY instead (a verb that calls the backend more than once).
then_reply() { printf '%s' "$2" > "$CANNED.$1"; }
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

# ---------------------------------------------------------------- tools: which wanted programs this device has
# Fake programs: `blender` on the PATH, a FreeCAD that is only reachable by a stated path or its knob, and one
# program that is nowhere. The probe names are made up so a real install on the testing machine cannot answer.
cat > "$BIN/pol-st-blender" <<'SH'
#!/bin/bash
[ "$1" = --version ] && printf '\nBlender 3.6.23\n\tbuild date: 2025-01-01\n'
SH
OPT="$T/opt"; mkdir -p "$OPT"
printf '#!/bin/bash\necho "FreeCAD 1.1.4 Revision: 1 (Git)"\n' > "$OPT/freecadcmd"; printf 'not a program\n' > "$OPT/notes.txt"
chmod +x "$BIN/pol-st-blender" "$OPT/freecadcmd"
CAP_JSON='{"ok": true, "knobs": {"days": 7.0, "mfu": 0.5, "headroom": 0.7, "sync_every": 1, "step_tokens": 32768, "link_efficiency": 0.9, "quant": "int4", "min_tokens_per_s": 5.0, "prompt_tokens": 1000, "hop_latency_ms": 0.5}, "devices": 3, "training": {"core_ai_maximum": {"node": "pol-core", "target": "cpu", "effective_gflops": 155.0, "usable_gb": 4.92, "train_params": 27949955, "train_params_text": "27.9M", "bound_by": "compute budget", "train_params_memory": 307363840, "train_params_budget": 27949955, "tokens_per_s_at_that_size": 924.3, "finetune_qlora_params": 6557095253, "notes": []}, "per_device": [{"node": "pol-core", "target": "cpu", "effective_gflops": 155.0, "usable_gb": 4.92, "train_params": 27949955, "train_params_text": "27.9M", "bound_by": "compute budget", "train_params_memory": 307363840, "train_params_budget": 27949955, "tokens_per_s_at_that_size": 924.3, "finetune_qlora_params": 6557095253, "notes": []}, {"node": "isle-core", "target": "cpu", "effective_gflops": 140.8, "usable_gb": 4.04, "train_params": 26638918, "train_params_text": "26.6M", "bound_by": "compute budget", "train_params_memory": 252313599, "train_params_budget": 26638918, "tokens_per_s_at_that_size": 880.9, "finetune_qlora_params": 5382690133, "notes": []}, {"node": "econ-core", "target": "cpu", "effective_gflops": 1.9, "usable_gb": 2.2, "train_params": 3094511, "train_params_text": "3.09M", "bound_by": "compute budget", "train_params_memory": 137625600, "train_params_budget": 3094511, "tokens_per_s_at_that_size": 102.3, "finetune_qlora_params": 2936012800, "notes": ["measured while busy (load 7.3 on 4 cores): this is what was free, not what the device has"]}], "cluster_equivalent": {"replicated": {"strategy": "replicated", "possible": true, "note": "every member holds the whole model: adds compute, not memory; a member too small to hold it sits out", "largest_that_fits_params": 298569229, "largest_that_fits_text": "299M", "largest_that_fits_efficiency": 1.0, "largest_that_fits_members": ["pol-core"], "largest_that_fits_days": 798.8, "train_params": 36635758, "train_params_text": "36.6M", "members": ["pol-core", "isle-core", "econ-core"], "efficiency": 0.933, "effective_gflops": 277.8, "step_compute_s": 24.195, "step_comm_s": 1.737, "equivalent_of_best_single": 1.79}, "sharded": {"strategy": "sharded (FSDP / ZeRO-3)", "possible": true, "note": "the model is split over the members: adds memory, but pays the network on every step", "largest_that_fits_params": 684326143, "largest_that_fits_text": "684M", "largest_that_fits_efficiency": 0.949, "largest_that_fits_members": ["pol-core", "isle-core", "econ-core"], "largest_that_fits_days": 2302.4, "train_params": 36635758, "train_params_text": "36.6M", "members": ["pol-core", "isle-core", "econ-core"], "efficiency": 0.949, "effective_gflops": 282.5, "step_compute_s": 24.195, "step_comm_s": 1.303, "equivalent_of_best_single": 1.82}, "best": "replicated", "train_params": 36635758, "train_params_text": "36.6M", "gain_over_core": 1.31}}, "inference": {"core_ai_maximum": {"node": "pol-core", "target": "cpu", "quant": "int4", "bandwidth_gbps": 18.8, "run_params": 6684444444, "run_params_text": "6.68B", "bound_by": "memory bandwidth", "tokens_per_s_at_that_size": 5.0, "first_token_s": 86.25, "per_quant": {"bf16": {"params": 1880000000, "params_text": "1.88B", "bound_by": "memory bandwidth", "fits_params": 2458910720, "fits_text": "2.46B", "tokens_per_s_at_fit": 3.82}, "int8": {"params": 3760000000, "params_text": "3.76B", "bound_by": "memory bandwidth", "fits_params": 4917821440, "fits_text": "4.92B", "tokens_per_s_at_fit": 3.82}, "int4": {"params": 6684444444, "params_text": "6.68B", "bound_by": "memory bandwidth", "fits_params": 8742793671, "fits_text": "8.74B", "tokens_per_s_at_fit": 3.82}}, "notes": []}, "per_device": [{"node": "pol-core", "target": "cpu", "quant": "int4", "bandwidth_gbps": 18.8, "run_params": 6684444444, "run_params_text": "6.68B", "bound_by": "memory bandwidth", "tokens_per_s_at_that_size": 5.0, "first_token_s": 86.25, "per_quant": {"bf16": {"params": 1880000000, "params_text": "1.88B", "bound_by": "memory bandwidth", "fits_params": 2458910720, "fits_text": "2.46B", "tokens_per_s_at_fit": 3.82}, "int8": {"params": 3760000000, "params_text": "3.76B", "bound_by": "memory bandwidth", "fits_params": 4917821440, "fits_text": "4.92B", "tokens_per_s_at_fit": 3.82}, "int4": {"params": 6684444444, "params_text": "6.68B", "bound_by": "memory bandwidth", "fits_params": 8742793671, "fits_text": "8.74B", "tokens_per_s_at_fit": 3.82}}, "notes": []}, {"node": "isle-core", "target": "cpu", "quant": "int4", "bandwidth_gbps": 15.3, "run_params": 5440000000, "run_params_text": "5.44B", "bound_by": "memory bandwidth", "tokens_per_s_at_that_size": 5.0, "first_token_s": 77.27, "per_quant": {"bf16": {"params": 1530000000, "params_text": "1.53B", "bound_by": "memory bandwidth", "fits_params": 2018508799, "fits_text": "2.02B", "tokens_per_s_at_fit": 3.79}, "int8": {"params": 3060000000, "params_text": "3.06B", "bound_by": "memory bandwidth", "fits_params": 4037017599, "fits_text": "4.04B", "tokens_per_s_at_fit": 3.79}, "int4": {"params": 5440000000, "params_text": "5.44B", "bound_by": "memory bandwidth", "fits_params": 7176920177, "fits_text": "7.18B", "tokens_per_s_at_fit": 3.79}}, "notes": []}, {"node": "econ-core", "target": "cpu", "quant": "int4", "bandwidth_gbps": 11.7, "run_params": 3914683733, "run_params_text": "3.91B", "bound_by": "memory", "tokens_per_s_at_that_size": 5.31, "first_token_s": 4120.72, "per_quant": {"bf16": {"params": 1101004800, "params_text": "1.1B", "bound_by": "memory", "fits_params": 1101004800, "fits_text": "1.1B", "tokens_per_s_at_fit": 5.31}, "int8": {"params": 2202009600, "params_text": "2.2B", "bound_by": "memory", "fits_params": 2202009600, "fits_text": "2.2B", "tokens_per_s_at_fit": 5.31}, "int4": {"params": 3914683733, "params_text": "3.91B", "bound_by": "memory", "fits_params": 3914683733, "fits_text": "3.91B", "tokens_per_s_at_fit": 5.31}}, "notes": ["measured while busy (load 7.3 on 4 cores): this is what was free, not what the device has"]}], "cluster_equivalent": {"replicas": {"strategy": "replicas", "possible": true, "note": "each device runs its own copy: more streams and more total tokens/s, never a larger model", "run_params": 5440000000, "run_params_text": "5.44B", "members": ["pol-core", "isle-core"], "total_tokens_per_s": 11.14, "streams_at_min_speed": 2, "equivalent_of_best_single": 1.81}, "pipeline": {"strategy": "pipeline", "possible": true, "note": "layers split over devices: a larger model than any one holds; one stream is no faster (it crosses every stage in turn); several streams can overlap in the stages", "largest_that_fits_params": 19830093753, "largest_that_fits_text": "19.8B", "largest_that_fits_tokens_per_s": 1.4, "largest_that_fits_stages": ["pol-core", "isle-core", "econ-core"], "run_params": 0, "run_params_text": "0", "why": "no split over two or more devices reaches 5 tokens/s: one stream reads every stage in turn, so splitting adds memory, not speed, and the bandwidth bound already limits one device (6.68B)"}, "tensor_parallel": {"strategy": "tensor parallel", "possible": true, "members": ["pol-core", "isle-core", "econ-core"], "at_core_size_tokens_per_s": 4.59, "at_core_size_weights_s": 0.0821, "at_core_size_network_s": 0.136, "recommended": false, "note": "each layer split over every device: the memory reads run in parallel, but every layer waits on two all-reduces over the network; worth it only when the link is fast next to the memory", "run_params": 5577030141, "run_params_text": "5.58B", "tokens_per_s": 5.1, "gain_over_core": 0.83}, "largest_model": "one device", "largest_model_params_text": "6.68B", "most_throughput": "replicas"}}, "basis": "compute: measured matrix throughput x mfu; memory: measured available x headroom; bandwidth: measured copy (a floor); the rest are the cited rules in resources/custom/ai_capacity.py (estimates, not a training or serving run)"}'
OFF_JSON='{"ok": true, "offers": [{"name": "buy-arc-pro-b60", "kind": "buy", "provider": "Newegg (ASRock)", "title": "Intel Arc Pro B60 24 GB", "currency": "USD", "price": 659.99, "setup_fee": null, "gpu_name": "Intel Arc Pro B60", "gpus": null, "backend": "xpu", "memory_gb": 24.0, "tflops_bf16": 98.5, "mem_gbps": 456.0, "train_efficiency": null, "bw_efficiency": null, "efficiency_source": null, "power_w": 200.0, "needs_host": true, "host_price": null, "host_note": "full-height card, 120-200 W with an 8-pin: check the box", "prepaid": null, "fits_sff": null, "source": "Intel Arc Pro B60 datasheet (24 GB, 456 GB/s, 197 peak INT8 TOPS, 120-200 W TBP); Newegg listing", "read_on": "2026-12-27", "verified": false, "notes": "XPU backend (Battlemage). BF16 derived as half the INT8 TOPS on XMX: confirm."}, {"name": "buy-rtx-3090-used", "kind": "buy", "provider": "used market (eBay)", "title": "NVIDIA RTX 3090 24 GB, used", "currency": "USD", "price": 1650.0, "setup_fee": null, "gpu_name": "NVIDIA GeForce RTX 3090", "gpus": null, "backend": "cuda", "memory_gb": 24.0, "tflops_bf16": 35.6, "mem_gbps": 936.0, "train_efficiency": null, "bw_efficiency": null, "efficiency_source": null, "power_w": 350.0, "needs_host": true, "host_price": null, "host_note": "full-height, 2-3 slot, 2x 8-pin, a 750 W+ supply: not our small-form-factor boxes", "prepaid": null, "fits_sff": null, "source": "used-price trackers Dec 2026 (pcprice.watch median sold $1,608; gpusold.com about $1,700); specs NVIDIA GA102 whitepaper as remembered: 35.6 TFLOP/s FP16 tensor with FP32 accumulate, dense (71 with FP16 accumulate)", "read_on": "2026-12-27", "verified": false, "notes": "price from third-party trackers; TFLOP/s from memory of the whitepaper, confirm."}, {"name": "buy-rtx-5060-ti-16gb", "kind": "buy", "provider": "retail", "title": "NVIDIA RTX 5060 Ti 16 GB", "currency": "USD", "price": 698.0, "setup_fee": null, "gpu_name": "NVIDIA GeForce RTX 5060 Ti 16GB", "gpus": null, "backend": "cuda", "memory_gb": 16.0, "tflops_bf16": 23.7, "mem_gbps": 448.0, "train_efficiency": null, "bw_efficiency": null, "efficiency_source": null, "power_w": 180.0, "needs_host": true, "host_price": null, "host_note": "full-height, 8-pin power: check the box", "prepaid": null, "fits_sff": null, "source": "TechSpot specs and price tracker (448 GB/s, 180 W; $698 on 2026-06-15, launch $429)", "read_on": "2026-12-27", "verified": false, "notes": "the price is a June 2026 snapshot: re-read. BF16 23.7 TFLOP/s derived: getdeploying.com lists 47.4 dense, halved for GeForce FP32 accumulate."}, {"name": "buy-rtx-pro-4000-sff", "kind": "buy", "provider": "retail", "title": "NVIDIA RTX PRO 4000 Blackwell SFF 24 GB", "currency": "USD", "price": 1500.0, "setup_fee": null, "gpu_name": "NVIDIA RTX PRO 4000 Blackwell SFF", "gpus": null, "backend": "cuda", "memory_gb": 24.0, "tflops_bf16": 47.9, "mem_gbps": 432.0, "train_efficiency": null, "bw_efficiency": null, "efficiency_source": null, "power_w": 70.0, "needs_host": false, "host_price": null, "host_note": null, "prepaid": null, "fits_sff": true, "source": "heise (recommended $1,500; 70 W, slot powered, low profile, PCIe 5.0 x8); Puget Systems (24 GB, 432 GB/s)", "read_on": "2026-12-27", "verified": false, "notes": "the GPU of the Hetzner GEX45. Low profile + 70 W: may go in a small-form-factor box with a free x16 slot (check the box). BF16 47.9 TFLOP/s dense FP32-accumulate from hmc-tech.com: unconfirmed."}, {"name": "featherless-mi325x-instance", "kind": "rent_hourly", "provider": "Featherless", "title": "Featherless GPU Cloud instance, 1 GPU", "currency": "USD", "price": 3.29, "setup_fee": null, "gpu_name": "AMD Instinct MI325X", "gpus": 1, "backend": "rocm", "memory_gb": 256.0, "tflops_bf16": 1307.4, "mem_gbps": 6000.0, "train_efficiency": null, "bw_efficiency": null, "efficiency_source": null, "power_w": null, "needs_host": null, "host_price": null, "host_note": null, "prepaid": true, "fits_sff": null, "source": "as featherless-mi325x-runjob", "read_on": "2026-12-23", "verified": true, "notes": "bills while running, idle or not: stop it when idle."}, {"name": "featherless-mi325x-runjob", "kind": "rent_hourly", "provider": "Featherless", "title": "Featherless GPU Cloud Run Job, 1 GPU", "currency": "USD", "price": 2.59, "setup_fee": null, "gpu_name": "AMD Instinct MI325X", "gpus": 1, "backend": "rocm", "memory_gb": 256.0, "tflops_bf16": 1307.4, "mem_gbps": 6000.0, "train_efficiency": null, "bw_efficiency": null, "efficiency_source": null, "power_w": null, "needs_host": null, "host_price": null, "host_note": null, "prepaid": true, "fits_sff": null, "source": "featherless GPU Cloud pricing (beta, 2026-11-22, re-read 2026-12-23) via MICROFACTORY_CONFIG_PLAN; specs AMD MI325X datasheet", "read_on": "2026-12-23", "verified": true, "notes": "ROCm PyTorch; stops at 24 h; credit set aside for the full time limit; CPU cores per node unknown."}, {"name": "hetzner-gex45", "kind": "rent_monthly", "provider": "Hetzner", "title": "Hetzner GEX45 dedicated server (HEL1)", "currency": "EUR", "price": 214.0, "setup_fee": 209.0, "gpu_name": "NVIDIA RTX PRO 4000 Blackwell SFF", "gpus": 1, "backend": "cuda", "memory_gb": 24.0, "tflops_bf16": 47.9, "mem_gbps": 432.0, "train_efficiency": null, "bw_efficiency": null, "efficiency_source": null, "power_w": 0.0, "needs_host": null, "host_price": null, "host_note": null, "prepaid": null, "fits_sff": null, "source": "hetzner.com GEX45 page (excl. VAT; no minimum term) via MICROFACTORY_CONFIG_PLAN; GPU bandwidth from the Puget Systems listing", "read_on": "2026-12-23", "verified": true, "notes": "i5-13500 (20 threads), 64 GB RAM; CUDA; renewable (hydro guarantee of origin 2025-2026). BF16 47.9 TFLOP/s dense with FP32 accumulate per hmc-tech.com spec listing (NVIDIAs pages state none): unconfirmed."}], "count": 7, "units": ["1 ATU = 1e18 parameter-tokens of training (e.g. 1B params x 1B tokens); a compute-optimal P-param model = 20(P/1B)^2 ATU", "1 AFTU = 1e18 base-parameter-tokens of QLoRA fine-tuning (e.g. 1B base x 1B tokens; 7B x 100M = 0.7)", "1 AIU = 1e15 parameter-tokens decoded at int4 (e.g. 1M tokens from a 1B model)", "atu-1/aftu-1/aiu-1 (2026-12-27)"]}'
CMP_JSON='{"ok": true, "knobs": {"months": 12.0, "hours_per_month": null, "train_params": 1000000000.0, "train_tokens": 20000000000.0, "atu": null, "work_pflop": null, "need_memory_gb": 0.0, "kwh_price": 0.15, "usd_per_eur": 1.1, "resale_fraction": 0.0, "headroom": 0.7, "stack": "tuned", "train_days": 7.0, "job_atu": 20.0}, "units": {"atu": "1 ATU = 1e18 parameter-tokens of training (e.g. 1B params x 1B tokens); a compute-optimal P-param model = 20(P/1B)^2 ATU", "aftu": "1 AFTU = 1e18 base-parameter-tokens of QLoRA fine-tuning (e.g. 1B base x 1B tokens; 7B x 100M = 0.7)", "aiu": "1 AIU = 1e15 parameter-tokens decoded at int4 (e.g. 1M tokens from a 1B model)", "version": "atu-1/aftu-1/aiu-1 (2026-12-27)"}, "job": {"atu": 20.0, "params": "1B", "tokens": "20B"}, "isle_now": {"job_time_text_all": "157 months continuous", "devices": [{"node": "node-a", "busy": false, "atu_per_day": 0.00216, "aftu_per_day": 0.00324, "aiu_per_hour": 0.1216, "finetunes_up_to": "8.81B", "trains_up_to": "413M", "runs_up_to": "11.7B", "optimal_model_in_train_days": "27.5M", "optimal_bound_by": "compute", "stack": "tuned", "efficiency": 0.5, "basis": "prior", "source": "applied to the MEASURED fp32 matrix throughput (already an achieved figure): only the share of a training step that is not matrix work is assumed; bandwidth is the measured copy itself (a floor)", "job_time_text": "304 months continuous", "job_fits": false}, {"node": "node-b", "busy": false, "atu_per_day": 0.00203, "aftu_per_day": 0.003046, "aiu_per_hour": 0.096, "finetunes_up_to": "2B", "trains_up_to": "94M", "runs_up_to": "2.67B", "optimal_model_in_train_days": "26.7M", "optimal_bound_by": "compute", "stack": "tuned", "efficiency": 0.5, "basis": "prior", "source": "applied to the MEASURED fp32 matrix throughput (already an achieved figure): only the share of a training step that is not matrix work is assumed; bandwidth is the measured copy itself (a floor)", "job_time_text": "324 months continuous", "job_fits": false}], "atu_per_day_all": 0.00419, "aiu_per_hour_all": 0.2176, "aftu_per_day_all": 0.006286}, "offers": [{"name": "featherless-mi325x-runjob", "kind": "rent_hourly", "title": "Featherless GPU Cloud Run Job, 1 GPU", "gpu_name": "AMD Instinct MI325X", "backend": "rocm", "memory_gb": 256.0, "source": "featherless GPU Cloud pricing (beta, 2026-11-22, re-read 2026-12-23) via MICROFACTORY_CONFIG_PLAN; specs AMD MI325X datasheet", "read_on": "2026-12-23", "verified": true, "fits_sff": false, "budget_fit": true, "budget_note": "prepaid credit, the amount set by us", "adds": {"atu_per_day": 5.648, "aftu_per_day": 8.472, "aiu_per_hour": 24.96, "finetunes_up_to": "239B", "trains_up_to": "11.2B", "runs_up_to": "319B", "optimal_model_in_train_days": "1.41B", "optimal_bound_by": "compute", "stack": "tuned", "efficiency": 0.3, "basis": "published", "source": "tuned: MLPerf Training v5.0, MI325X within 3-8% of H200 on Llama 2 70B LoRA (IEEE Spectrum; AMD blog): about H200 throughput (989 TFLOP/s x 0.40) on a 1307 TFLOP/s peak = 0.30; stock: SemiAnalysis, MI300X vs H100 vs H200 Part 1: Training (Dec 2024): H100 over 2.5x MI300Xs training TFLOP/s on public ROCm builds: 0.40 x 989 / 2.5 / 1307 = 0.12 (newer ROCm may do better); bw: prior"}, "hours": 85.0, "time_text": "3.54 days", "total_usd": 220.11, "per_month_usd": 18.34, "parts": {"rate": 2.59, "gpus": 1}, "usd_per_aftu": 7.34, "usd_per_atu": 11.01, "usd_per_aiu": 0.1038, "why": "", "meets": true}, {"name": "featherless-mi325x-instance", "kind": "rent_hourly", "title": "Featherless GPU Cloud instance, 1 GPU", "gpu_name": "AMD Instinct MI325X", "backend": "rocm", "memory_gb": 256.0, "source": "as featherless-mi325x-runjob", "read_on": "2026-12-23", "verified": true, "fits_sff": false, "budget_fit": true, "budget_note": "prepaid credit, the amount set by us", "adds": {"atu_per_day": 5.648, "aftu_per_day": 8.472, "aiu_per_hour": 24.96, "finetunes_up_to": "239B", "trains_up_to": "11.2B", "runs_up_to": "319B", "optimal_model_in_train_days": "1.41B", "optimal_bound_by": "compute", "stack": "tuned", "efficiency": 0.3, "basis": "published", "source": "tuned: MLPerf Training v5.0, MI325X within 3-8% of H200 on Llama 2 70B LoRA (IEEE Spectrum; AMD blog): about H200 throughput (989 TFLOP/s x 0.40) on a 1307 TFLOP/s peak = 0.30; stock: SemiAnalysis, MI300X vs H100 vs H200 Part 1: Training (Dec 2024): H100 over 2.5x MI300Xs training TFLOP/s on public ROCm builds: 0.40 x 989 / 2.5 / 1307 = 0.12 (newer ROCm may do better); bw: prior"}, "hours": 85.0, "time_text": "3.54 days", "total_usd": 279.6, "per_month_usd": 23.3, "parts": {"rate": 3.29, "gpus": 1}, "usd_per_aftu": 9.32, "usd_per_atu": 13.98, "usd_per_aiu": 0.1318, "why": "", "meets": true}, {"name": "buy-rtx-pro-4000-sff", "kind": "buy", "title": "NVIDIA RTX PRO 4000 Blackwell SFF 24 GB", "gpu_name": "NVIDIA RTX PRO 4000 Blackwell SFF", "backend": "cuda", "memory_gb": 24.0, "source": "heise (recommended $1,500; 70 W, slot powered, low profile, PCIe 5.0 x8); Puget Systems (24 GB, 432 GB/s)", "read_on": "2026-12-27", "verified": false, "fits_sff": true, "budget_fit": true, "budget_note": "one-time purchase", "adds": {"atu_per_day": 0.2759, "aftu_per_day": 0.4139, "aiu_per_hour": 2.074, "finetunes_up_to": "22.4B", "trains_up_to": "1.05B", "runs_up_to": "29.9B", "optimal_model_in_train_days": "311M", "optimal_bound_by": "compute", "stack": "tuned", "efficiency": 0.4, "basis": "published", "source": "tuned: Meta, The Llama 3 Herd of Models (2024), sec. 3.3.4: 38-43% BF16 MFU on H100; stock: the public wheels carry the same cuBLAS / FlashAttention, taken a little lower; bw: llama.cpp-class decoding at roughly 70-80% of peak bandwidth (prior)"}, "hours": 1739.7, "time_text": "2.38 months continuous", "total_usd": 1518.27, "per_month_usd": 126.52, "parts": {"price": 1500.0, "host": 0.0, "energy_usd": 18.27, "kwh": 121.8, "resale": 0.0, "host_unpriced": ""}, "usd_per_aftu": 50.61, "usd_per_atu": 75.91, "usd_per_aiu": 0.4209, "why": "", "meets": true, "break_even": [{"against": "hetzner-gex45", "buy_pays_off_after_months": 5.4, "note": ""}, {"against": "featherless-mi325x-runjob", "buy_pays_off_after_jobs": 7.4, "note": ""}, {"against": "featherless-mi325x-instance", "buy_pays_off_after_jobs": 5.7, "note": ""}]}, {"name": "hetzner-gex45", "kind": "rent_monthly", "title": "Hetzner GEX45 dedicated server (HEL1)", "gpu_name": "NVIDIA RTX PRO 4000 Blackwell SFF", "backend": "cuda", "memory_gb": 24.0, "source": "hetzner.com GEX45 page (excl. VAT; no minimum term) via MICROFACTORY_CONFIG_PLAN; GPU bandwidth from the Puget Systems listing", "read_on": "2026-12-23", "verified": true, "fits_sff": false, "budget_fit": true, "budget_note": "flat monthly price", "adds": {"atu_per_day": 0.2759, "aftu_per_day": 0.4139, "aiu_per_hour": 2.074, "finetunes_up_to": "22.4B", "trains_up_to": "1.05B", "runs_up_to": "29.9B", "optimal_model_in_train_days": "311M", "optimal_bound_by": "compute", "stack": "tuned", "efficiency": 0.4, "basis": "published", "source": "tuned: Meta, The Llama 3 Herd of Models (2024), sec. 3.3.4: 38-43% BF16 MFU on H100; stock: the public wheels carry the same cuBLAS / FlashAttention, taken a little lower; bw: llama.cpp-class decoding at roughly 70-80% of peak bandwidth (prior)"}, "hours": 1739.7, "time_text": "2.38 months continuous", "total_usd": 3054.7, "per_month_usd": 254.56, "parts": {"months": 12, "setup": 209.0}, "usd_per_aftu": 101.82, "usd_per_atu": 152.74, "usd_per_aiu": 0.8468, "why": "", "meets": true}, {"name": "buy-arc-pro-b60", "kind": "buy", "title": "Intel Arc Pro B60 24 GB", "gpu_name": "Intel Arc Pro B60", "backend": "xpu", "memory_gb": 24.0, "source": "Intel Arc Pro B60 datasheet (24 GB, 456 GB/s, 197 peak INT8 TOPS, 120-200 W TBP); Newegg listing", "read_on": "2026-12-27", "verified": false, "fits_sff": false, "budget_fit": true, "budget_note": "one-time purchase", "adds": {"atu_per_day": 0.3546, "aftu_per_day": 0.5319, "aiu_per_hour": 1.751, "finetunes_up_to": "22.4B", "trains_up_to": "1.05B", "runs_up_to": "29.9B", "optimal_model_in_train_days": "352M", "optimal_bound_by": "compute", "stack": "tuned", "efficiency": 0.25, "basis": "prior", "source": "no published training-efficiency benchmark found for Intel Arc / Arc Pro (searched 2026-12-27): an assumption, to be replaced by measuring"}, "hours": 1353.6, "time_text": "1.85 months continuous", "total_usd": 700.6, "per_month_usd": 58.38, "parts": {"price": 659.99, "host": 0.0, "energy_usd": 40.61, "kwh": 270.7, "resale": 0.0, "host_unpriced": "needs a host that is not priced (full-height card, 120-200 W with an 8-pin: check the box)"}, "usd_per_aftu": 23.35, "usd_per_atu": 35.03, "usd_per_aiu": 0.2956, "why": "needs a host that is not priced (full-height card, 120-200 W with an 8-pin: check the box)", "meets": false, "break_even": [{"against": "hetzner-gex45", "buy_pays_off_after_months": 1.9, "note": ""}, {"against": "featherless-mi325x-runjob", "buy_pays_off_after_jobs": 3.7, "note": ""}, {"against": "featherless-mi325x-instance", "buy_pays_off_after_jobs": 2.8, "note": ""}]}, {"name": "buy-rtx-5060-ti-16gb", "kind": "buy", "title": "NVIDIA RTX 5060 Ti 16 GB", "gpu_name": "NVIDIA GeForce RTX 5060 Ti 16GB", "backend": "cuda", "memory_gb": 16.0, "source": "TechSpot specs and price tracker (448 GB/s, 180 W; $698 on 2026-06-15, launch $429)", "read_on": "2026-12-27", "verified": false, "fits_sff": false, "budget_fit": true, "budget_note": "one-time purchase", "adds": {"atu_per_day": 0.1365, "aftu_per_day": 0.2048, "aiu_per_hour": 2.15, "finetunes_up_to": "14.9B", "trains_up_to": "700M", "runs_up_to": "19.9B", "optimal_model_in_train_days": "219M", "optimal_bound_by": "compute", "stack": "tuned", "efficiency": 0.4, "basis": "published", "source": "tuned: Meta, The Llama 3 Herd of Models (2024), sec. 3.3.4: 38-43% BF16 MFU on H100; stock: the public wheels carry the same cuBLAS / FlashAttention, taken a little lower; bw: llama.cpp-class decoding at roughly 70-80% of peak bandwidth (prior)"}, "hours": 3516.2, "time_text": "4.82 months continuous", "total_usd": 792.94, "per_month_usd": 66.08, "parts": {"price": 698.0, "host": 0.0, "energy_usd": 94.94, "kwh": 632.9, "resale": 0.0, "host_unpriced": "needs a host that is not priced (full-height, 8-pin power: check the box)"}, "usd_per_aftu": 26.43, "usd_per_atu": 39.65, "usd_per_aiu": 0.1049, "why": "trains up to 700M parameters, the model has 1B; needs a host that is not priced (full-height, 8-pin power: check the box)", "meets": false, "break_even": [{"against": "hetzner-gex45", "buy_pays_off_after_months": 2.1, "note": ""}, {"against": "featherless-mi325x-runjob", "buy_pays_off_after_jobs": 5.6, "note": ""}, {"against": "featherless-mi325x-instance", "buy_pays_off_after_jobs": 3.8, "note": ""}]}, {"name": "buy-rtx-3090-used", "kind": "buy", "title": "NVIDIA RTX 3090 24 GB, used", "gpu_name": "NVIDIA GeForce RTX 3090", "backend": "cuda", "memory_gb": 24.0, "source": "used-price trackers Dec 2026 (pcprice.watch median sold $1,608; gpusold.com about $1,700); specs NVIDIA GA102 whitepaper as remembered: 35.6 TFLOP/s FP16 tensor with FP32 accumulate, dense (71 with FP16 accumulate)", "read_on": "2026-12-27", "verified": false, "fits_sff": false, "budget_fit": true, "budget_note": "one-time purchase", "adds": {"atu_per_day": 0.2051, "aftu_per_day": 0.3076, "aiu_per_hour": 4.493, "finetunes_up_to": "22.4B", "trains_up_to": "1.05B", "runs_up_to": "29.9B", "optimal_model_in_train_days": "268M", "optimal_bound_by": "compute", "stack": "tuned", "efficiency": 0.4, "basis": "published", "source": "tuned: Meta, The Llama 3 Herd of Models (2024), sec. 3.3.4: 38-43% BF16 MFU on H100; stock: the public wheels carry the same cuBLAS / FlashAttention, taken a little lower; bw: llama.cpp-class decoding at roughly 70-80% of peak bandwidth (prior)"}, "hours": 2340.8, "time_text": "3.21 months continuous", "total_usd": 1772.89, "per_month_usd": 147.74, "parts": {"price": 1650.0, "host": 0.0, "energy_usd": 122.89, "kwh": 819.3, "resale": 0.0, "host_unpriced": "needs a host that is not priced (full-height, 2-3 slot, 2x 8-pin, a 750 W+ supply: not our small-form-factor boxes)"}, "usd_per_aftu": 59.1, "usd_per_atu": 88.64, "usd_per_aiu": 0.1686, "why": "needs a host that is not priced (full-height, 2-3 slot, 2x 8-pin, a 750 W+ supply: not our small-form-factor boxes)", "meets": false, "break_even": [{"against": "hetzner-gex45", "buy_pays_off_after_months": 6.3, "note": ""}, {"against": "featherless-mi325x-runjob", "buy_pays_off_after_jobs": 17.0, "note": ""}, {"against": "featherless-mi325x-instance", "buy_pays_off_after_jobs": 10.5, "note": ""}]}], "cheapest": "featherless-mi325x-runjob", "cheapest_within_budget_rule": "featherless-mi325x-runjob", "cheapest_per_atu": "featherless-mi325x-runjob", "cheapest_per_aiu": "featherless-mi325x-runjob", "cheapest_per_aftu": "featherless-mi325x-runjob", "basis": "units deterministic from each rows numbers (atu-1/aftu-1/aiu-1 (2026-12-27)); prices and specs from each rows source on its read_on day (verified false = derived or unconfirmed); achieved efficiency per stack from ai_units.STACKS (published or prior, each cited) unless a row states its own; electricity and the EUR rate are knobs; estimates, not quotes"}'
PLAN_JSON='{"ok": true, "plan": "(inline)", "model_name": "", "substrate": {"kind": "offer", "name": "buy-rtx-pro-4000-sff", "backend": "cuda", "title": "NVIDIA RTX PRO 4000 Blackwell SFF 24 GB"}, "job": {"params": "1B", "tokens": "20B", "tokens_per_param": 20.0, "atu_bare": 20.0, "buffer": 1.2, "atu_buffered": 24.0, "memory_to_train_gb": 16.0}, "rate": {"atu_per_day": 0.2759, "stack": "tuned", "efficiency": 0.4, "basis": "published", "source": "tuned: Meta, The Llama 3 Herd of Models (2024), sec. 3.3.4: 38-43% BF16 MFU on H100; stock: the public wheels carry the same cuBLAS / FlashAttention, taken a little lower; bw: llama.cpp-class decoding at roughly 70-80% of peak bandwidth (prior)", "trains_up_to": "1.05B"}, "notes": ["a figure on this offer is derived or remembered: confirm it"], "units": "1 ATU = 1e18 parameter-tokens of training (e.g. 1B params x 1B tokens); a compute-optimal P-param model = 20(P/1B)^2 ATU", "time": {"bare_text": "2.38 months continuous", "buffered_text": "2.86 months continuous", "buffered_hours": 2088.0, "buffered_days": 86.99}, "cost": {"usd_buffered": 1521.92, "note": ""}, "feasible": {"verdict": "feasible", "why": "it holds the model and finishes, in 2.86 months continuous (buffered)"}, "practical": {"verdict": "over-limit", "why": "takes 2.86 months continuous, past the 30-day deadline"}, "limits": {"largest_in_max_days": {"params": "587M", "bound_by": "compute"}}, "running": {"on": {"kind": "node", "name": "node-a", "backend": "cpu"}, "options": [{"quant": "bf16", "memory_gb": 2.0, "fits": true, "tokens_per_s": 9.5}, {"quant": "int8", "memory_gb": 1.0, "fits": true, "tokens_per_s": 19.0}, {"quant": "int4", "memory_gb": 0.562, "fits": true, "tokens_per_s": 33.78}], "aiu_per_hour": 0.1216, "min_tokens_per_s": 5.0, "runs_up_to": "11.7B", "bandwidth_basis": "measured", "verdict": "feasible", "practical": "practical", "quant": "bf16", "tokens_per_s": 9.5, "why": "runs at bf16, 9.5 tokens/s (2 GB)"}, "finetune": {"method": "QLoRA", "base_params": "1B", "tokens": "100M", "aftu_bare": 0.1, "aftu_buffered": 0.12, "aftu_per_day": 0.4139, "rate_basis": "prior: ATU an hour x 6/4 (no measured fine-tune benchmark yet)", "units": "1 AFTU = 1e18 base-parameter-tokens of QLoRA fine-tuning (e.g. 1B base x 1B tokens; 7B x 100M = 0.7)", "memory_gb": 0.75, "finetunes_up_to": "22.4B", "time": {"bare_text": "5.8 h", "buffered_text": "6.96 h", "buffered_hours": 6.959}, "basis": "QLoRA (Dettmers et al. 2023): 4-bit frozen base, adapters trained; memory 0.75 B/param; compute 4/6 of full training per parameter-token (no weight gradients for the base): a prior", "cost": {"usd_buffered": 1500.07, "note": ""}, "feasible": {"verdict": "feasible", "why": "it holds the 4-bit base and finishes, in 6.96 h (buffered)"}, "practical": {"verdict": "practical", "why": "finishes in 6.96 h (buffered), within 120 days"}}}'
BIG_JSON='{"ok": true, "plan": "(inline)", "model_name": "", "substrate": {"kind": "node", "name": "node-a", "backend": "cpu"}, "job": {"params": "3B", "tokens": "60B", "tokens_per_param": 20.0, "atu_bare": 180.0, "buffer": 1.2, "atu_buffered": 216.0, "memory_to_train_gb": 48.0}, "rate": {"atu_per_day": 0.00216, "stack": "tuned", "efficiency": 0.5, "basis": "prior", "source": "applied to the MEASURED fp32 matrix throughput (already an achieved figure): only the share of a training step that is not matrix work is assumed; bandwidth is the measured copy itself (a floor)", "trains_up_to": "413M"}, "notes": [], "units": "1 ATU = 1e18 parameter-tokens of training (e.g. 1B params x 1B tokens); a compute-optimal P-param model = 20(P/1B)^2 ATU", "time": {"bare_text": "2,740 months continuous", "buffered_text": "3,288 months continuous", "buffered_hours": 2400000.0, "buffered_days": 100000.0}, "cost": {"usd_buffered": null, "note": ""}, "feasible": {"verdict": "infeasible", "why": "it cannot hold 3B parameters to train (48.0 GB with Adam; it has room for 413M): no amount of time helps", "could_hold_it": ["featherless-mi325x-runjob", "featherless-mi325x-instance"]}, "practical": {"verdict": "n/a", "why": "not feasible"}, "limits": {}, "running": {"on": {"kind": "node", "name": "node-a", "backend": "cpu"}, "options": [{"quant": "bf16", "memory_gb": 6.0, "fits": true, "tokens_per_s": 3.167}, {"quant": "int8", "memory_gb": 3.0, "fits": true, "tokens_per_s": 6.333}, {"quant": "int4", "memory_gb": 1.688, "fits": true, "tokens_per_s": 11.26}], "aiu_per_hour": 0.1216, "min_tokens_per_s": 5.0, "runs_up_to": "11.7B", "bandwidth_basis": "measured", "verdict": "feasible", "practical": "practical", "quant": "int8", "tokens_per_s": 6.333, "why": "runs at int8, 6.333 tokens/s (3 GB)"}, "finetune": {"method": "QLoRA", "base_params": "3B", "tokens": "100M", "aftu_bare": 0.3, "aftu_buffered": 0.36, "aftu_per_day": 0.00324, "rate_basis": "prior: ATU an hour x 6/4 (no measured fine-tune benchmark yet)", "units": "1 AFTU = 1e18 base-parameter-tokens of QLoRA fine-tuning (e.g. 1B base x 1B tokens; 7B x 100M = 0.7)", "memory_gb": 2.25, "finetunes_up_to": "8.81B", "time": {"bare_text": "3.04 months continuous", "buffered_text": "3.65 months continuous", "buffered_hours": 2667.0}, "basis": "QLoRA (Dettmers et al. 2023): 4-bit frozen base, adapters trained; memory 0.75 B/param; compute 4/6 of full training per parameter-token (no weight gradients for the base): a prior", "cost": {"usd_buffered": null, "note": ""}, "feasible": {"verdict": "feasible", "why": "it holds the 4-bit base and finishes, in 3.65 months continuous (buffered)"}, "practical": {"verdict": "impractical", "why": "takes 3.65 months continuous, past 14 days of continuous running"}}}'
PLANS_JSON='{"ok": true, "plans": [{"ok": true, "plan": "example-100m-from-scratch", "model_name": "a 100M dense transformer, from scratch", "substrate": {"kind": "offer", "name": "featherless-mi325x-runjob", "backend": "rocm", "title": "Featherless GPU Cloud Run Job, 1 GPU"}, "job": {"params": "100M", "tokens": "2B", "tokens_per_param": 20.0, "atu_bare": 0.2, "buffer": 1.2, "atu_buffered": 0.24, "memory_to_train_gb": 1.6}, "rate": {"atu_per_day": 5.648, "stack": "tuned", "efficiency": 0.3, "basis": "published", "source": "tuned: MLPerf Training v5.0, MI325X within 3-8% of H200 on Llama 2 70B LoRA (IEEE Spectrum; AMD blog): about H200 throughput (989 TFLOP/s x 0.40) on a 1307 TFLOP/s peak = 0.30; stock: SemiAnalysis, MI300X vs H100 vs H200 Part 1: Training (Dec 2024): H100 over 2.5x MI300Xs training TFLOP/s on public ROCm builds: 0.40 x 989 / 2.5 / 1307 = 0.12 (newer ROCm may do better); bw: prior", "trains_up_to": "11.2B"}, "notes": ["a run stops at 24 h there: the job must checkpoint and resume"], "units": "1 ATU = 1e18 parameter-tokens of training (e.g. 1B params x 1B tokens); a compute-optimal P-param model = 20(P/1B)^2 ATU", "time": {"bare_text": "0.85 h", "buffered_text": "1.02 h", "buffered_hours": 1.02, "buffered_days": 0.04249}, "cost": {"usd_buffered": 2.64, "note": ""}, "feasible": {"verdict": "feasible", "why": "it holds the model and finishes, in 1.02 h (buffered)"}, "practical": {"verdict": "practical", "why": "finishes in 1.02 h (buffered), within 14 days"}, "limits": {}, "running": {"on": {"kind": "offer", "name": "featherless-mi325x-runjob", "backend": "rocm"}, "options": [{"quant": "bf16", "memory_gb": 0.2, "fits": true, "tokens_per_s": 19500.0}, {"quant": "int8", "memory_gb": 0.1, "fits": true, "tokens_per_s": 39000.0}, {"quant": "int4", "memory_gb": 0.056, "fits": true, "tokens_per_s": 69330.0}], "aiu_per_hour": 24.96, "min_tokens_per_s": 5.0, "runs_up_to": "319B", "bandwidth_basis": "published", "verdict": "feasible", "practical": "practical", "quant": "bf16", "tokens_per_s": 19500.0, "why": "runs at bf16, 19500 tokens/s (0.2 GB)"}, "finetune": {"method": "QLoRA", "base_params": "100M", "tokens": "100M", "aftu_bare": 0.01, "aftu_buffered": 0.012, "aftu_per_day": 8.472, "rate_basis": "prior: ATU an hour x 6/4 (no measured fine-tune benchmark yet)", "units": "1 AFTU = 1e18 base-parameter-tokens of QLoRA fine-tuning (e.g. 1B base x 1B tokens; 7B x 100M = 0.7)", "memory_gb": 0.07, "finetunes_up_to": "239B", "time": {"bare_text": "1.7 min", "buffered_text": "2 min", "buffered_hours": 0.03399}, "basis": "QLoRA (Dettmers et al. 2023): 4-bit frozen base, adapters trained; memory 0.75 B/param; compute 4/6 of full training per parameter-token (no weight gradients for the base): a prior", "cost": {"usd_buffered": 0.09, "note": ""}, "feasible": {"verdict": "feasible", "why": "it holds the 4-bit base and finishes, in 2 min (buffered)"}, "practical": {"verdict": "practical", "why": "finishes in 2 min (buffered), within 14 days"}}}], "count": 1}'
IMP_JSON='{"ok": true, "plan": "(inline)", "model_name": "", "substrate": {"kind": "isle", "name": "isle (1 nodes)", "backend": "cpu"}, "job": {"params": "100M", "tokens": "2B", "tokens_per_param": 20.0, "atu_bare": 0.2, "buffer": 1.2, "atu_buffered": 0.24, "memory_to_train_gb": 1.6}, "rate": {"atu_per_day": 0.00216, "stack": "tuned", "efficiency": 0.5, "basis": "prior", "source": "ideal sum (ai-capacity gave no sharded figure)", "trains_up_to": "413M"}, "notes": ["ideal sum (ai-capacity gave no sharded figure)"], "units": "1 ATU = 1e18 parameter-tokens of training (e.g. 1B params x 1B tokens); a compute-optimal P-param model = 20(P/1B)^2 ATU", "time": {"bare_text": "3.04 months continuous", "buffered_text": "3.65 months continuous", "buffered_hours": 2667.0, "buffered_days": 111.1}, "cost": {"usd_buffered": null, "note": ""}, "feasible": {"verdict": "feasible", "why": "it holds the model and finishes, in 3.65 months continuous (buffered)"}, "practical": {"verdict": "impractical", "why": "takes 3.65 months continuous, past 14 days of continuous running"}, "limits": {}, "running": {"on": {"kind": "node", "name": "node-a", "backend": "cpu"}, "options": [{"quant": "bf16", "memory_gb": 0.2, "fits": true, "tokens_per_s": 95.0}, {"quant": "int8", "memory_gb": 0.1, "fits": true, "tokens_per_s": 190.0}, {"quant": "int4", "memory_gb": 0.056, "fits": true, "tokens_per_s": 337.8}], "aiu_per_hour": 0.1216, "min_tokens_per_s": 5.0, "runs_up_to": "11.7B", "bandwidth_basis": "measured", "verdict": "feasible", "practical": "practical", "quant": "bf16", "tokens_per_s": 95.0, "why": "runs at bf16, 95 tokens/s (0.2 GB)"}, "finetune": {"method": "QLoRA", "base_params": "100M", "tokens": "100M", "aftu_bare": 0.01, "aftu_buffered": 0.012, "aftu_per_day": 0.00324, "rate_basis": "prior: ATU an hour x 6/4 (no measured fine-tune benchmark yet)", "units": "1 AFTU = 1e18 base-parameter-tokens of QLoRA fine-tuning (e.g. 1B base x 1B tokens; 7B x 100M = 0.7)", "memory_gb": 0.07, "finetunes_up_to": "8.81B", "time": {"bare_text": "3.09 days", "buffered_text": "3.7 days", "buffered_hours": 88.89}, "basis": "QLoRA (Dettmers et al. 2023): 4-bit frozen base, adapters trained; memory 0.75 B/param; compute 4/6 of full training per parameter-token (no weight gradients for the base): a prior", "cost": {"usd_buffered": null, "note": ""}, "feasible": {"verdict": "feasible", "why": "it holds the 4-bit base and finishes, in 3.7 days (buffered)"}, "practical": {"verdict": "practical", "why": "finishes in 3.7 days (buffered), within 14 days"}}}'
door() { printf '{"success": true, "solutionName": "x", "trace": {"status": "completed", "finalReturnValue": %s}}' "$1"; }
WANTED='{"ok": true, "module": "", "count": 3, "conflicts": [{"tool": "make", "probes": ["gmake", "make"]}], "tools": [{"tool": "blender", "probe": "pol-st-blender", "knob": "POLARI_BLENDER", "modules": ["mechanical"]}, {"tool": "freecad", "probe": "pol-st-freecadcmd", "knob": "POLARI_FREECAD", "modules": ["mechanical"]}, {"tool": "ngspice", "probe": "pol-st-not-installed", "knob": "POLARI_NGSPICE", "modules": ["computelod", "hwdigital"]}]}'
tools() { ( env -u POLARI_BLENDER -u POLARI_FREECAD -u POLARI_NGSPICE PATH="$BIN:$PATH" bash "$HERE/resources.sh" tools "$@" ); }
body_of() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$1" "$2" 2>&1; }

set_reply "$(door "$WANTED")"
out=$(tools --api $API 2>&1); rc=$?
eq  'tools: exit 0' 0 "$rc"
has 'tools: the generic solution door' "-X POST" "$(cat "$LOG")"
has 'tools: the generic solution door, by path' "$API/executeSolutionStepped" "$(cat "$LOG")"
eq  'tools: only the question is sent, nothing is written' 1 "$(wc -l < "$LOG" | tr -d ' ')"
eq  'tools: the solution asked for' 'resources-run-tools-wanted' "$(body_of "$BODY" 'd["solutionName"]')"
has 'tools: found on the PATH, with the first line of its version' "blender          path     $BIN/pol-st-blender   Blender 3.6.23   for mechanical" "$out"
has 'tools: a program that is not here is said to be missing' 'freecad          missing   for mechanical' "$out"
has 'tools: the modules that ask for it are named' 'ngspice          missing   for computelod, hwdigital' "$out"
has 'tools: the count' '1 of 3 here' "$out"
has 'tools: a tool named with two programs is said, not looked for' 'NOT looked for: make is named with different programs (gmake, make)' "$out"
hasnt 'tools: nothing is said to be recorded' 'recorded as' "$out"

out=$(tools --module mechanical --api $API 2>&1)
eq  'tools --module: the module is the input' 'mechanical' "$(body_of "$BODY" 'd["inputParams"]["module"]')"

out=$(tools --path "freecad=$OPT/freecadcmd" --api $API 2>&1); rc=$?
eq  'tools --path: exit 0' 0 "$rc"
has 'tools --path: a stated program is found as stated' "freecad          stated   $OPT/freecadcmd   FreeCAD 1.1.4 Revision: 1 (Git)" "$out"
has 'tools --path: the count' '2 of 3 here' "$out"
out=$(POLARI_FREECAD="$OPT/freecadcmd" bash -c "PATH='$BIN:$PATH' bash '$HERE/resources.sh' tools --api $API" 2>&1)
has 'tools: the knob POLARI_<TOOL> names a program' "freecad          knob     $OPT/freecadcmd" "$out"
out=$(POLARI_FREECAD="$OPT/notes.txt" bash -c "PATH='$BIN:$PATH' bash '$HERE/resources.sh' tools --api $API" 2>&1)
has 'tools: a knob that names no program is said, and the tool is missing' "freecad          missing   (POLARI_FREECAD names $OPT/notes.txt, which is not a program)" "$out"
printf '#!/bin/bash\necho "Color management: using fallback mode for management"\necho "Blender 3.0.1"\n' > "$OPT/noisy"; chmod +x "$OPT/noisy"
out=$(tools --path "blender=$OPT/noisy" --api $API 2>&1)
has 'tools: warnings printed before the version are not taken for it' "blender          stated   $OPT/noisy   Blender 3.0.1" "$out"
out=$(tools --no-version --api $API 2>&1)
has 'tools --no-version: found, and no program was started' "$BIN/pol-st-blender   version not said" "$out"

out=$(tools --path "freecad=$OPT/notes.txt" --api $API 2>&1); rc=$?
eq  'tools --path to something that is not a program: exit 2' 2 "$rc"
has 'tools --path to something that is not a program: said' 'that is not a program on this device' "$out"
out=$(tools --path "kicad=$OPT/freecadcmd" --api $API 2>&1); rc=$?
eq  'tools --path for a tool nobody asks for: exit 2' 2 "$rc"
has 'tools --path for a tool nobody asks for: the asked-for tools are named' 'asked for: blender, freecad, ngspice' "$out"
out=$(tools --path freecad --api $API 2>&1); rc=$?
eq  'tools --path without =: exit 2' 2 "$rc"

out=$(tools --json --api $API 2>&1); rc=$?
eq  'tools --json: exit 0' 0 "$rc"
eq  'tools --json: the reading in the shape the record analysis takes' 'found_by,notes,probe,program_path,tool,version' "$(printf '%s' "$out" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(",".join(sorted(d["readings"][0])) if d.get("observed_at") else "no time")' 2>&1)"

# a tool that goes by several program names (FreeCAD: freecadcmd, or a snap's freecad.cmd): each is tried, in order
SNAP="$T/snapbin"; mkdir -p "$SNAP"
printf '#!/bin/bash\necho "FreeCAD 1.1.4 Revision: 2 (Git)"\n' > "$SNAP/pol-st-freecad.cmd"; chmod +x "$SNAP/pol-st-freecad.cmd"
SEVERAL='{"ok": true, "module": "", "count": 1, "conflicts": [], "tools": [{"tool": "freecad", "probe": "pol-st-freecadcmd", "probes": ["pol-st-freecadcmd", "pol-st-freecad.cmd"], "knob": "POLARI_FREECAD", "modules": ["mechanical"]}]}'
set_reply "$(door "$SEVERAL")"
out=$(tools --api $API 2>&1)
has 'tools: with none of its program names on the PATH a tool is missing' 'freecad          missing   for mechanical' "$out"
out=$(PATH="$SNAP:$PATH" tools --api $API 2>&1)
has 'tools: a tool is found under its second program name' "freecad          path     $SNAP/pol-st-freecad.cmd   FreeCAD 1.1.4 Revision: 2 (Git)" "$out"
printf '#!/bin/bash\necho "FreeCAD 1.1.4 Revision: 3 (Git)"\n' > "$SNAP/pol-st-freecadcmd"; chmod +x "$SNAP/pol-st-freecadcmd"
out=$(PATH="$SNAP:$PATH" tools --api $API 2>&1)
has 'tools: the first program name wins when both are here' "freecad          path     $SNAP/pol-st-freecadcmd   FreeCAD 1.1.4 Revision: 3 (Git)" "$out"

# tools --record: two calls, the question and then the reading
set_reply "$(door "$WANTED")"
then_reply 2 "$(door '{"ok": true, "node": "pol-core", "found": 2, "missing": 1, "rows": []}')"
out=$(tools --record pol-core --path "freecad=$OPT/freecadcmd" --api $API 2>&1); rc=$?
eq  'tools --record: exit 0' 0 "$rc"
eq  'tools --record: two calls' 2 "$(wc -l < "$LOG" | tr -d ' ')"
eq  'tools --record: the second call is the record solution' 'resources-run-tools-record' "$(body_of "$BODY.2" 'd["solutionName"]')"
eq  'tools --record: the node is named in the input' 'pol-core' "$(body_of "$BODY.2" 'd["inputParams"]["node"]')"
eq  'tools --record: every wanted tool is in the reading, found or not' 'blender:path,freecad:stated,ngspice:' "$(body_of "$BODY.2" '",".join(r["tool"] + ":" + r["found_by"] for r in d["inputParams"]["readings"])')"
eq  'tools --record: the time of the look is sent' True "$(body_of "$BODY.2" 'd["inputParams"]["observed_at"].startswith("20")')"
has 'tools --record: said plainly' 'recorded as NodeInstalledTool rows for the node pol-core' "$out"
hasnt 'tools --record: TLS never bypassed' ' -k ' " $(cat "$LOG") "

set_reply "$(door "$WANTED")"
then_reply 2 "$(door '{"ok": false, "node": "nowhere", "error": "no PolariNodeMachine row named \"nowhere\""}')"
out=$(tools --record nowhere --api $API 2>&1); rc=$?
eq  'tools --record refused: exit 1' 1 "$rc"
has 'tools --record refused: the backend'"'"'s words' 'no PolariNodeMachine row named' "$out"
hasnt 'tools --record refused: nothing is said to be recorded' 'recorded as' "$out"
set_reply "$(door "$WANTED")"
then_reply 2 "$(door '{"ok": false, "node": "nowhere", "error": "no PolariNodeMachine row named \"nowhere\""}')"
out=$(tools --record nowhere --json --api $API 2>/dev/null); rc=$?
eq  'tools --record refused --json: exit 1' 1 "$rc"
eq  'tools --record refused --json: the answer itself' 'False' "$(printf '%s' "$out" | python3 -c 'import json,sys; print(json.load(sys.stdin)["ok"])' 2>&1)"
out=$(tools --record 2>&1); rc=$?
eq  'tools --record without a node: exit 2' 2 "$rc"

set_reply '{"success": true, "trace": {"status": "failed", "errorSummary": "analysis resources-tools-wanted is disabled on its row"}}'
out=$(tools --api $API 2>&1); rc=$?
eq  'tools: a solution that returns nothing is a refusal, exit 1' 1 "$rc"
has 'tools: and the reason the engine gave is said' 'disabled on its row' "$out"
set_reply '{"success": false, "error": "Solution \"resources-run-tools-wanted\" not found"}' 404
out=$(tools --api $API 2>&1); rc=$?
eq  'tools: a backend without the solution refuses, exit 1' 1 "$rc"
has 'tools: with its words' 'not found' "$out"

# tools --recorded: the rows as they stand, nothing looked for
set_reply "$(door '{"ok": true, "node": "", "count": 2, "found": 1, "rows": [{"name": "blender@pol-core", "tool": "blender", "node_name": "pol-core", "state": "found", "program_path": "/opt/blender/blender", "version": "Blender 3.6.23", "found_by": "knob", "probe": "blender", "last_seen_at": "2026-12-07T19:00:00+00:00", "checked_at": "2026-12-07T19:00:00+00:00", "notes": ""}, {"name": "freecad@pol-core", "tool": "freecad", "node_name": "pol-core", "state": "missing", "program_path": "/opt/freecad/freecadcmd", "version": "FreeCAD 1.1.4", "found_by": "stated", "probe": "freecadcmd", "last_seen_at": "2026-12-06T08:00:00+00:00", "checked_at": "2026-12-07T19:00:00+00:00", "notes": ""}]}')"
out=$(tools --recorded --api $API 2>&1); rc=$?
eq  'tools --recorded: exit 0' 0 "$rc"
eq  'tools --recorded: the list solution, every device' 'resources-run-tools-list|' "$(body_of "$BODY" 'd["solutionName"] + "|" + d["inputParams"]["node"]')"
has 'tools --recorded: a found row' 'blender          knob     /opt/blender/blender   Blender 3.6.23   on pol-core, looked 2026-12-07T19:00:00' "$out"
has 'tools --recorded: a row that went missing says where and when it was last seen' 'freecad          missing   last seen 2026-12-06T08:00:00 at /opt/freecad/freecadcmd   on pol-core' "$out"
tools --recorded 'pol core' --api $API >/dev/null 2>&1
eq  'tools --recorded <node>: the node is the input' 'pol core' "$(body_of "$BODY" 'd["inputParams"]["node"]')"
set_reply "$(door '{"ok": true, "node": "econ-core", "count": 0, "found": 0, "rows": []}')"
out=$(tools --recorded econ-core --api $API 2>&1)
has 'tools --recorded: no reading yet says how to take one' 'no reading yet for econ-core (pol resources tools --record <node>, run on that device)' "$out"
out=$(tools --recorded --record pol-core --api $API 2>&1); rc=$?
eq  'tools --recorded with --record: usage, exit 2' 2 "$rc"
out=$(tools --nonsense --api $API 2>&1); rc=$?
eq  'tools with an unknown flag: exit 2' 2 "$rc"

# ---------------------------------------------------------------- compute + ai-capacity (aic-1)
# compute reads a FAKE device (--no-bench: nothing is measured, --no-programs: no nvidia-smi/docker started); the
# backend answer of ai-capacity is canned from the real calculator (resources/custom/ai_capacity.capacity).
TBL="$T/backends.json"; cp "$HERE/../../polari-rf-node/polari-torch-tools/backends.json" "$TBL" 2>/dev/null || printf '{"torch":"2.14.0","order":["cpu"],"backends":{"cpu":{"vendor":"any","title":"CPU","needs":{},"run":[]}}}' > "$TBL"
compute() { ( env PATH="$BIN:$PATH" POLARI_TORCH_BACKENDS="$TBL" bash "$HERE/resources.sh" compute "$@" ); }
set_reply "$(door '{"ok": true, "node": "pol-core", "busy": false}')"
out=$(compute --no-bench --no-programs --api $API 2>&1); rc=$?
eq  'compute: exit 0' 0 "$rc"
has 'compute: names the PyTorch backend' 'PyTorch backend:' "$out"
has 'compute --no-bench: says it did not measure' 'not measured (--no-bench)' "$out"
eq  'compute: nothing is sent without --record' 0 "$(wc -l < "$LOG" | tr -d ' ')"
out=$(compute --no-bench --no-programs --json 2>&1)
has 'compute --json: the reading the record analysis takes' '"torch_backend"' "$out"
out=$(compute --no-bench --no-programs --record pol-core --api $API 2>&1); rc=$?
eq  'compute --record: exit 0' 0 "$rc"
eq  'compute --record: the record solution' 'resources-run-compute-record' "$(body_of "$BODY" 'd["solutionName"]')"
eq  'compute --record: the node is the input' 'pol-core' "$(body_of "$BODY" 'd["inputParams"]["node"]')"
has 'compute --record: the whole reading goes with it' 'cpu_gflops' "$(body_of "$BODY" 'sorted(d["inputParams"]["reading"])')"
has 'compute --record: said' 'recorded as the NodeComputeReading of pol-core' "$out"
set_reply "$(door "$CAP_JSON")"
out=$(pol ai-capacity --days 14 --sync-every 50 --quant int8 --min-tokens-per-s 8 --api $API 2>&1); rc=$?
eq  'ai-capacity: exit 0' 0 "$rc"
eq  'ai-capacity: the solution' 'resources-run-ai-capacity' "$(body_of "$BODY" 'd["solutionName"]')"
eq  'ai-capacity: knobs are inputs (--sync-every -> sync_every, --min-tokens-per-s -> min_tokens_per_s)' "{'days': '14', 'sync_every': '50', 'quant': 'int8', 'min_tokens_per_s': '8'}" "$(body_of "$BODY" 'd["inputParams"]')"
has 'ai-capacity: training is its own section' 'TRAINING  (budget' "$out"
has 'ai-capacity: running a model is its own section' 'RUNNING A MODEL  (int4' "$out"
has 'ai-capacity: training core AI maximum' 'core AI maximum, pol-core alone: 27.9M params' "$out"
has 'ai-capacity: running core AI maximum, bound by bandwidth' 'bound by memory bandwidth, 18.8 GB/s' "$out"
has 'ai-capacity: both training cluster strategies' 'sharded (FSDP / ZeRO-3)' "$out"
has 'ai-capacity: run replicas add streams' 'replicas                 5.44B on pol-core, isle-core' "$out"
has 'ai-capacity: the pipeline says why it does not help on CPUs' 'adds memory, not speed' "$out"
has 'ai-capacity: tensor parallel over 1 GbE is flagged' 'NOT RECOMMENDED' "$out"
has 'ai-capacity: per device, trains and runs side by side' 'trains 27.9M   runs 6.68B' "$out"
has 'ai-capacity: a busy reading is named' 'measured while busy' "$out"
out=$(pol ai-capacity --bogus 2>&1); rc=$?
eq  'ai-capacity: an unknown flag is exit 2' 2 "$rc"

# ---------------------------------------------------------------- rent or buy (aic-4)
set_reply "$(door "$OFF_JSON")"
out=$(pol offers --api $API 2>&1); rc=$?
eq  'offers: exit 0' 0 "$rc"
eq  'offers: the solution' 'resources-run-compute-offers' "$(body_of "$BODY" 'd["solutionName"]')"
has 'offers: a monthly rental with its setup fee' 'hetzner-gex45                rent_monthly EUR 214.0/month + 209.0 setup' "$out"
has 'offers: prepaid hourly is said' '/GPU-hour prepaid' "$out"
has 'offers: a card that fits a small box is said' '[fits a small-form-factor box]' "$out"
has 'offers: an unverified figure is said' 'NOT VERIFIED' "$out"
out=$(pol offers extra --api $API 2>&1); rc=$?
eq  'offers with an argument: exit 2' 2 "$rc"
set_reply "$(door "$CMP_JSON")"
out=$(pol compare --months 12 --train-params 1e9 --stack stock --kwh-price 0.13 --api $API 2>&1); rc=$?
eq  'compare: exit 0' 0 "$rc"
eq  'compare: the solution' 'resources-run-compute-compare' "$(body_of "$BODY" 'd["solutionName"]')"
eq  'compare: the need, the stack and the tariff are inputs' "{'months': '12', 'train_params': '1e9', 'stack': 'stock', 'kwh_price': '0.13'}" "$(body_of "$BODY" 'd["inputParams"]')"
has 'compare: the units are defined' '1 ATU = 1e18 parameter-tokens' "$out"
has 'compare: the job in ATU and parameters' 'a training job of 20 ATU (1B params x 20B tokens)' "$out"
has 'compare: the isle now, on the same scale' 'The isle now:' "$out"
has 'compare: the cheapest that meets it' 'Cheapest that meets the need: featherless-mi325x-runjob' "$out"
has 'compare: per-unit cheapest' 'Cheapest per ATU (training): featherless-mi325x-runjob' "$out"
has 'compare: dollars per ATU on a row' '/ATU' "$out"
has 'compare: AFTU is defined' '1 AFTU = 1e18 base-parameter-tokens' "$out"
has 'compare: dollars per AFTU on a row' '/AFTU' "$out"
has 'compare: cheapest per AFTU' 'per AFTU (fine-tuning): featherless-mi325x-runjob' "$out"
has 'compare: the backend on a row' 'rocm' "$out"
has 'compare: a ceiling stops a card' 'trains up to 700M parameters, the model has 1B' "$out"
has 'compare: where the efficiency came from' '(published)' "$out"
has 'compare: an unpriced host is said' 'needs a host that is not priced' "$out"
has 'compare: a job time over a day reads in days' '(3.54 days)' "$out"
has 'compare: a job time over five weeks reads in months of continuous running' '(2.38 months continuous)' "$out"
has 'compare: the isle on the job, in months' 'this job on every device at once: ' "$out"

out=$(pol compare --bogus 1 2>&1); rc=$?
eq  'compare: an unknown flag is exit 2' 2 "$rc"

# ---------------------------------------------------------------- training plans (aic-6)
set_reply "$(door "$PLAN_JSON")"
out=$(pol train-plan --params 1e9 --on offer:buy-rtx-pro-4000-sff --run-on node:node-a --max-days 30 --practical-days 120 --api $API 2>&1); rc=$?
eq  'train-plan: exit 0' 0 "$rc"
eq  'train-plan: the solution' 'resources-run-training-plan' "$(body_of "$BODY" 'd["solutionName"]')"
eq  'train-plan: --on / --run-on split into kind and name' "{'params': '1e9', 'substrate_kind': 'offer', 'substrate': 'buy-rtx-pro-4000-sff', 'run_substrate_kind': 'node', 'run_substrate': 'node-a', 'max_days': '30', 'practical_days': '120'}" "$(body_of "$BODY" 'd["inputParams"]')"
has 'train-plan: the job, bare and buffered' '= 20 ATU bare, 24 ATU with the 1.2x buffer' "$out"
has 'train-plan: time in months of continuous running' '2.86 months continuous with the buffer (bare minimum 2.38 months continuous)' "$out"
has 'train-plan: feasible but over a deadline, on two axes' 'TRAIN     FEASIBLE · OVER A LIMIT' "$out"
has 'train-plan: the run side, apart, on its own node' 'RUN       FEASIBLE · PRACTICAL  on node node-a' "$out"
has 'train-plan: the run precision and speed' 'runs at bf16, 9.5 tokens/s' "$out"
has 'train-plan: the largest model in the deadline' 'in the deadline  587M' "$out"
set_reply "$(door "$BIG_JSON")"
out=$(pol train-plan --params 3e9 --on node:node-a --api $API 2>&1); rc=$?
has 'train-plan: infeasible at any time, said plainly (practical not asked)' 'TRAIN     INFEASIBLE (at any time) · -' "$out"
has 'train-plan: a model infeasible to train can still run' 'RUN       FEASIBLE · PRACTICAL' "$out"
has 'train-plan: 3B infeasible to train on a node, fine-tunable there' 'FINE-TUNE FEASIBLE' "$out"
has 'train-plan: what could hold it' 'could hold it: featherless-mi325x-runjob' "$out"
set_reply "$(door "$IMP_JSON")"
out=$(pol train-plan --params 1e8 --on isle --api $API 2>&1)
has 'train-plan: 100M on old clustered computers is feasible but impractical' 'TRAIN     FEASIBLE · IMPRACTICAL' "$out"
has 'train-plan: impractical says why' 'past 14 days of continuous running' "$out"
has 'train-plan: the fine-tune verdict, third and apart' 'FINE-TUNE FEASIBLE · PRACTICAL  (QLoRA: a pretrained 100M on 100M tokens' "$out"
has 'train-plan: fine-tuning in its own unit, AFTU' '= 0.01 AFTU bare, 0.012 with the buffer' "$out"
has 'train-plan: the AFTU rate and its basis' 'AFTU/day (prior' "$out"
set_reply "$(door "$PLAN_JSON")"
out=$(pol train-plan example-100m-from-scratch --buffer 1.5 --api $API 2>&1)
eq  'train-plan <saved>: the name and an override' "{'plan': 'example-100m-from-scratch', 'buffer': '1.5'}" "$(body_of "$BODY" 'd["inputParams"]')"
out=$(pol train-plan --params 2e8 --on isle --save mine --api $API 2>&1)
eq  'train-plan --save: the record solution' 'resources-run-training-plan-record' "$(body_of "$BODY" 'd["solutionName"]')"
eq  'train-plan --save: the name, isle substrate' "{'params': '2e8', 'substrate_kind': 'isle', 'substrate': '', 'name': 'mine'}" "$(body_of "$BODY" 'd["inputParams"]')"
out=$(pol train-plan --on moon 2>&1); rc=$?
eq  'train-plan: a bad --on is exit 2' 2 "$rc"
set_reply "$(door "$PLANS_JSON")"
out=$(pol train-plans --api $API 2>&1); rc=$?
eq  'train-plans: exit 0' 0 "$rc"
has 'train-plans: the example plan' 'Plan example-100m-from-scratch' "$out"
has 'train-plans: its verdicts' 'TRAIN     FEASIBLE · PRACTICAL' "$out"

# ---------------------------------------------------------------- unreachable / unknown / help
set_reply '' 000 7
out=$(pol nodes --api $API 2>&1); rc=$?
eq  'unreachable: exit 2' 2 "$rc"
has 'unreachable: said' 'unreachable' "$out"
out=$(pol nonsense 2>&1); rc=$?
eq  'unknown verb: exit 2' 2 "$rc"
out=$(pol help 2>&1); rc=$?
eq  'help: exit 0' 0 "$rc"
for v in 'device --record <node>' 'nodes' 'refresh <node>' 'profiles [<subject>]' 'measure <subject>' 'fit <node>' 'tools --record <node>' 'tools --recorded [<node>]' '--path <tool>=<program>' 'compute --record <node>' 'ai-capacity' 'accelerators' 'offers' 'compare' '--train-params P' 'parameter-tokens' 'train-plan' 'train-plans' '--on offer:<name>'; do has "help names: $v" "$v" "$out"; done
has 'the command is registered in index.js' "script: 'resources.sh'" "$(cat "$HERE/../index.js")"

echo "$PASS/$((PASS+FAIL)) resources-selftest checks passed"; [ "$FAIL" -eq 0 ]
