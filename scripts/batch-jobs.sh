#!/bin/bash
# batch-jobs.sh — `pol batch-jobs`: the batch-job queue of a Polari backend over its HTTP API. A batch job is work
# that was scheduled to run later instead of inside the request that noticed it: a lazy recompute of stored
# mechanical step proofs made by another FreeCAD (iwd-7e), or a simulation waiting behind the single-writer lease.
# The backend starts waiting batch jobs by itself when its device has room (simulationLocks.batch_runner); this
# verb shows what waits and why, and can run the next one now. (The backend's doors keep their first name,
# /api/simulation-queue.)
#
#   pol batch-jobs help
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/log.sh"
source "$SCRIPT_DIR/lib/pol-api.sh"

usage() {
printf '%b\n' "$(cat <<USAGE
${BOLD}pol batch-jobs${NC} — a backend's batch-job queue: work scheduled to run later, started by the backend when its device has room

  Shared flags: ${CYAN}--api URL${NC}  ${CYAN}--json${NC}   Exit: 0 ok · 1 refused (backend's words on stderr) · 2 unreachable / usage

  ${CYAN}list${NC}               every job (waiting ones in start order), and the runner's last look:     GET  /api/simulation-queue
                     what it ran, or why the first waiting job has not started (no room, busy, ...)
  ${CYAN}run-next${NC}           run the first waiting job now, without waiting for the runner            POST /api/simulation-queue/pump
                     the job runs inside this call: it waits up to POL_BATCH_TIMEOUT seconds (default 3600)
                     exit 1: another run is going, the job's kind starts elsewhere, or the job failed (its words)
  ${CYAN}cancel <job>${NC}       cancel a waiting or running job                                          POST /api/simulation-queue/<job>/cancel
  ${CYAN}promote <job>${NC}      move a waiting job ahead                                                 POST /api/simulation-queue/<job>/promote

  A failed job changes nothing that was stored before it: a recompute writes its result beside the stored one.
  The runner's knobs live on the backend (POLARI_BATCH_JOBS=resources|off, ...): simulationLocks/batch_runner.py.
  Selftest: scripts/batch-jobs-selftest.sh (fake curl, no network)
USAGE
)"
}

cmd="${1:-help}"; [ $# -gt 0 ] && shift
pol_api_flags "$@" || exit 2
set -- "${ARGS[@]+"${ARGS[@]}"}"
call() { local rc=0; RESP=$(pol_api "$@") || rc=$?; if [ $rc -ne 0 ]; then [ "$JSON" = 1 ] && printf '%s\n' "$RESP"; exit $rc; fi; }
out() { if [ "$JSON" = 1 ]; then printf '%s\n' "$1"; else printf '%s' "$1" | pretty "$2"; fi; }

case "$cmd" in
    help|-h|--help) usage ;;
    list) call GET /api/simulation-queue
        out "$RESP" '
l = d.get("lease") or {}
print("  running now: %s" % (("a run (" + str(l.get("holderRun") or "") + ")") if l.get("status") == "held" else "nothing"))
rows = d.get("entries") or []
for r in sorted(rows, key=lambda r: (r.get("position") is None, r.get("position") or 0, r.get("submittedAt") or "")):
    print("  %-9s %-3s %-22s %s%s" % (r.get("state"), r.get("position") or "-", r.get("simKind"), r.get("name"),
          ("\n            " + r["notes"]) if r.get("notes") else ""))
if not rows: print("  (no batch jobs)")
b = d.get("batchRunner")
if b is None: print("  runner: this backend has none (jobs wait for pol batch-jobs run-next)")
else:
    on = b.get("mode") == "resources" and b.get("running")
    print("  runner: %s" % (("on, a look every %g s" % b.get("everySeconds", 0)) if on else "off (jobs wait for pol batch-jobs run-next)"))
    if b.get("at"): print("    last look %s: ran %d%s" % (b["at"], len(b.get("ran") or []), ("; " + b["why"]) if b.get("why") else ""))
    elif on: print("    " + str(b.get("why") or ""))' ;;
    run-next) POL_API_TIMEOUT="${POL_BATCH_TIMEOUT:-3600}"; call POST /api/simulation-queue/pump '{}'
        out "$RESP" '
if d.get("note"): print("  [ OK ] " + ("no batch job waits" if d["note"] == "queue is empty" else d["note"]))
else:
    r = d.get("result") or {}
    print("  [ OK ] ran %s" % d.get("entry"))
    for k in ("freecad", "written"):
        if k in r: print("   %-8s %s" % (k, r[k]))
    for k in ("served", "held", "failed"):
        for x in r.get(k) or []: print("   %-8s %s  %s" % (k, x.get("step"), x.get("record") or x.get("error") or ""))
    nxt = (d.get("finish") or {}).get("nextHead")
    if nxt: print("   next     %s" % nxt)' ;;
    cancel|promote) [ -n "${1:-}" ] || { log_error "usage: pol batch-jobs $cmd <job>"; exit 2; }
        call POST "/api/simulation-queue/$(pol_api_enc "$1")/$cmd" '{"by": "pol batch-jobs"}'
        out "$RESP" 'print("  [ OK ] " + json.dumps(d)[:300])' ;;
    *) log_error "unknown verb: pol batch-jobs $cmd"; usage; exit 2 ;;
esac
