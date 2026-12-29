#!/bin/bash
# pol tidy selftest - a stub `docker` on PATH records what tidy removes; nothing real is touched.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/claude/s/old/.angular/cache" "$T/claude/s/busy/.angular/cache"
touch -d '3 hours ago' "$T/claude/s/old/.angular/cache" ; echo x > "$T/claude/s/busy/.angular/cache/pack"
: > "$T/removed"
cat > "$T/bin/docker" <<'EOF'
#!/bin/bash
R="$TIDY_T/removed"
case "$1" in
  info) [ "${2:-}" = "--format" ] && echo /big/docker; exit 0 ;;
  ps)   if [[ "$*" == *status=exited* ]]; then
          printf '%s\n' polari-node_prf-proxy.1.k7mzzyaehbvs1t1gl73obexwh polari-forge-forge-1
        else printf '%s\n' repo/back:2026.12.01-release101-candidate forgejo:11; fi ;;
  image) # image inspect --format {{.Id}} <ref...>: the id is the ref itself, except the two in-use refs
        shift 4; for r in "$@"; do case "$r" in
          repo/back:2026.12.01-release101-candidate|id101) echo id101 ;; forgejo:11) echo idforge ;; *) echo "$r" ;; esac; done ;;
  images)
        if [ "${2:-}" = "-f" ]; then echo dangling1;
        elif [ "${2:-}" = "--format" ]; then
          printf '%s\n' 'repo/back 2026.12.01-release101-candidate' 'repo/back 2026.12.05-release102-candidate' \
            'repo/back 2026.12.10-release103-candidate' 'repo/back 2026.12.15-release104-candidate' \
            'repo/back 2026.12.20-release105-candidate' 'repo/back staging' 'forgejo 11'
        else printf '%s\n' '2026-12-20|2026.12.20-release105-candidate|id105' '2026-12-15|2026.12.15-release104-candidate|id104' \
            '2026-12-10|2026.12.10-release103-candidate|id103' '2026-12-05|2026.12.05-release102-candidate|id102' \
            '2026-12-01|2026.12.01-release101-candidate|id101' '2026-11-01|staging|idstaging'; fi ;;
  rmi|rm) shift; echo "$1" >> "$R" ;;
  builder) echo "builder $*" >> "$R" ;;
  system) echo "Build Cache 1GB" ;;
esac
EOF
chmod +x "$T/bin/docker"
export TIDY_T="$T" PATH="$T/bin:$PATH" CLAUDE_CODE_TMPDIR="$T/claude"

pass=0; fail=0
check() { if eval "$2"; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: $1"; fi; }

bash "$SCRIPT_DIR/tidy.sh" --dry-run > "$T/dry" 2>&1
check "dry run removes nothing" '[ ! -s "$T/removed" ] && [ -d "$T/claude/s/old/.angular/cache" ]'
check "dry run lists the old candidate" 'grep -q "would: old candidate repo/back:2026.12.05-release102-candidate" "$T/dry"'
check "space map names the docker disk" 'grep -q "docker data: /big/docker" "$T/dry"'

bash "$SCRIPT_DIR/tidy.sh" --quiet > "$T/out" 2>&1
check "quiet prints one line" '[ "$(wc -l < "$T/out")" = 1 ] && grep -q "^pol tidy: " "$T/out"'
check "dangling image removed" 'grep -qx dangling1 "$T/removed"'
check "4th-newest candidate removed" 'grep -qx "repo/back:2026.12.05-release102-candidate" "$T/removed"'
check "newest three candidates kept" '! grep -qE "release10[345]" "$T/removed"'
check "candidate a container uses kept" '! grep -q release101 "$T/removed"'
check "non-candidate tag kept" '! grep -q staging "$T/removed"'
check "exited swarm task removed" 'grep -qx polari-node_prf-proxy.1.k7mzzyaehbvs1t1gl73obexwh "$T/removed"'
check "stopped service container kept" '! grep -q polari-forge-forge-1 "$T/removed"'
check "build cache pruned by age and size" 'grep -q "until=168h" "$T/removed" && grep -q "keep-storage 8GB" "$T/removed"'
check "old angular cache removed" '[ ! -d "$T/claude/s/old/.angular/cache" ]'
check "angular cache in use kept" '[ -d "$T/claude/s/busy/.angular/cache" ]'
check "unknown option refused" '! bash "$SCRIPT_DIR/tidy.sh" --bogus >/dev/null 2>&1'

echo "tidy selftest: $pass passed, $fail failed"
[ "$fail" = 0 ]
