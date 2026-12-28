#!/bin/bash
# resources.sh — `pol resources`: what a device has free, and what Polari's resource rows say (iwd arc).
# No ledger of its own: `device` and `tools` read this machine; every other verb is a door the resources module
# already has (PolariNodeMachine specs, ModuleResourceProfile rows, the fit verdict). `tools` (iwd-7a) runs the
# module's three tool analyses as solutions through the generic door and keeps NodeInstalledTool rows.
# Never root, never a placement.
#
#   pol resources help
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/log.sh"
source "$SCRIPT_DIR/lib/pol-api.sh"

usage() {
printf '%b\n' "$(cat <<USAGE
${BOLD}pol resources${NC} — read what a device has free before and after something is added (read-only unless said)

  Shared flags: ${CYAN}--api URL${NC}  ${CYAN}--json${NC}   Exit: 0 ok · 1 refused (backend's words on stderr) · 2 unreachable / usage

  ${CYAN}device${NC}                          THIS device now: CPUs, memory, swap, disks, load, memory per container
                                  (local; docker is only asked, nothing is changed)
  ${CYAN}device --record <node>${NC}          the same, and WRITES the reading onto the node's row
                                  POST /api/topology/nodes/<node>/resources   (swap and containers are not recorded:
                                  the row has no field for them)
  ${CYAN}nodes${NC}                           every node's recorded reading and its age   GET  /api/topology/resources
  ${CYAN}node <node>${NC}                     one node's recorded reading                 GET  /api/topology/nodes/<node>/resources
  ${CYAN}refresh <node>${NC}                  the backend re-observes the node itself     POST /api/topology/nodes/<node>/refresh-resources
  ${CYAN}profiles [<subject>]${NC}            what each module or engine is said to cost  GET  /api/resources/profiles
  ${CYAN}measure <subject> [--url U]${NC}     measure a module or an engine worker; WRITES the measured values onto its profile
                                  POST /api/resources/measure
  ${CYAN}fit <node> <module>[,<module>…]${NC} would these modules fit on that node: yes | tight | no
                                  GET  /api/topology/fit   (exit 1 when the answer is no)

  ${CYAN}tools${NC}                           which of the programs the manifests name THIS device has (FreeCAD, Blender …):
                                  where, which version, how it was found. Asks the backend which programs are
                                  wanted, then looks here; a program is only started to ask its version
                                    ${CYAN}--module <module>${NC}        only the programs that module names
                                    ${CYAN}--path <tool>=<program>${NC}  state where one is (else: its POLARI_<TOOL> knob, then the PATH)
                                    ${CYAN}--no-version${NC}             start no program at all
  ${CYAN}tools --record <node>${NC}           the same, and WRITES one NodeInstalledTool row per program for that node
  ${CYAN}tools --recorded [<node>]${NC}       the rows as they stand (nothing is looked for)
                                  all three run a solution: POST /executeSolutionStepped  resources-run-tools-wanted | -record | -list

  ${CYAN}accelerators${NC}                    which PyTorch backend THIS device can run (cu130 | cu126 | rocm | xpu | cpu): its GPUs,
                                  a verdict per backend (ready / host setup missing / unsupported, with why), and the
                                  torch-engines image to build and the docker run flags for it. Local, read-only;
                                  rules: polari-torch-tools/backends.json  (${CYAN}--table F${NC}  ${CYAN}--no-programs${NC})

  ${CYAN}compute${NC}                         what THIS device can do for AI: CPU throughput MEASURED (numpy, nice 19, a few
                                  seconds), memory, network link, GPUs and their PyTorch backend  (${CYAN}--no-bench${NC})
  ${CYAN}compute --record <node>${NC}         the same, and WRITES it as the node's NodeComputeReading row (one per device)
  ${CYAN}compute --recorded [<node>]${NC}     the rows as they stand
  ${CYAN}ai-capacity${NC}                     from the rows, for TRAINING and for RUNNING a model separately: the CORE AI
                                  MAXIMUM (one computer alone) and the CLUSTER EQUIVALENT (train: replicated, sharded;
                                  run: replicas, pipeline, tensor parallel). Different capabilities, never one sum
                                    train ${CYAN}--days N${NC} (7)  ${CYAN}--mfu F${NC} (0.5)  ${CYAN}--sync-every N${NC} (1; >1 = local SGD)  ${CYAN}--step-tokens N${NC}
                                    run   ${CYAN}--quant bf16|int8|int4${NC} (int4)  ${CYAN}--min-tokens-per-s F${NC} (5)  ${CYAN}--prompt-tokens N${NC} (1000)
                                    both  ${CYAN}--headroom F${NC} (0.7)  ${CYAN}--link-efficiency F${NC} (0.9)  ${CYAN}--hop-latency-ms F${NC} (0.5)
                                  all through solutions: resources-run-compute-record | -list | resources-run-ai-capacity

  ${CYAN}offers${NC}                          ways to get more compute: rentals (hourly prepaid, monthly) and purchases (a card,
                                  and its host when no box we have takes it), each with its source and day read
  ${CYAN}compare${NC}                         RENT OR BUY: every offer against a need, its cost over the horizon, what it adds
                                  (the model it runs, the one it trains), the budget rule, and buy-vs-rent break-evens
                                  in AI units, the same on CPU, GPU or ASIC: ATU = 1e18 parameter-tokens trained, AFTU = 1e18 fine-tuned
                                  (1B params x 1B tokens), AIU = 1e15 parameter-tokens decoded at int4
                                    need  ${CYAN}--hours-per-month H${NC} | ${CYAN}--train-params P${NC} [${CYAN}--train-tokens T${NC}] | ${CYAN}--atu A${NC} | ${CYAN}--work-pflop W${NC}
                                          ${CYAN}--months N${NC} (12)  ${CYAN}--need-memory-gb G${NC}
                                    cost  ${CYAN}--kwh-price USD${NC} (0.15: set yours)  ${CYAN}--usd-per-eur R${NC} (1.10)  ${CYAN}--resale-fraction F${NC} (0)
                                    speed ${CYAN}--stack tuned${NC} (best published) | ${CYAN}stock${NC} (untuned PyTorch)  ${CYAN}--headroom${NC} (0.7)  ${CYAN}--train-days${NC} (7)

  ${CYAN}train-plan${NC} [<saved plan>]           PLAN TRAINING ONE MODEL on a chosen substrate, in AI units, with a buffer (1.2x the
                                  bare minimum), the time and the cost; TRAIN, RUN and FINE-TUNE judged apart, each on two axes:
                                  FEASIBLE (at all, given any time: can it hold the model) and PRACTICAL (within
                                  --practical-days of continuous running and the limits; running: fast enough)
                                    ${CYAN}--params P${NC} [${CYAN}--tokens T${NC} | ${CYAN}--tokens-per-param${NC} (20)]  ${CYAN}--on offer:<name>${NC} | ${CYAN}node:<name>${NC} | ${CYAN}benchmark:<node>${NC} | ${CYAN}isle${NC}
                                    ${CYAN}--run-on${NC} (default: --on)  ${CYAN}--min-tokens-per-s${NC} (5)  ${CYAN}--practical-days${NC} (14)
                                  and a third verdict, FINE-TUNE: QLoRA of a pretrained model that size on the --on
                                  substrate  ${CYAN}--finetune-tokens${NC} (100M)
                                    ${CYAN}--buffer${NC} (1.2)  ${CYAN}--stack${NC}  ${CYAN}--max-days D${NC}  ${CYAN}--max-usd U${NC}  ${CYAN}--save <name>${NC}
                                  a CLUSTER of the --on offer or node: ${CYAN}--count N${NC} over ${CYAN}--link-gbps G${NC} (1); data parallel when
                                  one copy holds the model, else sharded (ZeRO-3); the network's share of each step is paid
                                  ${CYAN}--step-tokens${NC} (524288)  ${CYAN}--micro-tokens${NC} (16384)
                                  DIFFERENT cards together: ${CYAN}--on cluster:offer:a*2,offer:b,benchmark:box${NC} ${CYAN}--link-gbps G${NC}
                                  (the batch split by speed; across GPU vendors the plan says the collectives go over gloo)
                                  ${CYAN}--slow-factor F${NC} (2): practical-slow up to F x --practical-days; 1 = a hard line
                                  ${CYAN}--usd-per-day D${NC}: what a day sooner is worth, to weigh cost against time
                                  ${CYAN}--link-efficiency F${NC} (0.9; measured by the torch worker's /collective)
                                  ${CYAN}--sync-every H${NC} (1): local SGD, a sync every H steps (the network / H; slower convergence, unpriced)
                                  a plan is a TrainingPlan row: make or change one in the UI (no code) or with --save
  ${CYAN}train-plans${NC}                     every saved plan, estimated
  ${CYAN}benchmark${NC}                       MEASURE what this device achieves under PyTorch: asks the torch-engines worker's
                                  /benchmark (matmul TFLOP/s, copy and decode GB/s, a training step in ATU/h, the
                                  fine-tune shape in AFTU/h)  ${CYAN}--url${NC} (http://localhost:9820)  ${CYAN}--seconds${NC} (20, <= 120)
                                  ${CYAN}--size small|medium${NC}  ${CYAN}--device accelerator|cpu${NC}  ${CYAN}--record <node>${NC} keeps it as the
                                  node's AcceleratorBenchmark (then: train-plan --on benchmark:<node>, rates MEASURED)
  ${CYAN}benchmark --recorded${NC} [<node>]   the benchmarks kept
  ${CYAN}rungs${NC}                           THE MEMORY LADDER (6/8/12/16/24/32/48/64/96 GB): what each rung can train, fine-tune and
                                  run, per model size, feasible from memory; practical at ${CYAN}--tflops${NC} / ${CYAN}--gbps${NC} or per card
                                  on record  ${CYAN}--rungs${NC} 12,16  ${CYAN}--models${NC} 1e8,1e9  ${CYAN}--backend${NC}  ${CYAN}--stack${NC}  ${CYAN}--practical-days${NC}
                                  each rung as a cluster: ${CYAN}--count N${NC} cards over ${CYAN}--link-gbps G${NC} (running stays per card)

  Adding pieces one at a time:  pol resources device   → add ONE piece →   pol resources device
  Selftest: scripts/resources-selftest.sh (fake curl, fake docker, no network)
USAGE
)"
}

# show RESP 'python snippet over d' — --json prints the body verbatim, else the snippet prints it for a person.
show() { if [ "$JSON" = 1 ]; then printf '%s\n' "$1"; else printf '%s' "$1" | pretty "$2"; fi; }
# call METHOD PATH [BODY] — sets RESP; on a refusal or no answer prints the body for --json and exits with pol_api's code.
call() { local rc=0; RESP=$(pol_api "$@") || rc=$?; [ $rc -eq 0 ] || { [ "$JSON" = 1 ] && printf '%s\n' "$RESP"; exit $rc; }; }

# solve SOLUTION 'input params as JSON' — runs a one-call solution through the generic door; sets RESULT to what it
# returned. Exit 1 with the solution's words when it says no, 2 when no backend answered.
solve() {
    local body rc=0
    body=$(python3 -c 'import json,sys; print(json.dumps({"solutionName": sys.argv[1], "inputParams": json.loads(sys.argv[2])}))' "$1" "$2") || exit 2
    call POST /executeSolutionStepped "$body"
    RESULT=$(printf '%s' "$RESP" | python3 "$SCRIPT_DIR/lib/solution_result.py") || rc=$?
    [ $rc -eq 0 ] || { [ "$JSON" = 1 ] && printf '%s\n' "$RESULT"; exit 1; }
}

TOOL_LINE='
def tool_line(r, where=""):
    if r.get("program_path") and r.get("state", "found") == "found":
        return "  %-16s %-8s %s   %s%s" % (r["tool"], r.get("found_by", ""), r["program_path"], r.get("version") or "version not said", where)
    was = ("   last seen %s at %s" % ((r.get("last_seen_at") or "")[:19], r["program_path"])) if r.get("program_path") else ""
    note = ("   (%s)" % r["notes"]) if r.get("notes") else ""
    return "  %-16s missing%s%s%s" % (r["tool"], was, note, where)
'

NODE_LINE='
def node_line(n):
    if not n.get("hasSpecs"):
        return "  %-12s not observed yet (pol resources device --record %s, run on that device)" % (n["name"], n["name"])
    return "  %-12s %2d CPUs   memory %6.0f of %6.0f MB available   disk %5.0f GB free   %s, %s" % (
        n["name"], n.get("logicalCpus", 0), n.get("availableRamMb", 0), n.get("totalRamMb", 0),
        n.get("freeDiskMb", 0) / 1024.0, n.get("resourceSource", ""), (n.get("resourceObservedAt") or "no time recorded")[:19])
'

cmd="${1:-help}"; [ $# -gt 0 ] && shift
PLAN_PRINT='
def one(x):
    if not x.get("ok"):
        print("  " + x.get("error", "refused")); return
    j, t, f, rt, sb = x["job"], x["time"], x["feasible"], x["rate"], x["substrate"]
    pr = x.get("practical") or {}
    print("  Plan %s%s" % (x["plan"], (": " + x["model_name"]) if x.get("model_name") else ""))
    print("    model     %s params x %s tokens (%g per param) = %g ATU bare, %g ATU with the %gx buffer; %g GB to train" % (j["params"], j["tokens"], j["tokens_per_param"], j["atu_bare"], j["atu_buffered"], j["buffer"], j["memory_to_train_gb"]))
    print("    on        %s %s (%s, %s stack): %s ATU/day, trains up to %s; efficiency %s (%s)" % (sb["kind"], sb["name"], sb.get("backend") or "?", rt["stack"], rt["atu_per_day"] if rt["atu_per_day"] is not None else "?", rt["trains_up_to"], rt["efficiency"], rt["basis"]))
    cl = sb.get("cluster")
    if cl and sb.get("members"):
        print("    cluster   %d members over %g Gb/s (%s), %s: %.0f%% efficient (a step: %gs compute, %gs network)" % (sb["count"], sb["link_gbps"], ", ".join(sb["members"]), cl["strategy"], cl["efficiency"] * 100, cl["compute_s_per_step"], cl["network_s_per_step"]))
    elif cl:
        print("    cluster   %d copies over %g Gb/s, %s: %.0f%% efficient (a step: %gs compute, %gs network); one copy trains up to %s" % (sb["count"], sb["link_gbps"], cl["strategy"], cl["efficiency"] * 100, cl["compute_s_per_step"], cl["network_s_per_step"], cl["one_copy_trains_up_to"]))
    if t.get("buffered_text"):
        print("    time      %s with the buffer (bare minimum %s)" % (t["buffered_text"], t["bare_text"]))
    c = x.get("cost") or {}
    if c.get("usd_buffered") is not None:
        print("    cost      $%.0f with the buffer%s" % (c["usd_buffered"], ("  (" + c["note"] + ")") if c.get("note") else ""))
    FE = {"feasible": "FEASIBLE", "infeasible": "INFEASIBLE (at any time)", "unknown": "UNKNOWN"}
    PR = {"practical": "PRACTICAL", "practical-slow": "PRACTICAL, SLOW", "impractical": "IMPRACTICAL", "over-limit": "OVER A LIMIT", "n/a": "-"}
    print("    TRAIN     %s · %s" % (FE[f["verdict"]], PR[pr.get("verdict", "n/a")]))
    print("              feasible? %s" % f["why"])
    if f.get("could_hold_it"):
        print("              could hold it: %s" % ", ".join(f["could_hold_it"]))
    if pr.get("verdict", "n/a") != "n/a":
        print("              practical? %s" % pr["why"])
    to = x.get("trade_off") or {}
    if to.get("ok"):
        print("    TRADE-OFF %s (%d options on record)" % (to.get("verdict", "-"), to["options"]))
        cp = to.get("cheapest_practical")
        if cp:
            d = cp["costs_more_by_usd"]
            print("              cheapest practical: %s, %s, $%.0f (%s, %g days sooner)" % (cp["option"], cp["time"], cp["usd"], ("$%.0f more" % d) if d > 0 else ("$%.0f less" % -d), cp["saves_days"]))
        cr = to.get("cheapest_rented")
        if cr:
            print("              cheapest rented:    %s, %s, $%.0f (for this one job; nothing kept)" % (cr["option"], cr["time"], cr["usd"]))
        for y in (to.get("frontier_to_own") or to.get("frontier") or [])[:6]:
            print("              frontier  %-30s %-24s $%-9.0f %s%s" % (y["option"], y["time"], y["usd"], y["practical"], ("  weighed $%.0f" % y["weighed_usd"]) if "weighed_usd" in y else ""))
        if to.get("best_weighed"):
            print("              best weighed at $%g a day: %s" % (to["usd_per_day"], to["best_weighed"]))
    ru = x.get("running") or {}
    if ru:
        on = ru.get("on") or {}
        print("    RUN       %s · %s  on %s %s (at least %g tokens/s)" % (FE.get(ru["verdict"], ru["verdict"]), PR.get(ru.get("practical", "n/a"), "-"), on.get("kind", "?"), on.get("name", "?"), ru.get("min_tokens_per_s") or 0))
        print("              " + ru["why"])
    ft = x.get("finetune") or {}
    if ft:
        ff, fp = ft["feasible"], ft["practical"]
        print("    FINE-TUNE %s · %s  (%s: a pretrained %s on %s tokens = %g AFTU bare, %g with the buffer; %g GB; %s%s)" % (FE.get(ff["verdict"], ff["verdict"]), PR.get(fp["verdict"], "-"), ft["method"], ft["base_params"], ft["tokens"], ft["aftu_bare"], ft["aftu_buffered"], ft["memory_gb"], ft["time"]["buffered_text"] or "time unknown", (", $%.0f" % ft["cost"]["usd_buffered"]) if (ft.get("cost") or {}).get("usd_buffered") is not None else ""))
        print("              rate: %s AFTU/day (%s)" % (ft.get("aftu_per_day") if ft.get("aftu_per_day") is not None else "?", ft.get("rate_basis", "")))
        print("              feasible? %s" % ff["why"])
        if ff.get("could_hold_it"):
            print("              could hold it: %s" % ", ".join(ff["could_hold_it"]))
        if fp["verdict"] != "n/a":
            print("              practical? %s" % fp["why"])
    for k2, v in (x.get("limits") or {}).items():
        print("    %s  %s (compute-optimal, buffered; bound by %s)" % ({"largest_in_max_days": "in the deadline", "largest_in_max_usd": "for the money "}[k2], v["params"], v["bound_by"]))
    for n in x.get("notes") or []:
        print("    note      " + n)
'
case "$cmd" in help|-h|--help) usage; exit 0 ;; esac
pol_api_flags "$@" || exit 2; set -- "${ARGS[@]+"${ARGS[@]}"}"

case "$cmd" in
    device)
        record=''
        while [ $# -gt 0 ]; do
            case "$1" in
                --record) [ -n "${2:-}" ] || { log_error "usage: pol resources device --record <node>"; exit 2; }; record=$2; shift 2 ;;
                *) log_error "unknown: pol resources device $1"; exit 2 ;;
            esac
        done
        READING=$(python3 "$SCRIPT_DIR/lib/device_reading.py") || { log_error "this device could not be read"; exit 2; }
        if [ -n "$record" ]; then
            SPECS=$(printf '%s' "$READING" | pretty 'print(json.dumps(d["specs"]))')
            rc=0; RESP=$(pol_api POST "/api/topology/nodes/$(pol_api_enc "$record")/resources" "$SPECS") || rc=$?
            if [ $rc -ne 0 ]; then [ "$JSON" = 1 ] && printf '%s\n' "$RESP"; exit $rc; fi
        fi
        if [ "$JSON" = 1 ]; then printf '%s\n' "$READING"; exit 0; fi
        printf '%s' "$READING" | RECORDED="$record" pretty '
import os
s = d["specs"]; w = d["swap"]
print("  CPUs        %d (%d cores)   in use %s%%   load %s" % (s["logical_cpus"], s["physical_cpus"], s["cpu_pct"], " ".join("%.2f" % x for x in d["load"])))
print("  memory      %.0f MB available of %.0f MB (%s%% in use)" % (s["available_ram_mb"], s["total_ram_mb"], s["ram_pct"]))
print("  swap        %.0f MB used of %.0f MB%s" % (w["used_mb"], w["total_mb"], "   <- nearly full" if w["total_mb"] and w["used_mb"] / w["total_mb"] > 0.9 else ""))
for k in d["disks"]:
    print("  disk        %.0f GB free of %.0f GB   %s (%s)%s" % (k["free_mb"] / 1024.0, k["total_mb"] / 1024.0, k["role"], k["path"], "   <- nearly full" if k["total_mb"] and k["free_mb"] / k["total_mb"] < 0.1 else ""))
rows = d["containers"]
if d.get("containers_note"):
    print("  containers  not read: " + d["containers_note"])
else:
    print("  containers  %d running, %.0f MB together" % (len(rows), sum(r["memory_mb"] for r in rows)))
    for r in rows:
        cap = ("cap %.0f MB" % r["limit_mb"]) if r["limit_mb"] and r["limit_mb"] < s["total_ram_mb"] * 0.95 else "no cap"
        print("    %7.0f MB  %-11s %s" % (r["memory_mb"], cap, r["name"]))
if os.environ.get("RECORDED"):
    print("  [ OK ] recorded on the node row " + os.environ["RECORDED"] + " (memory, disk and CPUs; not swap or containers)")
' ;;
    nodes)
        call GET /api/topology/resources
        show "$RESP" "$NODE_LINE"'
for n in d.get("nodes", []):
    print(node_line(n))
' ;;
    node)
        [ -n "${1:-}" ] || { log_error "usage: pol resources node <node>"; exit 2; }
        call GET "/api/topology/nodes/$(pol_api_enc "$1")/resources"
        show "$RESP" "$NODE_LINE"'
print(node_line(d["node"]))
' ;;
    refresh)
        [ -n "${1:-}" ] || { log_error "usage: pol resources refresh <node>"; exit 2; }
        call POST "/api/topology/nodes/$(pol_api_enc "$1")/refresh-resources"
        show "$RESP" '
s = d.get("specs", {})
print("  [ OK ] %s observed (%s): memory %.0f MB available of %.0f MB" % (d.get("node"), d.get("source"), s.get("available_ram_mb", 0), s.get("total_ram_mb", 0)))
' ;;
    profiles)
        if [ -n "${1:-}" ]; then
            call GET "/api/modules/$(pol_api_enc "$1")/resource-profile"
            show "$RESP" 'print(json.dumps(d, indent=2)[:4000])'
        else
            call GET /api/resources/profiles
            show "$RESP" '
for p in d.get("profiles", []):
    f = p.get("floor", {}); i = p.get("install", {})
    print("  %-26s %-7s memory %6.0f MB   disk %6.0f MB   image %6.0f MB   %s" % (
        p.get("subjectName", ""), p.get("subjectKind", ""), f.get("minRamMb", 0), f.get("minDiskMb", 0), i.get("imageMb", 0), p.get("fidelity", "")))
'
        fi ;;
    measure)
        [ -n "${1:-}" ] || { log_error "usage: pol resources measure <subject> [--url U]"; exit 2; }
        subject=$1; shift; url=''
        while [ $# -gt 0 ]; do
            case "$1" in
                --url) [ -n "${2:-}" ] || { log_error "--url needs a URL"; exit 2; }; url=$2; shift 2 ;;
                *) log_error "unknown: pol resources measure … $1"; exit 2 ;;
            esac
        done
        BODY=$(python3 -c 'import json,sys; print(json.dumps({k: v for k, v in (("subject", sys.argv[1]), ("url", sys.argv[2])) if v}))' "$subject" "$url")
        call POST /api/resources/measure "$BODY"
        show "$RESP" '
print("  [ OK ] measured: " + json.dumps({k: v for k, v in d.items() if k not in ("ok", "profile", "unmeasured")})[:600])
for u in d.get("unmeasured", []):
    print("         not measured: " + u)
' ;;
    fit)
        [ -n "${1:-}" ] && [ -n "${2:-}" ] || { log_error "usage: pol resources fit <node> <module>[,<module>…]"; exit 2; }
        call GET "/api/topology/fit?node=$(pol_api_enc "$1")&modules=$(pol_api_enc "$2")"
        show "$RESP" '
t = d.get("totals", {}); h = d.get("headroom", {})
print("  fit on %s: %s   (the tightest resource: %s)" % (d.get("node"), d.get("feasible"), d.get("limitingResource")))
print("  needs   memory %.0f MB   disk %.0f MB   threads %s" % (t.get("minRamMb", 0), t.get("pullDiskMb", 0), t.get("minThreads", 0)))
print("  has     memory %.0f MB   disk %.0f MB   threads %s" % (h.get("availableRamMb", 0), h.get("freeDiskMb", 0), h.get("freeThreads", 0)))
for m in d.get("perModule", []):
    print("    %-22s memory %6.0f MB   disk %6.0f MB   %s" % (m.get("module"), m.get("minRamMb", 0), m.get("minDiskMb", 0), m.get("fidelity", "")))
if d.get("unprofiled"):
    print("  NOT counted, no cost row yet: " + ", ".join(d["unprofiled"]))
'
        [ "$(printf '%s' "$RESP" | pretty 'print(d.get("feasible"))')" = no ] && exit 1 ;;
    tools)
        record=''; module=''; recorded=0; rnode=''; reader=()
        while [ $# -gt 0 ]; do
            case "$1" in
                --record) [ -n "${2:-}" ] || { log_error "usage: pol resources tools --record <node>"; exit 2; }; record=$2; shift 2 ;;
                --module) [ -n "${2:-}" ] || { log_error "--module needs a module id"; exit 2; }; module=$2; shift 2 ;;
                --path) [ -n "${2:-}" ] || { log_error "--path needs <tool>=<program>"; exit 2; }; reader+=(--path "$2"); shift 2 ;;
                --no-version) reader+=(--no-version); shift ;;
                --recorded) recorded=1; shift; case "${1:-}" in ''|--*) ;; *) rnode=$1; shift ;; esac ;;
                *) log_error "unknown: pol resources tools $1"; exit 2 ;;
            esac
        done
        if [ "$recorded" = 1 ]; then
            [ -z "$record$module" ] && [ ${#reader[@]} -eq 0 ] || { log_error "--recorded only reads the rows: it takes a node and nothing else"; exit 2; }
            solve resources-run-tools-list "$(python3 -c 'import json,sys; print(json.dumps({"node": sys.argv[1]}))' "$rnode")"
            show "$RESULT" "$TOOL_LINE"'
for r in d.get("rows", []):
    print(tool_line(r, "   on %s, looked %s" % (r.get("node_name"), (r.get("checked_at") or "")[:19])))
if not d.get("rows"):
    print("  no reading yet%s (pol resources tools --record <node>, run on that device)" % ((" for " + d["node"]) if d.get("node") else ""))
'
            exit 0
        fi
        solve resources-run-tools-wanted "$(python3 -c 'import json,sys; print(json.dumps({"module": sys.argv[1]}))' "$module")"
        WANTED=$RESULT
        READING=$(printf '%s' "$WANTED" | python3 "$SCRIPT_DIR/lib/tool_reading.py" "${reader[@]+"${reader[@]}"}") || exit 2
        if [ -n "$record" ]; then
            solve resources-run-tools-record "$(printf '%s' "$READING" | NODE="$record" pretty 'import os; print(json.dumps({"node": os.environ["NODE"], "readings": d["readings"], "observed_at": d["observed_at"]}))')"
        fi
        if [ "$JSON" = 1 ]; then printf '%s\n' "$READING"; exit 0; fi
        printf '%s' "$READING" | RECORDED="$record" WANTED="$WANTED" pretty "$TOOL_LINE"'
import os
wanted = {w["tool"]: w for w in json.loads(os.environ["WANTED"]).get("tools", [])}
for r in d["readings"]:
    print(tool_line(r, "   for " + ", ".join(wanted.get(r["tool"], {}).get("modules", []))))
found = sum(1 for r in d["readings"] if r["program_path"])
print("  %d of %d here" % (found, len(d["readings"])))
for c in json.loads(os.environ["WANTED"]).get("conflicts", []):
    print("  NOT looked for: %s is named with different programs (%s)" % (c["tool"], ", ".join(c["probes"])))
if os.environ.get("RECORDED"):
    print("  [ OK ] recorded as NodeInstalledTool rows for the node " + os.environ["RECORDED"])
' ;;
    accelerators|gpus)
        table="${POLARI_TORCH_BACKENDS:-$SCRIPT_DIR/../../polari-rf-node/polari-torch-tools/backends.json}"; acc=()
        while [ $# -gt 0 ]; do
            case "$1" in
                --table) [ -n "${2:-}" ] || { log_error "--table needs a file"; exit 2; }; table=$2; shift 2 ;;
                --root) [ -n "${2:-}" ] || { log_error "--root needs a directory"; exit 2; }; acc+=(--root "$2"); shift 2 ;;
                --no-programs) acc+=(--no-programs); shift ;;
                *) log_error "unknown: pol resources accelerators $1"; exit 2 ;;
            esac
        done
        [ -f "$table" ] || { log_error "no backend table at $table (polari-torch-tools/backends.json; --table or POLARI_TORCH_BACKENDS)"; exit 2; }
        READING=$(python3 "$SCRIPT_DIR/lib/accelerator_reading.py" --table "$table" "${acc[@]+"${acc[@]}"}") || exit 2
        if [ "$JSON" = 1 ]; then printf '%s\n' "$READING"; exit 0; fi
        printf '%s' "$READING" | pretty '
gpus = d["gpus"]
print("  GPUs: " + ("none" if not gpus else ""))
for g in gpus:
    extra = ", ".join("%s %s" % (k, g[k]) for k in ("family", "computeCapability", "gfxTarget", "memoryMb", "name") if g.get(k))
    print("    %s  %s %s  driver %s%s" % (g["pci"], g["vendor"], g["deviceId"], g["driver"] or "(none)", ("  (" + extra + ")") if extra else ""))
print("  PyTorch %s backends, in the order they are preferred:" % d["torch"])
for b in d["backends"]:
    mark = {"ready": "[ READY ]", "host-setup": "[ SETUP ]", "unsupported": "[  no   ]"}[b["verdict"]]
    print("    %s %-6s %s%s" % (mark, b["id"], b["title"], "" if b["ruleVerified"] else "  (rule not yet confirmed by a build)"))
    for r in b["reasons"]:
        print("              " + r)
    if b.get("hostSetup"):
        print("              host needs: " + b["hostSetup"])
r = next(b for b in d["backends"] if b["id"] == d["recommended"])
print("  Recommended: %s" % d["recommended"])
print("    build: " + r["build"])
print("    run:   docker run --rm -p 9820:9820 %s%s" % ((" ".join(r["run"]) + " ") if r["run"] else "", d["image"]))
' ;;
    compute)
        table="${POLARI_TORCH_BACKENDS:-$SCRIPT_DIR/../../polari-rf-node/polari-torch-tools/backends.json}"; record=''; rd=()
        recorded=0; rnode=''
        while [ $# -gt 0 ]; do
            case "$1" in
                --record) [ -n "${2:-}" ] || { log_error "usage: pol resources compute --record <node>"; exit 2; }; record=$2; shift 2 ;;
                --recorded) recorded=1; shift; case "${1:-}" in ''|--*) ;; *) rnode=$1; shift ;; esac ;;
                --table) [ -n "${2:-}" ] || { log_error "--table needs a file"; exit 2; }; table=$2; shift 2 ;;
                --no-bench|--no-programs) rd+=("$1"); shift ;;
                *) log_error "unknown: pol resources compute $1"; exit 2 ;;
            esac
        done
        if [ "$recorded" = 1 ]; then
            solve resources-run-compute-list "$(python3 -c 'import json,sys; print(json.dumps({"node": sys.argv[1]}))' "$rnode")"
            show "$RESULT" '
for r in d.get("rows", []):
    print("  %-12s %6.1f GFLOP/s %5.1f GB/s  %6d MB free  %5d Mbit/s  torch %-6s%s  (%s)" % (r["node_name"], r["cpu_gflops"], r.get("mem_gbps") or 0, r["ram_available_mb"], r["nic_mbps"], r["torch_backend"], "  BUSY" if r["busy"] else "", (r["observed_at"] or "")[:16]))
if not d.get("rows"):
    print("  no reading yet (pol resources compute --record <node>, run on that device)")
'
            exit 0
        fi
        [ -f "$table" ] || { log_error "no backend table at $table (--table or POLARI_TORCH_BACKENDS)"; exit 2; }
        READING=$(python3 "$SCRIPT_DIR/lib/compute_reading.py" --table "$table" "${rd[@]+"${rd[@]}"}") || exit 2
        if [ -n "$record" ]; then
            solve resources-run-compute-record "$(printf '%s' "$READING" | NODE="$record" pretty 'import os; print(json.dumps({"node": os.environ["NODE"], "reading": d}))')"
        fi
        if [ "$JSON" = 1 ]; then printf '%s\n' "$READING"; exit 0; fi
        printf '%s' "$READING" | RECORDED="$record" pretty '
import os
print("  CPU   %s, %d cores (%s)" % (d["cpu_model"], d["cpu_cores"], d["cpu_flags"] or "no AVX2"))
print("        %.1f GFLOP/s fp32: %s" % (d["cpu_gflops"], d["cpu_gflops_how"]))
print("        %.1f GB/s memory bandwidth (one-thread copy, a floor; running a model is bound by it)" % d.get("mem_gbps", 0))
busy = d["load_avg"] > d["cpu_cores"] / 2.0
print("        load %.2f%s" % (d["load_avg"], "  BUSY: this is what was free, measure again when idle" if busy else ""))
print("  RAM   %d MB available of %d" % (d["ram_available_mb"], d["ram_total_mb"]))
print("  NET   %s" % (("%d Mbit/s wired" % d["nic_mbps"]) if d["nic_mbps"] else "no wired link up"))
for a in d["accelerators"]:
    print("  GPU   %s %s %s: %s%s" % (a["pci"], a["vendor"], a["deviceId"], a["verdict"], (" (" + a["backend"] + ")") if a["backend"] else ""))
print("  PyTorch backend: %s" % d["torch_backend"])
if os.environ.get("RECORDED"):
    print("  [ OK ] recorded as the NodeComputeReading of " + os.environ["RECORDED"])
' ;;
    ai-capacity|ai)
        params='{}'
        while [ $# -gt 0 ]; do
            case "$1" in
                --days|--mfu|--headroom|--sync-every|--step-tokens|--link-efficiency|--quant|--min-tokens-per-s|--prompt-tokens|--hop-latency-ms)
                    [ -n "${2:-}" ] || { log_error "$1 needs a value"; exit 2; }
                    params=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); d[sys.argv[2].lstrip("-").replace("-","_")]=sys.argv[3]; print(json.dumps(d))' "$params" "$1" "$2"); shift 2 ;;
                *) log_error "unknown: pol resources ai-capacity $1"; exit 2 ;;
            esac
        done
        solve resources-run-ai-capacity "$params"
        show "$RESULT" '
if not d.get("ok"):
    print("  " + d.get("error", "refused")); raise SystemExit
k = d["knobs"]
size = lambda v: ("%.3gM" % (v / 1e6)) if v < 1e9 else ("%.3gB" % (v / 1e9))
print("  %d devices read. Training and running a model are different capabilities, each alone and clustered." % d["devices"])
t = d["training"]; c = t["core_ai_maximum"]; cl = t["cluster_equivalent"]
print()
print("  TRAINING  (budget %g days · mfu %g · memory headroom %g)" % (k["days"], k["mfu"], k["headroom"]))
print("    core AI maximum, %s alone: %s params compute-optimally (bound by %s), %s at %.1f effective GFLOP/s" % (c["node"], c["train_params_text"], c["bound_by"], c["target"], c["effective_gflops"]))
print("      memory alone would hold %s to train, %s to fine-tune with QLoRA" % (size(c["train_params_memory"]), size(c["finetune_qlora_params"])))
print("    cluster equivalent: %s params, %sx the core (%s)" % (cl["train_params_text"], cl["gain_over_core"], cl["best"]))
for key in ("replicated", "sharded"):
    s = cl[key]
    if not s.get("possible"):
        print("      %-24s not possible: %s" % (key, s.get("why", ""))); continue
    print("      %-24s %s with %s; %.0f%% efficient (step %.2fs compute + %.2fs network); %sx the best device" % (
        s["strategy"], s["train_params_text"], ", ".join(s.get("members", [])), 100 * s.get("efficiency", 0), s.get("step_compute_s", 0), s.get("step_comm_s", 0), s.get("equivalent_of_best_single")))
    ttxt = s.get("largest_that_fits_time_text")
    if not ttxt and s.get("largest_that_fits_days") is not None:
        dd = s["largest_that_fits_days"]
        ttxt = ("%.3g h" % (dd * 24)) if dd <= 1 else ("%.3g days" % dd) if dd <= 7 else ("%.3g weeks" % (dd / 7)) if dd <= 35 else ("%.3g months continuous" % (dd * 24 / 730))
    print("      %-24s largest that fits: %s (%s), %s to train it" % ("", s["largest_that_fits_text"], ", ".join(s["largest_that_fits_members"]), ttxt))
r = d["inference"]; c = r["core_ai_maximum"]; cl = r["cluster_equivalent"]
print()
print("  RUNNING A MODEL  (%s · at least %g tokens/s · %d-token prompts)" % (k["quant"], k["min_tokens_per_s"], k["prompt_tokens"]))
print("    core AI maximum, %s alone: %s params at %.1f tokens/s (bound by %s, %.1f GB/s), first token after %ss" % (
    c["node"], c["run_params_text"], c["tokens_per_s_at_that_size"], c["bound_by"], c["bandwidth_gbps"], c["first_token_s"]))
print("      fits in memory: " + " · ".join("%s %s (%.1f tok/s)" % (q, v["fits_text"], v["tokens_per_s_at_fit"]) for q, v in c["per_quant"].items()))
print("    cluster equivalent: the largest model is %s (%s); the most throughput is %s" % (cl["largest_model"], cl["largest_model_params_text"], cl["most_throughput"]))
s = cl["replicas"]
if s.get("possible"):
    print("      replicas                 %s on %s: %.1f tokens/s in all, %d streams at the floor; %sx the best device" % (s["run_params_text"], ", ".join(s["members"]), s["total_tokens_per_s"], s["streams_at_min_speed"], s["equivalent_of_best_single"]))
else:
    print("      replicas                 not possible: " + s.get("why", ""))
s = cl["pipeline"]
if s.get("possible"):
    print("      pipeline                 " + (("%s over %s at %.1f tokens/s (%sx the core)" % (s["run_params_text"], ", ".join(s["stages"]), s["tokens_per_s"], s["gain_over_core"])) if s.get("run_params") else s.get("why", "")))
    if s.get("largest_that_fits_params"):
        print("                               largest that fits: %s over %s, at %.1f tokens/s" % (s["largest_that_fits_text"], ", ".join(s["largest_that_fits_stages"]), s["largest_that_fits_tokens_per_s"]))
else:
    print("      pipeline                 not possible: " + s.get("why", ""))
s = cl["tensor_parallel"]
if s.get("possible"):
    print("      tensor parallel          %s; at the core size %.1f tokens/s (weights %.3fs + network %.3fs per token)%s" % (
        ("%s at %.1f tokens/s" % (s["run_params_text"], s["tokens_per_s"])) if s.get("run_params") else s.get("why", ""),
        s["at_core_size_tokens_per_s"] or 0, s["at_core_size_weights_s"], s["at_core_size_network_s"], "" if s["recommended"] else "  NOT RECOMMENDED: the network costs more than the weights"))
else:
    print("      tensor parallel          not possible: " + s.get("why", ""))
print()
print("  per device:")
runs = {x["node"]: x for x in r["per_device"]}
for x in t["per_device"]:
    y = runs.get(x["node"], {})
    print("    %-12s %-6s %7.1f GFLOP/s %5.1f GB/s   trains %-7s runs %-7s%s" % (x["node"], x["target"], x["effective_gflops"], y.get("bandwidth_gbps", 0), x["train_params_text"], y.get("run_params_text", "?"), "  [" + "; ".join(x["notes"]) + "]" if x["notes"] else ""))
print("  " + d["basis"])
' ;;
    offers)
        [ $# -eq 0 ] || { log_error "pol resources offers takes no arguments (add or change an offer as a ComputeOffer row)"; exit 2; }
        solve resources-run-compute-offers '{}'
        show "$RESULT" '
for o in d.get("offers", []):
    spec = " · ".join(x for x in ("%s GB" % o["memory_gb"] if o.get("memory_gb") else "", "%s GB/s" % o["mem_gbps"] if o.get("mem_gbps") else "", "%s TFLOP/s" % o["tflops_bf16"] if o.get("tflops_bf16") else "no TFLOP/s stated", "%s W" % o["power_w"] if o.get("power_w") else "") if x)
    unit = {"rent_hourly": "/GPU-hour" + (" prepaid" if o.get("prepaid") else " METERED"), "rent_monthly": "/month" + (" + %s setup" % o["setup_fee"] if o.get("setup_fee") else ""), "buy": "" + (" + a host (%s)" % (o.get("host_note") or "unpriced") if o.get("needs_host") else "") + ("  [fits a small-form-factor box]" if o.get("fits_sff") else "")}.get(o["kind"], "")
    print("  %-28s %-12s %s %s%s  %s" % (o["name"], o["kind"], o["currency"], o["price"], unit, o.get("gpu_name") or ""))
    print("  %-28s %s" % ("", spec))
    print("  %-28s read %s from %s%s" % ("", o.get("read_on"), o.get("source"), "" if o.get("verified") else "  (NOT VERIFIED: derived or remembered)"))
print("  %d offers" % d.get("count", 0))
' ;;
    compare)
        params='{}'
        while [ $# -gt 0 ]; do
            case "$1" in
                --months|--hours-per-month|--train-params|--train-tokens|--atu|--work-pflop|--need-memory-gb|--kwh-price|--usd-per-eur|--resale-fraction|--headroom|--stack|--train-days)
                    [ -n "${2:-}" ] || { log_error "$1 needs a value"; exit 2; }
                    params=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); d[sys.argv[2].lstrip("-").replace("-","_")]=sys.argv[3]; print(json.dumps(d))' "$params" "$1" "$2"); shift 2 ;;
                *) log_error "unknown: pol resources compare $1"; exit 2 ;;
            esac
        done
        solve resources-run-compute-compare "$params"
        show "$RESULT" '
if not d.get("ok"):
    print("  " + d.get("error", "refused")); raise SystemExit
k, u = d["knobs"], d["units"]
print("  Units (%s): %s" % (u["version"], u["atu"]))
print("  %s" % u["aftu"])
print("  %s" % u["aiu"])
j = d.get("job")
need = ("%g busy hours a month" % k["hours_per_month"]) if k["hours_per_month"] is not None else ("a training job of %g ATU%s" % (j["atu"], (" (%s params x %s tokens)" % (j["params"], j["tokens"])) if j.get("params") else ""))
print("  Need: %s over %g months%s · stack %s · electricity $%g/kWh · EUR at %g USD" % (need, k["months"], (", %g GB of GPU memory" % k["need_memory_gb"]) if k["need_memory_gb"] else "", k["stack"], k["kwh_price"], k["usd_per_eur"]))
isle = d.get("isle_now")
if isle:
    print("  The isle now: %s ATU/day, %s AIU/hour in all%s" % (isle["atu_per_day_all"], isle["aiu_per_hour_all"], ("; this job on every device at once: %s at best" % isle["job_time_text_all"]) if isle.get("job_time_text_all") else ""))
    for x in isle["devices"]:
        job = (" · this job: %s" % x["job_time_text"] + ("" if x.get("job_fits", True) else " (but too large to train here)")) if x.get("job_time_text") else ""
        print("    %-14s %s ATU/day · %s AIU/h · trains up to %s · runs up to %s%s%s" % (x["node"], x["atu_per_day"], x["aiu_per_hour"], x["trains_up_to"], x["runs_up_to"], job, " (busy)" if x["busy"] else ""))
print()
for o in d["offers"]:
    mark = "[ MEETS ]" if o["meets"] else "[  no   ]"
    total = ("$%.0f (%s/month)" % (o["total_usd"], "$%.0f" % o["per_month_usd"])) if o.get("total_usd") is not None else "-"
    per = " · ".join(x for x in (("$%.2f/ATU" % o["usd_per_atu"]) if o.get("usd_per_atu") else "", ("$%.2f/AFTU" % o["usd_per_aftu"]) if o.get("usd_per_aftu") else "", ("$%.3f/AIU" % o["usd_per_aiu"]) if o.get("usd_per_aiu") else "") if x)
    print("  %s %-28s %-5s %-20s %-26s %s%s" % (mark, o["name"], o.get("backend") or "?", total, per, "" if o["budget_fit"] else "OUTSIDE THE BUDGET RULE ", "(%s)" % (o.get("time_text") or "%.0f h" % o["hours"]) if o.get("hours") is not None else ""))
    a = o["adds"]
    print("            %s ATU/day · %s AFTU/day · %s AIU/h · trains up to %s · fine-tunes up to %s · runs up to %s · in %g days trains %s (%s-bound)" % (a["atu_per_day"] if a["atu_per_day"] is not None else "?", a.get("aftu_per_day") if a.get("aftu_per_day") is not None else "?", a["aiu_per_hour"] if a["aiu_per_hour"] is not None else "?", a["trains_up_to"], a.get("finetunes_up_to", "?"), a["runs_up_to"], k["train_days"], a["optimal_model_in_train_days"] or "?", a["optimal_bound_by"] or "rate unknown"))
    print("            efficiency %s (%s)" % (a["efficiency"], a["basis"]))
    if o.get("why"):
        print("            " + o["why"].strip())
    for b in o.get("break_even", []):
        if b.get("buy_pays_off_at_hours_per_month") is not None:
            print("            buying beats %s above %.0f h/month%s" % (b["against"], b["buy_pays_off_at_hours_per_month"], (" (" + b["note"] + ")") if b["note"] else ""))
        elif b.get("buy_pays_off_after_months") is not None:
            print("            buying beats %s after %.1f months" % (b["against"], b["buy_pays_off_after_months"]))
        elif b.get("buy_pays_off_after_jobs") is not None:
            print("            buying beats %s after %.0f such jobs" % (b["against"], b["buy_pays_off_after_jobs"]))
        else:
            print("            vs %s: %s" % (b["against"], b["note"]))
    if not o["verified"]:
        print("            (a figure on this offer is derived or remembered: confirm before buying)")
print()
print("  Cheapest that meets the need: %s; within the fixed-budget rule: %s" % (d["cheapest"] or "none", d["cheapest_within_budget_rule"] or "none"))
print("  Cheapest per ATU (training): %s · per AFTU (fine-tuning): %s · per AIU (running): %s" % (d["cheapest_per_atu"] or "none", d.get("cheapest_per_aftu") or "none", d["cheapest_per_aiu"] or "none"))
if d.get("caution"):
    print("  CAUTION: " + d["caution"])
print("  " + d["basis"])
' ;;
    train-plan|plan)
        params='{}'; sol=resources-run-training-plan; save=''
        if [ $# -gt 0 ] && [ "${1#--}" = "$1" ]; then
            params=$(python3 -c 'import json,sys; print(json.dumps({"plan": sys.argv[1]}))' "$1"); shift
        fi
        while [ $# -gt 0 ]; do
            case "$1" in
                --params|--tokens|--tokens-per-param|--stack|--buffer|--headroom|--max-days|--max-usd|--practical-days|--min-tokens-per-s|--finetune-tokens|--kwh-price|--usd-per-eur|--model-name|--count|--link-gbps|--step-tokens|--micro-tokens|--sync-every|--link-efficiency|--slow-factor|--usd-per-day)
                    [ -n "${2:-}" ] || { log_error "$1 needs a value"; exit 2; }
                    params=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); d[sys.argv[2].lstrip("-").replace("-","_")]=sys.argv[3]; print(json.dumps(d))' "$params" "$1" "$2"); shift 2 ;;
                --on|--run-on)
                    [ -n "${2:-}" ] || { log_error "$1 needs offer:<name> | node:<name> | isle"; exit 2; }
                    params=$(python3 -c '
import json,sys
d=json.loads(sys.argv[1]); v=sys.argv[2]; pre = "run_" if sys.argv[3] == "--run-on" else ""
if v == "isle": d[pre+"substrate_kind"], d[pre+"substrate"] = "isle", ""
elif ":" in v and v.split(":",1)[0] in ("offer","node","benchmark","cluster"): d[pre+"substrate_kind"], d[pre+"substrate"] = v.split(":",1)
else: sys.exit("%s takes offer:<name>, node:<name>, benchmark:<node>[:accelerator|:cpu], cluster:<members> or isle" % sys.argv[3])
print(json.dumps(d))' "$params" "$2" "$1") || exit 2; shift 2 ;;
                --save)
                    [ -n "${2:-}" ] || { log_error "--save needs a plan name"; exit 2; }
                    save="$2"; shift 2 ;;
                *) log_error "unknown: pol resources train-plan $1"; exit 2 ;;
            esac
        done
        if [ -n "$save" ]; then
            sol=resources-run-training-plan-record
            params=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); d.pop("plan", None); d["name"]=sys.argv[2]; print(json.dumps(d))' "$params" "$save")
        fi
        solve "$sol" "$params"
        show "$RESULT" "$PLAN_PRINT"'
one(d)
if d.get("saved"):
    print("  saved as TrainingPlan %s" % d["saved"])
' ;;
    rungs|ladder)
        params='{}'
        while [ $# -gt 0 ]; do
            case "$1" in
                --rungs|--models|--headroom|--tflops|--gbps|--backend|--stack|--buffer|--practical-days|--finetune-tokens|--min-tokens-per-s|--count|--link-gbps|--step-tokens|--micro-tokens|--sync-every)
                    [ -n "${2:-}" ] || { log_error "$1 needs a value"; exit 2; }
                    params=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); d[sys.argv[2].lstrip("-").replace("-","_")]=sys.argv[3]; print(json.dumps(d))' "$params" "$1" "$2"); shift 2 ;;
                *) log_error "unknown: pol resources rungs $1"; exit 2 ;;
            esac
        done
        solve resources-run-memory-rungs "$params"
        show "$RESULT" '
if not d.get("ok"):
    print("  " + d.get("error", "refused")); raise SystemExit
k = d["knobs"]
speed = ("at %g TFLOP/s, %g GB/s (%s, %s)" % (k["tflops"], k["gbps"], k["backend"], k["stack"])) if k["tflops"] or k["gbps"] else "memory only: practical needs a speed (--tflops / --gbps) or a card on record"
print("  THE MEMORY LADDER  (headroom %g · %s%s)" % (k["headroom"], speed, (" · each rung %d cards over %g Gb/s" % (k["count"], k["link_gbps"])) if k.get("count", 1) > 1 else ""))
print("  per model: T = train from scratch, F = fine-tune (QLoRA), R = run;  P practical · Y feasible · i impractical · - infeasible")
print()
sym = lambda c: "-" if c["feasible"] == "infeasible" else ("P" if c["practical"] == "practical" else ("i" if c["practical"] == "impractical" else "Y"))
for g in d["rungs"]:
    print("  %3g GB%s   trains up to %-6s fine-tunes up to %-6s runs up to %s (int4), %s (bf16)" % (g["memory_gb"], (" x%d" % g["count"]) if g.get("count", 1) > 1 else "", g["trains_up_to"], g["finetunes_up_to"], g["runs_up_to_int4"], g["runs_up_to_bf16"]))
    print("           " + "  ".join("%s %s%s%s" % (c["params"], sym(c["train"]), sym(c["finetune"]), sym(c["run"])) for c in g["models"]))
    for c in g["cards_on_record"]:
        pu = c["practical_up_to"]
        print("           card %-28s %-5s practical: train %-5s fine-tune %-5s run %s%s" % (c["name"], c.get("backend") or "?", pu["train"] or "none", pu["finetune"] or "none", pu["run"] or "none", "" if c["verified"] else "  (a figure unverified)"))
    ch = g.get("cheapest_added")
    if ch:
        print("           cheapest added: %s, $%.0f (the card, plus its host when it needs one)" % (ch["name"], ch["usd"]))
    print()
print("  " + d["basis"])
' ;;
    benchmark|bench)
        url="${POL_TORCH_ENGINES_URL:-http://localhost:9820}"; bparams='{}'; record=''; recorded=0; rnode=''
        while [ $# -gt 0 ]; do
            case "$1" in
                --url) [ -n "${2:-}" ] || { log_error "--url needs the worker's address"; exit 2; }; url="${2%/}"; shift 2 ;;
                --seconds|--size|--device)
                    [ -n "${2:-}" ] || { log_error "$1 needs a value"; exit 2; }
                    bparams=$(python3 -c 'import json,sys; d=json.loads(sys.argv[1]); d[sys.argv[2].lstrip("-")]=sys.argv[3]; print(json.dumps(d))' "$bparams" "$1" "$2"); shift 2 ;;
                --record) [ -n "${2:-}" ] || { log_error "usage: pol resources benchmark --record <node>"; exit 2; }; record=$2; shift 2 ;;
                --recorded) recorded=1; shift; if [ $# -gt 0 ] && [ "${1#--}" = "$1" ]; then rnode=$1; shift; fi ;;
                *) log_error "unknown: pol resources benchmark $1"; exit 2 ;;
            esac
        done
        if [ "$recorded" = 1 ]; then
            solve resources-run-benchmark-list "$(python3 -c 'import json,sys; print(json.dumps({"node": sys.argv[1]}))' "$rnode")"
            show "$RESULT" '
for b in d.get("rows", []):
    print("  %-26s %-24s %-8s torch %-14s matmul %6g TF  decode %6g GB/s  %g ATU/h  %g AFTU/h  %g AIU/h  %s" % (b["name"], (b.get("device_name") or "")[:24], b.get("backend") or "?", b.get("torch_version") or "?", b["matmul_tflops"], b["decode_gbps"], b["atu_per_hour"], b["aftu_per_hour"], b["aiu_per_hour"], (b.get("observed_at") or "")[:19]))
print("  %d benchmarks" % d.get("count", 0))
'
            exit 0
        fi
        secs=$(python3 -c 'import json,sys; print(int(float(json.loads(sys.argv[1]).get("seconds", 20))) + 120)' "$bparams" 2>/dev/null) || { log_error "--seconds is not a number"; exit 2; }
        out="$(mktemp)"; trap 'rm -f "$out"' EXIT
        code=$(printf '%s' "$bparams" | curl -s --max-time "$secs" -o "$out" -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data-binary @- "$url/benchmark") || {
            log_error "no torch-engines worker answered at $url (start one: docker compose -p torch-engines -f docker-compose.torch-engines.yml up -d, or --url)"; exit 2; }
        BRES=$(cat "$out")
        if [ "$code" != 200 ]; then
            [ "$JSON" = 1 ] && printf '%s\n' "$BRES"
            printf '%s' "$BRES" | python3 -c 'import json,sys
try: print("  refused (%s): %s" % (sys.argv[1], json.load(sys.stdin).get("error")))
except Exception: print("  refused (%s)" % sys.argv[1])' "$code"
            exit 1
        fi
        show "$BRES" '
a = d.get("accelerator") or {}
tv = d.get("torch") or {}
print("  BENCHMARK  on %s%s  (%s, torch %s %s, %s run, %gs)" % (d["device"], (" - " + a.get("name", "")) if a else "", d["dtype"], tv.get("version", "?"), tv.get("backend", "?"), d.get("size"), d.get("elapsed_s", 0)))
if d.get("memory_gb"):
    print("    memory    %g GB" % d["memory_gb"])
print("    matmul    %g TFLOP/s  (n %d)" % (d["matmul"]["tflops"], d["matmul"]["n"]))
print("    copy      %g GB/s" % d["copy"]["gbps"])
print("    decode    %g GB/s  ->  %g AIU an hour" % (d["decode"]["gbps"], d["decode"]["aiu_per_hour"]))
t, f = d["train"], d["finetune"]
print("    train     %g tokens/s on a %d-param MLP: %g TFLOP/s achieved (%g of the matmul)  ->  %g ATU an hour" % (t["tokens_per_s"], t["params"], t["achieved_tflops"], t.get("efficiency_vs_matmul") or 0, t["atu_per_hour"]))
print("    fine-tune %g tokens/s, frozen base  ->  %g AFTU an hour (%g AFTU per ATU; the prior says 1.5)" % (f["tokens_per_s"], f["aftu_per_hour"], f.get("aftu_per_atu") or 0))
for n in d.get("notes") or []:
    print("    note      " + n)
'
        if [ -n "$record" ]; then
            solve resources-run-benchmark-record "$(python3 -c 'import json,sys; print(json.dumps({"node": sys.argv[1], "result": sys.argv[2]}))' "$record" "$BRES")"
            show "$RESULT" 'print("  recorded as AcceleratorBenchmark %s  (pol resources train-plan --on benchmark:%s ...)" % (d["row"]["name"], d["node"]))'
        fi ;;
    train-plans|plans)
        [ $# -eq 0 ] || { log_error "pol resources train-plans takes no arguments"; exit 2; }
        solve resources-run-training-plans '{}'
        show "$RESULT" "$PLAN_PRINT"'
for x in d.get("plans", []):
    one(x); print()
print("  %d plans" % d.get("count", 0))
' ;;
    *) log_error "unknown verb: pol resources $cmd"; usage; exit 2 ;;
esac
exit 0
