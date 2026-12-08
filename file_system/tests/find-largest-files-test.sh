#!/usr/bin/env bash

set -euo pipefail

TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT="$TEST_DIR/../find-largest-files.sh"
ORIGINAL_PATH=$PATH
FIXTURE=$(mktemp -d "${TMPDIR:-/tmp}/find-largest-files-test.XXXXXXXXXXXX")
REPORT_TMP="$FIXTURE/reports"
ROOT_A="$FIXTURE/root one"
ROOT_B="$FIXTURE/root-two"
STUBS="$FIXTURE/stubs"
FAILING_STUBS="$FIXTURE/failing-stubs"
SPOTLIGHT_STUBS="$FIXTURE/spotlight-stubs"
FALLBACK_STUBS="$FIXTURE/fallback-stubs"
RECENCY_ROOT="$FIXTURE/recency-root"
SPOTLIGHT_ROOT="$FIXTURE/spotlight root"
FIND_LOG="$FIXTURE/find-arguments.txt"
MDFIND_LOG="$FIXTURE/mdfind-arguments.txt"
FALLBACK_LOG="$FIXTURE/fallback-called.txt"
VISIBLE_FILE="$FIXTURE/visible file"
OLD_MTIME_FILE="$RECENCY_ROOT/old-mtime"
SPOTLIGHT_FILE_ONE="$SPOTLIGHT_ROOT/large * file.jpg"
SPOTLIGHT_FILE_TWO="$SPOTLIGHT_ROOT/added file"
mkdir -p "$REPORT_TMP" "$ROOT_A" "$ROOT_B" "$FIXTURE/-dash" \
    "$STUBS" "$FAILING_STUBS" "$SPOTLIGHT_STUBS" "$FALLBACK_STUBS" \
    "$RECENCY_ROOT" "$SPOTLIGHT_ROOT"
export FIND_LOG MDFIND_LOG FALLBACK_LOG VISIBLE_FILE SPOTLIGHT_FILE_ONE
export SPOTLIGHT_FILE_TWO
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
        *) fail "$3 (missing '$2')" ;;
    esac
}

assert_not_contains() {
    case "$1" in
        *"$2"*) fail "$3 (unexpected '$2')" ;;
        *) pass ;;
    esac
}

make_file() {
    dd if=/dev/zero of="$2" bs=1 count="$1" 2>/dev/null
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

make_file 200 "$ROOT_A/large * file.jpg"
make_file 100 "$ROOT_A/not-large"
make_file 250 "$ROOT_B/.hidden"
make_file 101 "$ROOT_B/-leading"
make_file 150 "$FIXTURE/-dash/root file"
printf 'visible' >"$VISIBLE_FILE"

run_script --help
assert_equal "$STATUS" 0 '--help should succeed'
assert_contains "$STDOUT" 'Usage:' '--help should print usage'
assert_contains "$STDOUT" 'default: 1000M' '--help should document the default'

run_script --min-size=100 --all-users --one-file-system "$ROOT_A" "$ROOT_B" "$ROOT_A"
assert_equal "$STATUS" 0 'exhaustive scan should succeed'
read_report
case ${REPORT##*/} in
    list_of_large_files__*.txt) pass ;;
    *) fail 'unexpected report filename' ;;
esac
assert_contains "$REPORT_TEXT" 'Status: complete' 'scan should be complete'
assert_contains "$REPORT_TEXT" 'large * file.jpg' 'spaces and globs should survive'
assert_contains "$REPORT_TEXT" '.hidden' 'hidden files should be included'
assert_contains "$REPORT_TEXT" '-leading' 'leading dashes should survive'
assert_not_contains "$REPORT_TEXT" 'not-large' 'threshold must be strict'
SIZES=$(awk -F '\t' '$1 ~ /^[0-9]+$/ {print $1}' "$REPORT" | paste -sd, -)
assert_equal "$SIZES" '250,200,101' 'files should sort by exact bytes descending'
ROWS=$(awk -F '\t' '$1 ~ /^[0-9]+$/ {count++} END {print count+0}' "$REPORT")
assert_equal "$ROWS" 3 'duplicate roots should not duplicate rows'
assert_contains "$REPORT_TEXT" $'250\t250 B' 'human-readable size should be present'

run_script --min-size 100 --limit 2 "$ROOT_A" "$ROOT_B"
assert_equal "$STATUS" 0 'separate option values should work'
read_report
SIZES=$(awk -F '\t' '$1 ~ /^[0-9]+$/ {print $1}' "$REPORT" | paste -sd, -)
assert_equal "$SIZES" '250,200' 'limit should retain the largest files'
assert_contains "$REPORT_TEXT" "Owner: $(id -un)" 'default owner should be current user'

run_script --min-size=100 --all-users -- -dash
assert_equal "$STATUS" 0 'leading-dash root should work after --'
read_report
assert_contains "$REPORT_TEXT" './-dash/root file' 'leading-dash root should be safe'

run_script --min-size=1000 --all-users "$ROOT_A"
assert_equal "$STATUS" 0 'no-match scan should succeed'
read_report
assert_contains "$REPORT_TEXT" 'No files matched.' 'no-match report should be explicit'

cat >"$STUBS/find" <<'EOF'
#!/usr/bin/env bash
printf '<%s>\n' "$@" >"${FIND_LOG:?}"
exit 0
EOF
chmod +x "$STUBS/find"
RUN_PATH="$STUBS:$ORIGINAL_PATH"
run_script
assert_equal "$STATUS" 0 'stubbed default scan should succeed'
FIND_ARGUMENTS=$(cat "$FIND_LOG")
assert_contains "$FIND_ARGUMENTS" '<.>' 'default root should be current directory'
assert_contains "$FIND_ARGUMENTS" '<+1000M>' 'default size should be 1000M'
assert_contains "$FIND_ARGUMENTS" '<-user>' 'default scan should filter by owner'
assert_not_contains "$FIND_ARGUMENTS" '<-x>' 'default scan should cross filesystems'

run_script --all-users --one-file-system --min-size=1 .
assert_equal "$STATUS" 0 'stubbed option scan should succeed'
FIND_ARGUMENTS=$(cat "$FIND_LOG")
assert_not_contains "$FIND_ARGUMENTS" '<-user>' '--all-users should remove owner filter'
assert_contains "$FIND_ARGUMENTS" '<+1c>' 'bare size should mean bytes'
if [[ $(uname -s) == Darwin ]]; then
    assert_contains "$FIND_ARGUMENTS" '<-x>' 'macOS should use native find -x'
else
    assert_contains "$FIND_ARGUMENTS" '<-xdev>' 'GNU find should use -xdev'
fi

cat >"$STUBS/uname" <<'EOF'
#!/usr/bin/env bash
printf 'Linux\n'
EOF
chmod +x "$STUBS/uname"
run_script --all-users --one-file-system .
assert_equal "$STATUS" 0 'non-Darwin command selection should succeed'
FIND_ARGUMENTS=$(cat "$FIND_LOG")
assert_contains "$FIND_ARGUMENTS" '<-xdev>' 'non-Darwin should use -xdev'
RUN_PATH=$ORIGINAL_PATH

cat >"$FAILING_STUBS/find" <<'EOF'
#!/usr/bin/env bash
printf '%s\0' "${VISIBLE_FILE:?}"
printf 'find: protected path: Permission denied\n' >&2
exit 1
EOF
chmod +x "$FAILING_STUBS/find"
RUN_PATH="$FAILING_STUBS:$ORIGINAL_PATH"
run_script --all-users .
assert_equal "$STATUS" 1 'traversal failure should return nonzero'
read_report
assert_contains "$REPORT_TEXT" 'Status: incomplete' 'partial report should be marked'
assert_contains "$REPORT_TEXT" 'visible file' 'partial report should retain found files'
assert_contains "$STDERR" 'Permission denied' 'traversal diagnostics should reach stderr'
if [[ $(uname -s) == Darwin ]]; then
    assert_contains "$STDERR" 'Full Disk Access' 'macOS failure should mention FDA'
fi
RUN_PATH=$ORIGINAL_PATH

assert_usage_error --unknown
assert_usage_error --min-size=
assert_usage_error --min-size=10X
assert_usage_error --limit=0
assert_usage_error --limit=abc
assert_usage_error --limit=
assert_usage_error --limit ''
assert_usage_error --limit
assert_usage_error does-not-exist

make_file 160 "$OLD_MTIME_FILE"
make_file 170 "$RECENCY_ROOT/recent"
touch -mt 200001010000 "$OLD_MTIME_FILE"
if [[ $(uname -s) == Darwin ]]; then
    command -v SetFile >/dev/null || fail 'SetFile is required for the birth-time fixture'
    SetFile -d "$(date '+%m/%d/%Y %H:%M')" "$OLD_MTIME_FILE"
fi
run_script --min-size=100 --days 14 --all-users "$RECENCY_ROOT"
assert_equal "$STATUS" 0 'recent exhaustive scan should succeed'
read_report
assert_contains "$REPORT_TEXT" 'recent' 'recent file should be included'
if [[ $(uname -s) == Darwin ]]; then
    assert_contains "$REPORT_TEXT" 'old-mtime' 'recent birth time should match despite old mtime'
    assert_contains "$REPORT_TEXT" 'birth or modification time within 14 days' 'macOS recency should be disclosed'
else
    assert_not_contains "$REPORT_TEXT" 'old-mtime' 'non-Darwin should use mtime only'
    assert_contains "$STDERR" 'modification time only' 'non-Darwin recency limitation should be disclosed'
fi

RUN_PATH="$STUBS:$ORIGINAL_PATH"
run_script --all-users --days=14 .
assert_equal "$STATUS" 0 'non-Darwin recency command selection should succeed'
FIND_ARGUMENTS=$(cat "$FIND_LOG")
assert_contains "$FIND_ARGUMENTS" '<-mtime>' 'non-Darwin should filter by mtime'
assert_contains "$FIND_ARGUMENTS" '<-14>' 'recency interval should reach find'
assert_not_contains "$FIND_ARGUMENTS" '<-Btime>' 'non-Darwin should not use BSD birth-time predicate'
assert_contains "$STDERR" 'modification time only' 'non-Darwin should explain missing birth-time filter'

cat >"$STUBS/uname" <<'EOF'
#!/usr/bin/env bash
printf 'Darwin\n'
EOF
chmod +x "$STUBS/uname"
run_script --all-users --days=14 .
assert_equal "$STATUS" 0 'macOS recency command selection should succeed'
FIND_ARGUMENTS=$(cat "$FIND_LOG")
assert_contains "$FIND_ARGUMENTS" '<-Btime>' 'macOS should filter by birth time'
assert_contains "$FIND_ARGUMENTS" '<-mtime>' 'macOS should also filter by mtime'
assert_contains "$FIND_ARGUMENTS" '<-o>' 'macOS recency predicates should be ORed'
assert_usage_error --spotlight

cat >"$STUBS/uname" <<'EOF'
#!/usr/bin/env bash
printf 'Linux\n'
EOF
chmod +x "$STUBS/uname"
assert_usage_error --spotlight --days=14
RUN_PATH=$ORIGINAL_PATH

make_file 200 "$SPOTLIGHT_FILE_ONE"
make_file 180 "$SPOTLIGHT_FILE_TWO"
cat >"$SPOTLIGHT_STUBS/mdfind" <<'EOF'
#!/usr/bin/env bash
printf '<%s>\n' "$@" >"${MDFIND_LOG:?}"
printf '%s\0' "${SPOTLIGHT_FILE_ONE:?}" "${SPOTLIGHT_FILE_TWO:?}" \
    "$SPOTLIGHT_FILE_ONE"
EOF
chmod +x "$SPOTLIGHT_STUBS/mdfind"
RUN_PATH="$SPOTLIGHT_STUBS:$ORIGINAL_PATH"
run_script --min-size=100 --days=14 --limit=1 --one-file-system \
    --spotlight "$SPOTLIGHT_ROOT"
assert_equal "$STATUS" 0 'stubbed Spotlight scan should succeed'
read_report
MDFIND_ARGUMENTS=$(cat "$MDFIND_LOG")
assert_contains "$MDFIND_ARGUMENTS" '<-0>' 'Spotlight should request NUL output'
assert_contains "$MDFIND_ARGUMENTS" '<-onlyin>' 'Spotlight should scope the root'
assert_contains "$MDFIND_ARGUMENTS" "kMDItemFSSize > 100" 'Spotlight should query bytes'
assert_contains "$MDFIND_ARGUMENTS" '$time.today(-14)' 'Spotlight should query date added'
assert_contains "$REPORT_TEXT" 'Discovery: Spotlight (non-exhaustive)' 'Spotlight report should be labelled'
assert_contains "$REPORT_TEXT" 'Status: complete' 'Spotlight scan should be complete'
assert_contains "$STDERR" 'non-exhaustive' 'Spotlight warning should reach stderr'
ROWS=$(awk -F '\t' '$1 ~ /^[0-9]+$/ {count++} END {print count+0}' "$REPORT")
assert_equal "$ROWS" 1 'Spotlight should honor the result limit'
assert_contains "$REPORT_TEXT" 'large * file.jpg' 'Spotlight should retain the largest file'

run_script --min-size=010 --days=14 --spotlight --all-users "$SPOTLIGHT_ROOT"
assert_equal "$STATUS" 0 'unlimited Spotlight scan should succeed'
read_report
MDFIND_ARGUMENTS=$(cat "$MDFIND_LOG")
assert_contains "$MDFIND_ARGUMENTS" 'kMDItemFSSize > 10' 'zero-padded size should parse as decimal'
ROWS=$(awk -F '\t' '$1 ~ /^[0-9]+$/ {count++} END {print count+0}' "$REPORT")
assert_equal "$ROWS" 2 'Spotlight duplicate paths should be deduplicated'
SIZES=$(awk -F '\t' '$1 ~ /^[0-9]+$/ {print $1}' "$REPORT" | paste -sd, -)
assert_equal "$SIZES" '200,180' 'Spotlight records should sort by exact bytes'
run_script --min-size=08 --days=14 --limit=1 --spotlight --all-users "$SPOTLIGHT_ROOT"
assert_equal "$STATUS" 0 'zero-padded eight should not trigger octal parsing'
MDFIND_ARGUMENTS=$(cat "$MDFIND_LOG")
assert_contains "$MDFIND_ARGUMENTS" 'kMDItemFSSize > 8' 'zero-padded eight should remain eight'
RUN_PATH=$ORIGINAL_PATH

cat >"$FALLBACK_STUBS/mdfind" <<'EOF'
#!/usr/bin/env bash
printf '%s\0' "${SPOTLIGHT_FILE_ONE:?}"
printf 'mdfind: index unavailable\n' >&2
exit 1
EOF
cat >"$FALLBACK_STUBS/find" <<'EOF'
#!/usr/bin/env bash
printf 'called\n' >>"${FALLBACK_LOG:?}"
exit 0
EOF
chmod +x "$FALLBACK_STUBS/mdfind" "$FALLBACK_STUBS/find"
RUN_PATH="$FALLBACK_STUBS:$ORIGINAL_PATH"
run_script --min-size=100 --days=14 --spotlight --all-users "$SPOTLIGHT_ROOT"
assert_equal "$STATUS" 1 'Spotlight failure should return nonzero'
read_report
assert_contains "$REPORT_TEXT" 'Status: incomplete' 'Spotlight partial report should be incomplete'
assert_contains "$REPORT_TEXT" 'large * file.jpg' 'Spotlight partial results should be retained'
assert_contains "$STDERR" 'index unavailable' 'Spotlight error should reach stderr'
if [[ -e $FALLBACK_LOG ]]; then
    fail 'Spotlight failure silently fell back to find'
else
    pass
fi
RUN_PATH=$ORIGINAL_PATH

assert_usage_error --days=
assert_usage_error --days ''
assert_usage_error --days=0
assert_usage_error --days=abc
assert_usage_error --spotlight --days=14 \
    --min-size=18446744073709551616 "$SPOTLIGHT_ROOT"

bash -n "$SCRIPT"
pass
printf 'PASS: %d checks\n' "$ASSERTIONS"
