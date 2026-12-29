#!/bin/bash
# pol tidy - where the space is, and the routine clean-up after builds.
#
#   pol tidy             show the space map, then remove what can be rebuilt (below)
#   pol tidy --dry-run   show the space map and what WOULD go; remove nothing
#   pol tidy --space     the space map only
#   pol tidy --quiet     clean up, one summary line (what `pol build image` runs at its end)
#
# Removes ONLY things that are rebuilt on demand, never anything a container uses:
#   - dangling (untagged) images
#   - docker build cache unused for POL_TIDY_CACHE_AGE (default 168h, a week), then beyond POL_TIDY_KEEP_CACHE (8GB)
#   - release-candidate image tags beyond the newest POL_TIDY_KEEP_CANDIDATES (default 3) per repository
#     (tags matching *-release*-candidate*; an image any container - running or stopped - uses is kept)
#   - exited swarm task containers (name <stack>_<service>.<slot>.<task id>; swarm makes new ones)
#   - Angular build caches (.angular/cache) under Claude's temp dir (scratch worktrees), unless used in the last hour
# Never touched: volumes, running or stopped service containers, data, backups, the suite checkout.
#
# Why (the user, 2026-12-28): agents kept deciding pol-core was out of space when it has ~2.6 TB, and old builds
# piled up regardless - "we should be cleaning up each time".
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/lib/log.sh"

DRY=0; QUIET=0; SPACE_ONLY=0
for a in "$@"; do case "$a" in
    --dry-run|-n) DRY=1 ;;
    --quiet|-q) QUIET=1 ;;
    --space) SPACE_ONLY=1 ;;
    help|-h|--help)
        sed -n '2,19p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) log_error "unknown option: $a (see pol tidy help)"; exit 2 ;;
esac; done

KEEP_CACHE="${POL_TIDY_KEEP_CACHE:-8GB}"
CACHE_AGE="${POL_TIDY_CACHE_AGE:-168h}"
KEEP_CAND="${POL_TIDY_KEEP_CANDIDATES:-3}"
CLAUDE_TMP="${CLAUDE_CODE_TMPDIR:-}"
have_docker() { command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; }

space_map() {
    echo "== Disks (big work goes on the big disks, not /):"
    df -h --output=target,size,avail,pcent -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null \
        | grep -v '^/boot' | sed 's/^/   /'
    if have_docker; then
        echo "   docker data: $(docker info --format '{{.DockerRootDir}}' 2>/dev/null)"
    fi
    [ -n "$CLAUDE_TMP" ] && echo "   Claude temp: $CLAUDE_TMP"
    echo "== Memory (a failed build is usually THIS, not disk):"
    free -h | awk 'NR==2{print "   RAM  total " $2 ", available " $7} NR==3{print "   swap total " $2 ", used " $3}'
    echo "   a Node/Angular build's own heap cap (--max-old-space-size) is not the machine's memory."
}

run() {   # run "what" cmd...  -> remove and log it (or only list it on --dry-run); works inside pipelines
    local what="$1"; shift
    if [ "$DRY" = 1 ]; then echo "   would: $what"; else "$@" >/dev/null 2>&1 && echo "$what" >> "$TIDY_LOG"; fi
}

tidy_docker() {
    have_docker || { [ "$QUIET" = 1 ] || log_warn "docker not reachable - skipped the image clean-up"; return; }
    # images any container uses (running or stopped) - never removed
    local used; used="$(docker ps -a --format '{{.Image}}' | xargs -r docker image inspect --format '{{.Id}}' 2>/dev/null | sort -u)"

    local dangling; dangling="$(docker images -f dangling=true -q | sort -u | grep -vxF -f <(echo "$used") || true)"
    for id in $dangling; do run "dangling image $id" docker rmi "$id"; done

    # release candidates: newest KEEP_CAND per repository by creation time
    local repo
    for repo in $(docker images --format '{{.Repository}} {{.Tag}}' | awk '$2 ~ /-release.*-candidate/ {print $1}' | sort -u); do
        docker images "$repo" --format '{{.CreatedAt}}|{{.Tag}}|{{.ID}}' | grep -- '-release.*-candidate' | sort -r \
            | tail -n +"$((KEEP_CAND + 1))" | while IFS='|' read -r _ tag id; do
                if docker image inspect --format '{{.Id}}' "$id" 2>/dev/null | grep -qxF -f <(echo "$used"); then
                    continue
                fi
                run "old candidate $repo:$tag" docker rmi "$repo:$tag"
            done
    done

    # exited swarm task containers (swarm replaces them; their names carry the 25-char task id)
    docker ps -a --filter status=exited --format '{{.Names}}' | grep -E '^[a-z0-9_-]+\.[0-9]+\.[a-z0-9]{25}$' \
        | while read -r n; do run "exited swarm task $n" docker rm "$n"; done

    if [ "$DRY" = 1 ]; then
        echo "   would: build cache unused for $CACHE_AGE, then down to $KEEP_CACHE (now $(docker system df --format '{{.Type}} {{.Size}}' | awk '/Build/{print $3}'))"
    else
        run "build cache unused for $CACHE_AGE" docker builder prune -f --filter "until=$CACHE_AGE"
        run "build cache down to $KEEP_CACHE" docker builder prune -f --keep-storage "$KEEP_CACHE"
    fi
}

tidy_angular() {
    [ -n "$CLAUDE_TMP" ] && [ -d "$CLAUDE_TMP" ] || return
    find "$CLAUDE_TMP" -maxdepth 8 -type d -path '*/.angular/cache' -prune 2>/dev/null | while read -r d; do
        if [ -n "$(find "$d" -mmin -60 -print -quit 2>/dev/null)" ]; then
            [ "$QUIET" = 1 ] || echo "   kept: angular cache $d (used in the last hour - a build may be running)"; continue
        fi
        run "angular cache $d ($(du -sh "$d" 2>/dev/null | cut -f1))" rm -rf "$d"
    done
}

TIDY_LOG="$(mktemp)"; trap 'rm -f "$TIDY_LOG"' EXIT
[ "$QUIET" = 1 ] || space_map
[ "$SPACE_ONLY" = 1 ] && exit 0
[ "$QUIET" = 1 ] || echo "== Tidy$([ "$DRY" = 1 ] && echo ' (dry run - nothing removed)'):"
tidy_docker
tidy_angular
n=$(wc -l < "$TIDY_LOG")
if [ "$DRY" = 1 ]; then exit 0; fi
if [ "$QUIET" = 1 ]; then
    echo "pol tidy: $n item(s) cleaned; / has $(df -h --output=avail / | tail -1 | tr -d ' ') free"
else
    sed 's/^/   removed: /' "$TIDY_LOG"
    [ "$n" = 0 ] && echo "   nothing to clean"
    echo "   / now has $(df -h --output=avail / | tail -1 | tr -d ' ') free"
fi
