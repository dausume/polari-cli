#!/bin/bash
# resources.sh — `pol resources`: what a device has free, and what Polari's resource rows say (iwd arc).
# No ledger of its own: `device` reads this machine; every other verb is a door the resources module already
# has (PolariNodeMachine specs, ModuleResourceProfile rows, the fit verdict). Never root, never a placement.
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

  Adding pieces one at a time:  pol resources device   → add ONE piece →   pol resources device
  Selftest: scripts/resources-selftest.sh (fake curl, fake docker, no network)
USAGE
)"
}

# show RESP 'python snippet over d' — --json prints the body verbatim, else the snippet prints it for a person.
show() { if [ "$JSON" = 1 ]; then printf '%s\n' "$1"; else printf '%s' "$1" | pretty "$2"; fi; }
# call METHOD PATH [BODY] — sets RESP; on a refusal or no answer prints the body for --json and exits with pol_api's code.
call() { local rc=0; RESP=$(pol_api "$@") || rc=$?; [ $rc -eq 0 ] || { [ "$JSON" = 1 ] && printf '%s\n' "$RESP"; exit $rc; }; }

NODE_LINE='
def node_line(n):
    if not n.get("hasSpecs"):
        return "  %-12s not observed yet (pol resources device --record %s, run on that device)" % (n["name"], n["name"])
    return "  %-12s %2d CPUs   memory %6.0f of %6.0f MB available   disk %5.0f GB free   %s, %s" % (
        n["name"], n.get("logicalCpus", 0), n.get("availableRamMb", 0), n.get("totalRamMb", 0),
        n.get("freeDiskMb", 0) / 1024.0, n.get("resourceSource", ""), (n.get("resourceObservedAt") or "no time recorded")[:19])
'

cmd="${1:-help}"; [ $# -gt 0 ] && shift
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
    *) log_error "unknown verb: pol resources $cmd"; usage; exit 2 ;;
esac
exit 0
