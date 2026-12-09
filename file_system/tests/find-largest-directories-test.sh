#!/usr/bin/env bash

set -euo pipefail

TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT="$TEST_DIR/../find-largest-directories.sh"
ORIGINAL_PATH=$PATH
FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/find-largest-directories-test.XXXXXXXXXXXX")
REPORT_TMP="$FIXTURE/reports"
ROOT_A="$FIXTURE/root one"
ROOT_B="$FIXTURE/root-two"
STUBS="$FIXTURE/stubs"
FAILING_STUBS="$FIXTURE/failing-stubs"
SNAPSHOT_STUBS="$FIXTURE/snapshot-stubs"
DU_LOG="$FIXTURE/du-arguments.txt"
COMMAND_LOG="$FIXTURE/snapshot-command-log.txt"
VISIBLE_DIR="$FIXTURE/visible directory"
mkdir -p "$REPORT_TMP" "$ROOT_A" "$ROOT_B" "$FIXTURE/-dash" \
    "$STUBS" "$FAILING_STUBS" "$SNAPSHOT_STUBS" "$VISIBLE_DIR"
export DU_LOG VISIBLE_DIR COMMAND_LOG
trap 'chmod -R u+rwx "$FIXTURE" 2>/dev/null || true; rm -rf "$FIXTURE"' EXIT

ASSERTIONS=0
STATUS=0
RUN_PATH=$ORIGINAL_PATH
STDOUT_FILE="$FIXTURE/stdout.txt"
STDERR_FILE="$FIXTURE/stderr.txt"
REPORT=

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

pass() {
    ASSERTIONS=$((ASSERTIONS + 1))
}

assert_equal() {
    if [[ $1 != "$2" ]]; then
        printf 'Expected:\n%s\nActual:\n%s\n' "$2" "$1" >&2
        if [[ -f $STDERR_FILE ]]; then
            cat "$STDERR_FILE" >&2
        fi
        fail "$3"
    fi
    pass
}

assert_contains() {
    case "$1" in
        *"$2"*) pass ;;
        *)
            printf 'Actual text:\n%s\n' "$1" >&2
            fail "$3 (missing '$2')"
            ;;
    esac
}

assert_not_contains() {
    case "$1" in
        *"$2"*) fail "$3 (unexpected '$2')" ;;
        *) pass ;;
    esac
}

make_file() {
    dd if=/dev/zero of="$2" bs=1024 count="$1" 2>/dev/null
}

run_script() {
    set +e
    (
        cd "$FIXTURE"
        TMPDIR="$REPORT_TMP" PATH="$RUN_PATH" "$SCRIPT" "$@"
    ) >"$STDOUT_FILE" 2>"$STDERR_FILE"
    STATUS=$?
    set -e
    STDOUT=$(cat "$STDOUT_FILE")
    STDERR=$(cat "$STDERR_FILE")
    REPORT=
    if [[ -s $STDOUT_FILE ]]; then
        IFS= read -r REPORT <"$STDOUT_FILE"
    fi
}

read_report() {
    [[ -n $REPORT && -f $REPORT ]] || fail 'report path was not printed'
    REPORT_TEXT=$(cat "$REPORT")
    pass
}

assert_usage_error() {
    run_script "$@"
    assert_equal "$STATUS" 2 "expected usage failure for: $*"
    assert_contains "$STDERR" 'Error:' 'usage error should be explained'
}

mkdir -p "$ROOT_A/alpha" "$ROOT_A/.hidden" "$ROOT_A/nested/deeper" \
    "$ROOT_A/image album/nested album" "$ROOT_B/beta" "$FIXTURE/-dash/child"
make_file 40 "$ROOT_A/alpha/large * file"
make_file 30 "$ROOT_A/nested/deeper/depth-file"
make_file 500 "$ROOT_A/top-level-file"
make_file 60 "$ROOT_B/beta/file"
make_file 20 "$FIXTURE/-dash/child/file"
for INDEX in 1 2 3 4 5 6 7 8 9 10; do
    make_file 2 "$ROOT_A/.hidden/small-$INDEX"
done
make_file 1 "$ROOT_A/image album/a.JPG"
make_file 1 "$ROOT_A/image album/b.jpg"
make_file 1 "$ROOT_A/image album/c.png"
make_file 1 "$ROOT_A/image album/nested album/ignored.jpg"

run_script --help
assert_equal "$STATUS" 0 '--help should succeed'
assert_contains "$STDOUT" 'Usage:' '--help should print usage'
assert_contains "$STDOUT" 'default: 100' '--help should document default limit'

run_script --depth=1 --limit 20 --one-file-system "$ROOT_A" "$ROOT_B" "$ROOT_A"
assert_equal "$STATUS" 0 'directory scan should succeed'
read_report
case ${REPORT##*/} in
    list_of_large_directories__*.txt) pass ;;
    *) fail 'unexpected report filename' ;;
esac
assert_contains "$REPORT_TEXT" 'Status: complete' 'scan should be complete'
assert_contains "$REPORT_TEXT" '.hidden' 'hidden directories should be included'
assert_contains "$REPORT_TEXT" "$ROOT_A/alpha" 'directory paths should be preserved'
assert_not_contains "$REPORT_TEXT" 'top-level-file' 'ordinary files should not be rows'
assert_contains "$REPORT_TEXT" 'beta' 'multiple roots should be included'
assert_not_contains "$REPORT_TEXT" 'nested/deeper' 'depth 1 should exclude deeper directories'
ROOT_A_ROWS=$(awk -F '\t' -v path="$ROOT_A" '$3 == path {count++} END {print count+0}' "$REPORT")
assert_equal "$ROOT_A_ROWS" 1 'duplicate roots should be deduplicated'
FIRST_PATH=$(awk -F '\t' '$1 ~ /^[0-9]+$/ {print $3; exit}' "$REPORT")
assert_equal "$FIRST_PATH" "$ROOT_A" 'largest root should sort first by disk usage'
assert_contains "$REPORT_TEXT" 'KiB' 'human-readable disk usage should be present'

run_script --depth=2 "$ROOT_A"
assert_equal "$STATUS" 0 'depth 2 scan should succeed'
read_report
assert_contains "$REPORT_TEXT" 'nested/deeper' 'depth 2 should include deeper directories'

run_script --depth=0 "$ROOT_A"
assert_equal "$STATUS" 0 'depth 0 scan should succeed'
read_report
assert_contains "$REPORT_TEXT" "$ROOT_A" 'depth 0 should include the root'
assert_not_contains "$REPORT_TEXT" 'alpha' 'depth 0 should exclude children'

run_script --limit=1 "$ROOT_A" "$ROOT_B"
assert_equal "$STATUS" 0 'limited scan should succeed'
read_report
ROWS=$(awk -F '\t' '$1 ~ /^[0-9]+$/ {count++} END {print count+0}' "$REPORT")
assert_equal "$ROWS" 1 'limit should retain one directory row'
assert_contains "$REPORT_TEXT" "$ROOT_A" 'limit should retain the largest directory'

run_script "$ROOT_A" "$ROOT_A/nested"
assert_equal "$STATUS" 0 'nested roots should be scanned separately'
read_report
NESTED_ROWS=$(awk -F '\t' -v path="$ROOT_A/nested" '$3 == path {count++} END {print count+0}' "$REPORT")
assert_equal "$NESTED_ROWS" 2 'nested root should appear as child and independent root'

run_script -- -dash
assert_equal "$STATUS" 0 'leading-dash root should work after --'
read_report
assert_contains "$REPORT_TEXT" './-dash' 'leading-dash root should be normalized'

run_script --search-images --threshold 2 --extensions=jpg,png "$ROOT_A"
assert_equal "$STATUS" 0 'image scan should succeed'
read_report
assert_contains "$REPORT_TEXT" 'Directories with at least 2 image files:' 'image threshold wording should be correct'
assert_contains "$REPORT_TEXT" 'image album' 'image directory should be reported'
assert_contains "$REPORT_TEXT" '3 image files' 'case-insensitive immediate images should be counted'
assert_not_contains "$REPORT_TEXT" 'ignored.jpg' 'nested images should not affect immediate count'

IMAGE_ROOT="$FIXTURE/image-root"
IMAGE_STUBS="$FIXTURE/image-stubs"
IMAGE_FIND_LOG="$FIXTURE/image-find-log.txt"
TAB_IMAGE_DIR="$IMAGE_ROOT/tab"$'\t'"name"
IMAGE_FILE_ONE="$IMAGE_ROOT/exact/a.jpg"
IMAGE_FILE_TWO="$IMAGE_ROOT/exact/b.jpg"
IMAGE_FILE_THREE="$IMAGE_ROOT/odd * dir/a.png"
mkdir -p "$IMAGE_ROOT/custom/nested" "$IMAGE_ROOT/exact" \
    "$IMAGE_ROOT/odd * dir" "$IMAGE_ROOT/-leading" "$TAB_IMAGE_DIR" \
    "$IMAGE_STUBS"
export IMAGE_FIND_LOG IMAGE_FILE_ONE IMAGE_FILE_TWO IMAGE_FILE_THREE
make_file 1 "$IMAGE_ROOT/custom/A.WEBP"
make_file 1 "$IMAGE_ROOT/custom/b.TIF"
make_file 1 "$IMAGE_ROOT/custom/c.jpg"
make_file 1 "$IMAGE_ROOT/custom/nested/ignored.webp"
make_file 1 "$IMAGE_FILE_ONE"
make_file 1 "$IMAGE_FILE_TWO"
make_file 1 "$IMAGE_FILE_THREE"
make_file 1 "$IMAGE_ROOT/-leading/a.jpg"
make_file 1 "$IMAGE_ROOT/-leading/b.jpg"
make_file 1 "$TAB_IMAGE_DIR/a.jpg"
make_file 1 "$TAB_IMAGE_DIR/b.jpg"

run_script --search-images --threshold=2 --extensions=webp,tif "$IMAGE_ROOT"
assert_equal "$STATUS" 0 'custom extension scan should succeed'
read_report
assert_contains "$REPORT_TEXT" 'custom' 'custom extension directory should be reported'
assert_contains "$REPORT_TEXT" '2 image files' 'case-insensitive custom extensions should count'
assert_not_contains "$REPORT_TEXT" 'ignored.webp' 'nested custom images should not count'

run_script --search-images --threshold=2 --extensions=jpg,png "$IMAGE_ROOT"
assert_equal "$STATUS" 0 'unusual-path image scan should succeed'
read_report
assert_contains "$REPORT_TEXT" 'exact' 'threshold equality should be included'
assert_contains "$REPORT_TEXT" 'odd * dir' 'spaces and globs should survive aggregation'
assert_contains "$REPORT_TEXT" '-leading' 'leading-dash image directory should survive'
assert_contains "$REPORT_TEXT" 'tab\tname' 'tabs should be escaped in image output'

run_script --search-images --threshold=2 --extensions=jpg,png \
    "$IMAGE_ROOT" "$IMAGE_ROOT/exact"
assert_equal "$STATUS" 0 'overlapping image roots should succeed'
read_report
EXACT_IMAGE_ROWS=$(awk -F '\t' -v path="$IMAGE_ROOT/exact" '$1 == path && $2 == "2 image files" {count++} END {print count+0}' "$REPORT")
assert_equal "$EXACT_IMAGE_ROWS" 1 'overlapping roots should not double-count images'

cat >"$IMAGE_STUBS/find" <<'EOF'
#!/usr/bin/env bash
printf 'find' >>"${IMAGE_FIND_LOG:?}"
printf ' <%s>' "$@" >>"$IMAGE_FIND_LOG"
printf '\n' >>"$IMAGE_FIND_LOG"
printf '%s\0' "${IMAGE_FILE_ONE:?}" "${IMAGE_FILE_TWO:?}" \
    "${IMAGE_FILE_THREE:?}"
EOF
chmod +x "$IMAGE_STUBS/find"
RUN_PATH="$IMAGE_STUBS:$ORIGINAL_PATH"
: >"$IMAGE_FIND_LOG"
run_script --search-images --threshold=2 --extensions=jpg,png "$IMAGE_ROOT"
assert_equal "$STATUS" 0 'stubbed image aggregation should succeed'
read_report
FIND_CALLS=$(wc -l <"$IMAGE_FIND_LOG")
FIND_CALLS=${FIND_CALLS//[[:space:]]/}
assert_equal "$FIND_CALLS" 1 'image counting should invoke find once'
IMAGE_FIND_ARGUMENTS=$(cat "$IMAGE_FIND_LOG")
assert_contains "$IMAGE_FIND_ARGUMENTS" '<-print0>' 'image traversal should use NUL output'
assert_contains "$IMAGE_FIND_ARGUMENTS" '<f>' 'image traversal should select files'
assert_contains "$REPORT_TEXT" 'exact' 'single-pass aggregation should report matching directory'
RUN_PATH=$ORIGINAL_PATH

cat >"$STUBS/du" <<'EOF'
#!/usr/bin/env bash
printf '<%s>\n' "$@" >"${DU_LOG:?}"
exit 0
EOF
chmod +x "$STUBS/du"
RUN_PATH="$STUBS:$ORIGINAL_PATH"
run_script
assert_equal "$STATUS" 0 'stubbed default scan should succeed'
DU_ARGUMENTS=$(cat "$DU_LOG")
assert_contains "$DU_ARGUMENTS" '<-k>' 'default du should use KiB records'
assert_contains "$DU_ARGUMENTS" '<-d>' 'default du should set depth'
assert_contains "$DU_ARGUMENTS" '<1>' 'default depth should be 1'
assert_contains "$DU_ARGUMENTS" '<.>' 'default root should be current directory'
assert_not_contains "$DU_ARGUMENTS" '<-x>' 'default scan should cross filesystems'
read_report
assert_contains "$REPORT_TEXT" 'Result limit: 100' 'default limit should be 100'

run_script --one-file-system .
assert_equal "$STATUS" 0 'stubbed filesystem scan should succeed'
DU_ARGUMENTS=$(cat "$DU_LOG")
assert_contains "$DU_ARGUMENTS" '<-x>' 'filesystem option should reach du'
RUN_PATH=$ORIGINAL_PATH

cat >"$FAILING_STUBS/du" <<'EOF'
#!/usr/bin/env bash
printf '8\t%s\n' "${VISIBLE_DIR:?}"
printf 'du: protected path: Permission denied\n' >&2
exit 1
EOF
chmod +x "$FAILING_STUBS/du"
RUN_PATH="$FAILING_STUBS:$ORIGINAL_PATH"
run_script .
assert_equal "$STATUS" 1 'du failure should return nonzero'
read_report
assert_contains "$REPORT_TEXT" 'Status: incomplete' 'partial report should be marked incomplete'
assert_contains "$REPORT_TEXT" 'visible directory' 'partial report should retain directory rows'
assert_contains "$STDERR" 'Permission denied' 'du diagnostics should reach stderr'
if [[ $(uname -s) == Darwin ]]; then
    assert_contains "$STDERR" 'Full Disk Access' 'macOS failure should mention FDA'
fi
RUN_PATH=$ORIGINAL_PATH

assert_usage_error --unknown
assert_usage_error --depth=
assert_usage_error --depth=-1
assert_usage_error --depth=abc
assert_usage_error --limit=0
assert_usage_error --limit=
assert_usage_error --limit ''
assert_usage_error --limit=abc
assert_usage_error --threshold=0
assert_usage_error --threshold=abc
assert_usage_error --extensions=
assert_usage_error --extensions=jpg,,png
assert_usage_error '--extensions=jpg;echo PWNED'
assert_usage_error does-not-exist

cat >"$SNAPSHOT_STUBS/df" <<'EOF'
#!/usr/bin/env bash
printf 'df' >>"${COMMAND_LOG:?}"
printf ' <%s>' "$@" >>"$COMMAND_LOG"
printf '\n' >>"$COMMAND_LOG"
printf 'DF OUTPUT\n'
EOF
cat >"$SNAPSHOT_STUBS/tmutil" <<'EOF'
#!/usr/bin/env bash
printf 'tmutil' >>"${COMMAND_LOG:?}"
printf ' <%s>' "$@" >>"$COMMAND_LOG"
printf '\n' >>"$COMMAND_LOG"
printf 'TMUTIL OUTPUT\n'
EOF
cat >"$SNAPSHOT_STUBS/diskutil" <<'EOF'
#!/usr/bin/env bash
printf 'diskutil' >>"${COMMAND_LOG:?}"
printf ' <%s>' "$@" >>"$COMMAND_LOG"
printf '\n' >>"$COMMAND_LOG"
printf 'DISKUTIL OUTPUT\n'
EOF
cat >"$SNAPSHOT_STUBS/du" <<'EOF'
#!/usr/bin/env bash
printf 'du' >>"${COMMAND_LOG:?}"
printf ' <%s>' "$@" >>"$COMMAND_LOG"
printf '\n' >>"$COMMAND_LOG"
printf '8\t%s\n' "${VISIBLE_DIR:?}"
EOF
chmod +x "$SNAPSHOT_STUBS/df" "$SNAPSHOT_STUBS/tmutil" \
    "$SNAPSHOT_STUBS/diskutil" "$SNAPSHOT_STUBS/du"
RUN_PATH="$SNAPSHOT_STUBS:$ORIGINAL_PATH"
: >"$COMMAND_LOG"
run_script --check-snapshots "$ROOT_A"
assert_equal "$STATUS" 0 'snapshot diagnostics should succeed'
read_report
assert_contains "$REPORT_TEXT" 'Snapshot diagnostics:' 'report should include snapshots'
assert_contains "$REPORT_TEXT" 'DF OUTPUT' 'df output should be captured'
assert_contains "$REPORT_TEXT" 'TMUTIL OUTPUT' 'tmutil output should be captured'
assert_contains "$REPORT_TEXT" 'DISKUTIL OUTPUT' 'diskutil output should be captured'
assert_contains "$REPORT_TEXT" 'Status: complete' 'successful diagnostics should be complete'
COMMAND_ORDER=$(awk '{print $1}' "$COMMAND_LOG" | paste -sd, -)
assert_equal "$COMMAND_ORDER" 'df,tmutil,diskutil,du' 'snapshots should precede du in approved order'
COMMAND_CONTENT=$(cat "$COMMAND_LOG")
assert_contains "$COMMAND_CONTENT" 'df <-h> </System/Volumes/Data>' 'df arguments should be exact'
assert_contains "$COMMAND_CONTENT" 'tmutil <listlocalsnapshots> </>' 'tmutil arguments should be exact'
assert_contains "$COMMAND_CONTENT" 'diskutil <apfs> <listSnapshots> </System/Volumes/Data>' 'diskutil arguments should be exact'

cat >"$SNAPSHOT_STUBS/tmutil" <<'EOF'
#!/usr/bin/env bash
printf 'tmutil' >>"${COMMAND_LOG:?}"
printf ' <%s>' "$@" >>"$COMMAND_LOG"
printf '\n' >>"$COMMAND_LOG"
printf 'TMUTIL FAILED\n' >&2
exit 1
EOF
chmod +x "$SNAPSHOT_STUBS/tmutil"
: >"$COMMAND_LOG"
run_script --check-snapshots "$ROOT_A"
assert_equal "$STATUS" 1 'snapshot failure should return nonzero'
read_report
assert_contains "$REPORT_TEXT" 'Status: incomplete' 'snapshot failure should mark report incomplete'
assert_contains "$REPORT_TEXT" 'DF OUTPUT' 'df should still run after another diagnostic fails'
assert_contains "$REPORT_TEXT" 'DISKUTIL OUTPUT' 'diskutil should still run after tmutil fails'
assert_contains "$REPORT_TEXT" 'visible directory' 'du should still run after snapshot failure'
assert_contains "$STDERR" 'TMUTIL FAILED' 'snapshot failure should reach stderr'
COMMAND_ORDER=$(awk '{print $1}' "$COMMAND_LOG" | paste -sd, -)
assert_equal "$COMMAND_ORDER" 'df,tmutil,diskutil,du' 'failure should not skip remaining commands'
COMMAND_CONTENT=$(cat "$COMMAND_LOG")
assert_not_contains "$COMMAND_CONTENT" 'thinlocalsnapshots' 'no snapshot thinning should occur'
assert_not_contains "$COMMAND_CONTENT" 'sudo' 'no automatic sudo should occur'

cat >"$SNAPSHOT_STUBS/uname" <<'EOF'
#!/usr/bin/env bash
printf 'Linux\n'
EOF
chmod +x "$SNAPSHOT_STUBS/uname"
: >"$COMMAND_LOG"
assert_usage_error --check-snapshots
COMMAND_CONTENT=$(cat "$COMMAND_LOG")
assert_equal "$COMMAND_CONTENT" '' 'non-macOS rejection should run no snapshot commands'
RUN_PATH=$ORIGINAL_PATH

bash -n "$SCRIPT"
pass
printf 'PASS: %d checks\n' "$ASSERTIONS"
