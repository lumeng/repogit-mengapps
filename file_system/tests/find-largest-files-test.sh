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
FIND_LOG="$FIXTURE/find-arguments.txt"
VISIBLE_FILE="$FIXTURE/visible file"
mkdir -p "$REPORT_TMP" "$ROOT_A" "$ROOT_B" "$FIXTURE/-dash" \
    "$STUBS" "$FAILING_STUBS"
export FIND_LOG VISIBLE_FILE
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

bash -n "$SCRIPT"
pass
printf 'PASS: %d checks\n' "$ASSERTIONS"
