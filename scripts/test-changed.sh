#!/bin/bash
# Runs only the test suites that cover what changed.
#
#   scripts/test-changed.sh              changes since the last commit (staged, unstaged and new files)
#   scripts/test-changed.sh <revision>   changes since another commit or branch
#   scripts/test-changed.sh --all        every suite
#   scripts/test-changed.sh --dry-run    show which suites would run; run nothing
#   scripts/test-changed.sh --only a,b   run the named suites
#   scripts/test-changed.sh --clean      clean up after earlier runs (below); run nothing
#
# Each suite lists the files it covers in tests/TestRegistry.swift; the built app prints that map
# with --list-tests. A change to a shared file (build script, test kit, app entry point) runs every
# suite, and so does a change to an app or test source that no suite claims, so nothing slips
# through. Other files (documentation, notes) run nothing. Results go to tests/artifacts/runs/.
#
# A run leaves no test copies behind. However it ends (passed, failed, interrupted or stopped), it
# stops the test apps it started, and before it starts it stops test apps an earlier run left when
# it was cut short. macOS is told to forget the build copy, so Spotlight, Open With and the Dock
# offer only the installed Bivio. A passing suite keeps its results and screenshots but not its
# scratch projects and TeX cache (about 80 MB each); a failing one keeps everything. Only the
# newest KEEP_RUNS runs are kept.
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
APP="$ROOT/build/Bivio.app/Contents/MacOS/Bivio"
RUNS="$ROOT/tests/artifacts/runs"
KEEP_RUNS=10
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
BASE=HEAD; ALL=0; DRY=0; ONLY=""; CLEAN=0
while [ $# -gt 0 ]; do
    case "$1" in
        --all) ALL=1 ;;
        --dry-run) DRY=1 ;;
        --only) shift; ONLY="${1:-}" ;;
        --clean) CLEAN=1 ;;
        -h|--help) sed -n '2,21p' "$0"; exit 0 ;;
        *) BASE="$1" ;;
    esac
    shift
done

# Cleaning up. Test apps of this checkout whose runner is gone (their parent is launchd) were left by
# a run that was cut short; a run in progress elsewhere still owns its apps and is left alone.
stop_leftover_tests() {
    ps -axww -o pid=,ppid=,command= | while read -r pid ppid command; do
        case "$command" in
            "$APP --test "*) if [ "$ppid" = 1 ] && kill "$pid" 2>/dev/null; then echo "Stopped a test copy an earlier run left running (pid $pid)"; fi ;;
        esac
    done
}
forget_build_copy() { "$LSREGISTER" -u "$ROOT/build/Bivio.app" >/dev/null 2>&1 || true; }
# A passing suite's folder: keep the results and screenshots, delete the rest. chmod first, so
# folders a test made unreadable on purpose go too.
strip_passed() {
    [ -d "$1" ] || return 0
    chmod -R u+rwX "$1" 2>/dev/null
    find "$1" -mindepth 1 -maxdepth 1 ! -name results.txt ! -name results.json ! -name screenshots -exec rm -rf {} +
}
# Runs are named by their start time; anything else in the folder was put there by hand and stays.
prune_runs() {
    [ -d "$RUNS" ] || return 0
    ls -1 "$RUNS" | grep -E '^[0-9]{8}-[0-9]{6}$' | sort -r | tail -n +$((KEEP_RUNS + 1)) | while read -r old; do
        chmod -R u+rwX "$RUNS/$old" 2>/dev/null; rm -rf "${RUNS:?}/$old"
    done
}
if [ "$CLEAN" = 1 ]; then
    stop_leftover_tests
    prune_runs
    for log in "$RUNS"/*/*.log; do   # suites of the kept runs that passed
        [ -f "$log" ] || continue
        if tail -1 "$log" | grep -qE '^ALL .*PASSED'; then strip_passed "${log%.log}"; fi
    done
    forget_build_copy
    echo "Cleaned up: $(ls -1 "$RUNS" 2>/dev/null | grep -cE '^[0-9]{8}-[0-9]{6}$') runs kept ($(du -sh "$RUNS" 2>/dev/null | cut -f1))"
    exit 0
fi

# 1. What changed.
CHANGED=""
if [ "$ALL" = 0 ] && [ -z "$ONLY" ]; then
    if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        echo "This folder is not a git repository, so there is no diff to read." >&2
        echo "Run 'git init' and make a first commit, or use --all." >&2
        exit 2
    fi
    if git rev-parse --verify -q "$BASE^{commit}" >/dev/null; then
        CHANGED=$( { git diff --name-only --no-renames "$BASE" --; git ls-files --others --exclude-standard; } | sort -u )
    else
        echo "No commit called '$BASE' yet, so every file counts as changed."
        ALL=1
    fi
    if [ "$ALL" = 0 ] && [ -z "$CHANGED" ]; then echo "Nothing changed since $BASE; no tests to run."; exit 0; fi
fi

# 2. Build, so the tests run against the current code and the suite map is current.
[ "$DRY" = 0 ] && stop_leftover_tests
if [ "$DRY" = 0 ] || [ ! -x "$APP" ]; then
    echo "Building…"
    mkdir -p "$ROOT/build"
    if ! ./scripts/build.sh > "$ROOT/build/last-build.log" 2>&1; then
        echo "Build failed; see build/last-build.log" >&2; tail -20 "$ROOT/build/last-build.log" >&2; exit 1
    fi
fi
MAP=$("$APP" --list-tests) || { echo "Could not read the suite list from the app" >&2; exit 1; }
SHARED=$(printf '%s\n' "$MAP" | awk -F'\t' '$1=="shared"{print $3}')

# A file matches a pattern list ("a;b;dir/") when it equals an entry or sits under an entry ending in /.
matches() {
    local file="$1" pattern
    local IFS=';'
    for pattern in $2; do
        if [ "$file" = "$pattern" ]; then return 0; fi
        case "$pattern" in */) case "$file" in "$pattern"*) return 0 ;; esac ;; esac
    done
    return 1
}

# 3. Which suites.
SELECTED=" "
if [ -n "$ONLY" ]; then
    SELECTED=" $(printf '%s' "$ONLY" | tr ',' ' ') "
elif [ "$ALL" = 0 ]; then
    echo "Changed files:"
    while IFS= read -r file; do
        [ -z "$file" ] && continue
        if matches "$file" "$SHARED"; then echo "  $file — shared by all tests: runs every suite"; ALL=1; continue; fi
        hits=""
        while IFS=$'\t' read -r name kind list; do
            [ "$name" = shared ] && continue
            if matches "$file" "$list"; then hits="$hits $name"; case "$SELECTED" in *" $name "*) ;; *) SELECTED="$SELECTED$name " ;; esac; fi
        done <<< "$MAP"
        if [ -n "$hits" ]; then echo "  $file →$hits"
        else
            case "$file" in
                Sources/*|tests/*.swift|scripts/*|Vendor/*|MCP/*) echo "  $file — no suite covers it: runs every suite"; ALL=1 ;;
                *) echo "  $file — not app code: no tests" ;;
            esac
        fi
    done <<< "$CHANGED"
fi
RUN=()
while IFS=$'\t' read -r name kind list; do
    [ "$name" = shared ] && continue
    case "$SELECTED" in *" $name "*) RUN+=("$name:$kind") ;; *) [ "$ALL" = 1 ] && RUN+=("$name:$kind") ;; esac
done <<< "$MAP"
if [ ${#RUN[@]} -eq 0 ]; then echo "No suite covers these changes."; exit 0; fi
echo "Suites to run: $(printf '%s ' "${RUN[@]%%:*}")"
[ "$DRY" = 1 ] && exit 0

# 4. Run them. Window suites open the app with a scratch settings store and Application Support
#    folder, run, and quit on their own; the bridge suite also runs the MCP tests with node.
OUT="$RUNS/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"
# The test app running now, if any. Every suite's app runs in the background, so a signal reaches
# this script at once and the app is stopped with it.
CURRENT=""; sock=""
finish() {
    if [ -n "$CURRENT" ]; then kill "$CURRENT" 2>/dev/null; wait "$CURRENT" 2>/dev/null; CURRENT=""; fi
    [ -n "$sock" ] && rm -f "$sock"
    chmod -R u+rwX "$OUT" 2>/dev/null   # readable, so CI can upload a failing run
    forget_build_copy
    prune_runs
}
trap finish EXIT
trap 'echo; echo "Stopped; test apps stopped and cleaned up." >&2; exit 130' INT TERM HUP
wait_for() {   # pid seconds → the process's exit status, or 124 after the time limit
    local pid=$1 limit=$(( $2 * 10 )) i=0
    while kill -0 "$pid" 2>/dev/null; do
        if [ $i -ge $limit ]; then kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; return 124; fi
        sleep 0.1; i=$((i + 1))
    done
    wait "$pid"
}
FAILED=0; SUMMARY=""
for entry in "${RUN[@]}"; do
    name="${entry%%:*}"; kind="${entry##*:}"; dir="$OUT/$name"; log="$OUT/$name.log"
    started=$(date +%s); printf '▶ %-22s' "$name"
    case "$kind" in
        headless|window) "$APP" --test "$name" "$dir" > "$log" 2>&1 & CURRENT=$!; wait_for "$CURRENT" 600; status=$? ;;
        bridge)
            sock_dir="$ROOT/tests/artifacts/sock"; mkdir -p "$sock_dir"; sock="$sock_dir/$name.sock"; rm -f "$sock"
            "$APP" --test "$name" "$dir" --agent-socket "$sock" > "$log" 2>&1 & CURRENT=$!
            i=0; while [ ! -f "$dir/ready" ] && kill -0 "$CURRENT" 2>/dev/null && [ $i -lt 1200 ]; do sleep 0.1; i=$((i + 1)); done
            if [ -f "$dir/ready" ]; then
                (cd MCP && BIVIO_TEST_ROOT="$dir" BIVIO_TEST_SOCKET="$sock" node tests/integration.mjs) >> "$log" 2>&1; status=$?
            else
                status=1
            fi
            kill "$CURRENT" 2>/dev/null; wait "$CURRENT" 2>/dev/null; rm -f "$sock"; sock="" ;;
    esac
    CURRENT=""
    seconds=$(( $(date +%s) - started ))
    passed=$(grep -c '^PASS' "$log" 2>/dev/null); failed=$(grep -c '^FAIL' "$log" 2>/dev/null)
    if [ "$status" = 0 ]; then echo "passed ($passed checks, ${seconds}s)"; strip_passed "$dir"
    else
        FAILED=1; [ "$status" = 124 ] && why="timed out" || why="FAILED"
        echo "$why ($failed failing; ${seconds}s) — see $log"
        grep -E '^FAIL|Error|error:' "$log" | head -5 | sed 's/^/      /'
    fi
    SUMMARY="$SUMMARY$name=$status "
done
echo "Results: $OUT"
exit $FAILED
