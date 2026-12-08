#!/usr/bin/env bash

# Find the largest regular files under one or more roots.

set -euo pipefail

SCRIPT_NAME=${0##*/}
MIN_SIZE=1000M
LIMIT=
LIMIT_SET=false
ALL_USERS=false
ONE_FILE_SYSTEM=false
ROOTS=()

usage() {
    cat <<EOF
Usage: $SCRIPT_NAME [OPTIONS] [--] [ROOT ...]

Find regular files larger than MIN_SIZE and rank them by exact byte size.
Roots default to the current directory. The default owner is the current user.

Options:
  --min-size=SIZE       Match files larger than SIZE (default: 1000M).
                        Bare numbers are bytes; suffixes c, k, M, G, T, and P
                        use find's units.
  --limit=N             Report at most N files (default: unlimited).
  --all-users           Include files owned by any user.
  --one-file-system     Do not cross filesystem boundaries below each root.
  -h, --help            Show this help and exit.
  --                    End options; remaining arguments are roots.

Both --option=value and --option value forms are supported.
The report path is printed before the report contents. Traversal or metadata
errors preserve partial results, mark the report incomplete, and exit nonzero.
No privilege escalation is performed internally.
EOF
}

usage_error() {
    printf 'Error: %s\n' "$1" >&2
    printf "Try '%s --help' for usage.\n" "$SCRIPT_NAME" >&2
    exit 2
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            while [[ $# -gt 0 ]]; do
                ROOTS+=("$1")
                shift
            done
            break
            ;;
        --min-size=*)
            MIN_SIZE=${1#*=}
            shift
            ;;
        --min-size)
            [[ $# -ge 2 ]] || usage_error '--min-size requires a value'
            MIN_SIZE=$2
            shift 2
            ;;
        --limit=*)
            LIMIT=${1#*=}
            LIMIT_SET=true
            shift
            ;;
        --limit)
            [[ $# -ge 2 ]] || usage_error '--limit requires a value'
            LIMIT=$2
            LIMIT_SET=true
            shift 2
            ;;
        --all-users)
            ALL_USERS=true
            shift
            ;;
        --one-file-system)
            ONE_FILE_SYSTEM=true
            shift
            ;;
        -*)
            usage_error "unknown option '$1'"
            ;;
        *)
            ROOTS+=("$1")
            shift
            ;;
    esac
done

[[ $MIN_SIZE =~ ^[0-9]+[ckMGTP]?$ ]] ||
    usage_error "invalid size '$MIN_SIZE'"
if [[ $MIN_SIZE =~ ^[0-9]+$ ]]; then
    FIND_SIZE=${MIN_SIZE}c
else
    FIND_SIZE=$MIN_SIZE
fi
if [[ $LIMIT_SET == true ]]; then
    [[ $LIMIT =~ ^[1-9][0-9]*$ ]] ||
        usage_error "invalid positive integer limit '$LIMIT'"
fi
if [[ ${#ROOTS[@]} -eq 0 ]]; then
    ROOTS=(.)
fi

UNIQUE_ROOTS=()
for ROOT in "${ROOTS[@]}"; do
    [[ -d $ROOT ]] || usage_error "root is not a directory '$ROOT'"
    if [[ $ROOT == -* ]]; then
        ROOT=./$ROOT
    fi
    DUPLICATE=false
    if [[ ${#UNIQUE_ROOTS[@]} -gt 0 ]]; then
        for EXISTING_ROOT in "${UNIQUE_ROOTS[@]}"; do
            if [[ $EXISTING_ROOT == "$ROOT" ]]; then
                DUPLICATE=true
                break
            fi
        done
    fi
    if [[ $DUPLICATE == false ]]; then
        UNIQUE_ROOTS+=("$ROOT")
    fi
done
ROOTS=("${UNIQUE_ROOTS[@]}")

OS=$(uname -s)
if [[ $ALL_USERS == false ]]; then
    CURRENT_USER=$(id -un)
fi

FIND_OPTIONS=(-P)
FIND_EXPRESSION=(-type f -size "+$FIND_SIZE")
if [[ $ONE_FILE_SYSTEM == true ]]; then
    if [[ $OS == Darwin ]]; then
        FIND_OPTIONS+=(-x)
    else
        FIND_EXPRESSION+=(-xdev)
    fi
fi
if [[ $ALL_USERS == false ]]; then
    FIND_EXPRESSION+=(-user "$CURRENT_USER")
fi
FIND_EXPRESSION+=(-print0)

TMP_BASE=${TMPDIR:-/tmp}
TMPSUBDIR=$(mktemp -d "${TMP_BASE%/}/$SCRIPT_NAME.XXXXXXXXXXXX")
TIMESTAMP=$(date +%s)
OUTPUTFILE="$TMPSUBDIR/list_of_large_files__${TIMESTAMP}.txt"
RECORDS="$TMPSUBDIR/records.tsv"
SORTED_RECORDS="$TMPSUBDIR/sorted-records.tsv"
FIND_ERRORS="$TMPSUBDIR/find-errors.txt"
STAT_ERRORS="$TMPSUBDIR/stat-errors.txt"

escape_path() {
    local value=$1
    value=${value//\\/\\\\}
    value=${value//$'\t'/\\t}
    value=${value//$'\r'/\\r}
    value=${value//$'\n'/\\n}
    ESCAPED_PATH=$value
}

stat_file() {
    if [[ $OS == Darwin ]]; then
        stat -f '%z %Sm' -t '%Y-%m-%d %H:%M:%S' -- "$1"
    else
        stat -c '%s %y' -- "$1"
    fi
}

set +e
find "${FIND_OPTIONS[@]}" "${ROOTS[@]}" "${FIND_EXPRESSION[@]}" \
    2>"$FIND_ERRORS" |
while IFS= read -r -d '' FILE; do
    escape_path "$FILE"
    if ! METADATA=$(stat_file "$FILE" 2>>"$STAT_ERRORS"); then
        printf 'stat: %s: unable to read metadata\n' "$ESCAPED_PATH" \
            >>"$STAT_ERRORS"
        continue
    fi
    SIZE=${METADATA%% *}
    MODIFIED=${METADATA#* }
    if [[ ! $SIZE =~ ^[0-9]+$ ]]; then
        printf 'stat: %s: invalid size metadata\n' "$ESCAPED_PATH" \
            >>"$STAT_ERRORS"
        continue
    fi
    printf '%s\t%s\t%s\n' "$SIZE" "$MODIFIED" "$ESCAPED_PATH"
done >"$RECORDS"
PIPE_STATUS=("${PIPESTATUS[@]}")
set -e
FIND_STATUS=${PIPE_STATUS[0]}
WRITER_STATUS=${PIPE_STATUS[1]}

INCOMPLETE=false
if [[ $FIND_STATUS -ne 0 || $WRITER_STATUS -ne 0 ||
      -s $FIND_ERRORS || -s $STAT_ERRORS ]]; then
    INCOMPLETE=true
fi

format_records() {
    awk -F '\t' '
        function human(bytes, units, unit_index) {
            split("B KiB MiB GiB TiB PiB", units, " ")
            unit_index = 1
            while (bytes >= 1024 && unit_index < 6) {
                bytes /= 1024
                unit_index++
            }
            if (unit_index == 1) {
                return sprintf("%d %s", bytes, units[unit_index])
            }
            return sprintf("%.1f %s", bytes, units[unit_index])
        }
        {
            printf "%s\t%s\t%s\t%s\n", $1, human($1), $2, $3
        }
    '
}

{
    printf 'Largest files\n'
    printf 'Generated: %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
    printf 'Roots:'
    printf ' %q' "${ROOTS[@]}"
    printf '\n'
    printf 'Minimum size: greater than %s\n' "$MIN_SIZE"
    if [[ $ALL_USERS == true ]]; then
        printf 'Owner: all users\n'
    else
        printf 'Owner: %s\n' "$CURRENT_USER"
    fi
    if [[ -n $LIMIT ]]; then
        printf 'Result limit: %s\n' "$LIMIT"
    else
        printf 'Result limit: unlimited\n'
    fi
    if [[ $ONE_FILE_SYSTEM == true ]]; then
        printf 'Filesystem scope: stay on each root filesystem\n'
    else
        printf 'Filesystem scope: cross filesystem boundaries\n'
    fi
    if [[ $INCOMPLETE == true ]]; then
        printf 'Status: incomplete\n'
    else
        printf 'Status: complete\n'
    fi
    printf '\nBytes\tSize\tModified\tPath\n'
    if [[ -s $RECORDS ]]; then
        sort -t $'\t' -k1,1nr "$RECORDS" >"$SORTED_RECORDS"
        if [[ -n $LIMIT ]]; then
            head -n "$LIMIT" "$SORTED_RECORDS" | format_records
        else
            format_records <"$SORTED_RECORDS"
        fi
    else
        printf 'No files matched.\n'
    fi
    if [[ $INCOMPLETE == true ]]; then
        printf '\nDiagnostics:\n'
        if [[ -s $FIND_ERRORS ]]; then
            cat "$FIND_ERRORS"
        fi
        if [[ -s $STAT_ERRORS ]]; then
            cat "$STAT_ERRORS"
        fi
        if [[ ! -s $FIND_ERRORS && $FIND_STATUS -ne 0 ]]; then
            printf 'find exited with status %s\n' "$FIND_STATUS"
        fi
        if [[ $WRITER_STATUS -ne 0 ]]; then
            printf 'record writer exited with status %s\n' "$WRITER_STATUS"
        fi
        if [[ $OS == Darwin ]]; then
            printf '%s\n' 'macOS permission or TCC failures may require Full Disk Access for the terminal running this scan.'
        fi
    fi
} >"$OUTPUTFILE"

printf '%s\n' "$OUTPUTFILE"
cat "$OUTPUTFILE"

if [[ $INCOMPLETE == true ]]; then
    if [[ -s $FIND_ERRORS ]]; then
        cat "$FIND_ERRORS" >&2
    fi
    if [[ -s $STAT_ERRORS ]]; then
        cat "$STAT_ERRORS" >&2
    fi
    printf '%s: scan incomplete; partial report preserved at %s\n' \
        "$SCRIPT_NAME" "$OUTPUTFILE" >&2
    if [[ $OS == Darwin ]]; then
        printf '%s\n' \
            'For protected macOS paths, grant the terminal Full Disk Access and rerun.' >&2
    fi
    exit 1
fi
