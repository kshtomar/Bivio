#!/bin/bash
# Runs only the test suites that cover what changed.
#
#   scripts/test-changed.sh              changes since the last commit (staged, unstaged and new files)
#   scripts/test-changed.sh <revision>   changes since another commit or branch
#   scripts/test-changed.sh --all        every suite
#   scripts/test-changed.sh --dry-run    show which suites would run; run nothing
#   scripts/test-changed.sh --only a,b   run the named suites
#
# Each suite lists the files it covers in tests/TestRegistry.swift; the built app prints that map
# with --list-tests. A change to a shared file (build script, test kit, app entry point) runs every
# suite, and so does a change to an app or test source that no suite claims, so nothing slips
# through. Other files (documentation, notes) run nothing. Results go to tests/artifacts/runs/.
set -uo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
APP="$ROOT/build/Bivio.app/Contents/MacOS/Bivio"
BASE=HEAD; ALL=0; DRY=0; ONLY=""
while [ $# -gt 0 ]; do
    case "$1" in
        --all) ALL=1 ;;
        --dry-run) DRY=1 ;;
        --only) shift; ONLY="${1:-}" ;;
        -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
        *) BASE="$1" ;;
    esac
    shift
done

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
OUT="$ROOT/tests/artifacts/runs/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"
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
        headless) "$APP" --test "$name" "$dir" > "$log" 2>&1; status=$? ;;
        window) "$APP" --test "$name" "$dir" > "$log" 2>&1 & wait_for $! 600; status=$? ;;
        bridge)
            sock_dir="$ROOT/tests/artifacts/sock"; mkdir -p "$sock_dir"; sock="$sock_dir/$name.sock"; rm -f "$sock"
            "$APP" --test "$name" "$dir" --agent-socket "$sock" > "$log" 2>&1 & pid=$!
            i=0; while [ ! -f "$dir/ready" ] && kill -0 "$pid" 2>/dev/null && [ $i -lt 1200 ]; do sleep 0.1; i=$((i + 1)); done
            if [ -f "$dir/ready" ]; then
                (cd MCP && BIVIO_TEST_ROOT="$dir" BIVIO_TEST_SOCKET="$sock" node tests/integration.mjs) >> "$log" 2>&1; status=$?
            else
                status=1
            fi
            kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; rm -f "$sock" ;;
    esac
    seconds=$(( $(date +%s) - started ))
    passed=$(grep -c '^PASS' "$log" 2>/dev/null); failed=$(grep -c '^FAIL' "$log" 2>/dev/null)
    if [ "$status" = 0 ]; then echo "passed ($passed checks, ${seconds}s)"
    else
        FAILED=1; [ "$status" = 124 ] && why="timed out" || why="FAILED"
        echo "$why ($failed failing; ${seconds}s) — see $log"
        grep -E '^FAIL|Error|error:' "$log" | head -5 | sed 's/^/      /'
    fi
    SUMMARY="$SUMMARY$name=$status "
done
echo "Results: $OUT"
exit $FAILED
