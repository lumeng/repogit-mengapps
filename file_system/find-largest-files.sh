#!/usr/bin/env bash

# Find the largest regular files under one or more roots.

set -euo pipefail

SCRIPT_NAME=${0##*/}
MIN_SIZE=1000M
LIMIT=
LIMIT_SET=false
DAYS=
DAYS_SET=false
ALL_USERS=false
ONE_FILE_SYSTEM=false
SPOTLIGHT=false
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
  --days=N              Restrict results to the last N days. Exhaustive scans
                        use birth time or modification time on macOS, and
                        modification time elsewhere.
  --spotlight           Use macOS Spotlight size and date-added metadata.
                        Requires --days; faster but non-exhaustive and never
                        falls back to exhaustive traversal automatically.
  --all-users           Include files owned by any user.
  --one-file-system     Do not cross filesystem boundaries below each root.
  -h, --help            Show this help and exit.
  --                    End options; remaining arguments are roots.

Both --option=value and --option value forms are supported.
The report path is printed before the report contents. Traversal or metadata
errors preserve partial results, mark the report incomplete, and exit nonzero.
Spotlight can omit ~/Library, hidden directories, and system paths.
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
        --days=*)
            DAYS=${1#*=}
            DAYS_SET=true
            shift
            ;;
        --days)
            [[ $# -ge 2 ]] || usage_error '--days requires a value'
            DAYS=$2
            DAYS_SET=true
            shift 2
            ;;
        --spotlight)
            SPOTLIGHT=true
            shift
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
if [[ $DAYS_SET == true ]]; then
    [[ $DAYS =~ ^[1-9][0-9]*$ ]] ||
        usage_error "invalid positive integer days '$DAYS'"
fi
if [[ $SPOTLIGHT == true && $DAYS_SET == false ]]; then
    usage_error '--spotlight requires --days=N'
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
if [[ $SPOTLIGHT == true && $OS != Darwin ]]; then
    usage_error '--spotlight is available only on macOS'
fi
if [[ $ALL_USERS == false ]]; then
    CURRENT_USER=$(id -un)
    CURRENT_UID=$(id -u)
fi

FIND_OPTIONS=(-P)
FIND_EXPRESSION=(-type f -size "+$FIND_SIZE")
RECENCY_DESCRIPTION='all modification times'
if [[ $DAYS_SET == true ]]; then
    if [[ $SPOTLIGHT == true ]]; then
        RECENCY_DESCRIPTION="Spotlight date added within $DAYS days"
    elif [[ $OS == Darwin ]]; then
        FIND_EXPRESSION+=( \( -Btime "-$DAYS" -o -mtime "-$DAYS" \) )
        RECENCY_DESCRIPTION="birth or modification time within $DAYS days"
    else
        FIND_EXPRESSION+=(-mtime "-$DAYS")
        RECENCY_DESCRIPTION="modification time within $DAYS days; birth-time matching unavailable"
    fi
fi
if [[ $ONE_FILE_SYSTEM == true && $SPOTLIGHT == false ]]; then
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

if [[ $SPOTLIGHT == true ]]; then
    case $MIN_SIZE in
        *c) SIZE_NUMBER=${MIN_SIZE%c}; SIZE_MULTIPLIER=1 ;;
        *k) SIZE_NUMBER=${MIN_SIZE%k}; SIZE_MULTIPLIER=1024 ;;
        *M) SIZE_NUMBER=${MIN_SIZE%M}; SIZE_MULTIPLIER=1048576 ;;
        *G) SIZE_NUMBER=${MIN_SIZE%G}; SIZE_MULTIPLIER=1073741824 ;;
        *T) SIZE_NUMBER=${MIN_SIZE%T}; SIZE_MULTIPLIER=1099511627776 ;;
        *P) SIZE_NUMBER=${MIN_SIZE%P}; SIZE_MULTIPLIER=1125899906842624 ;;
        *) SIZE_NUMBER=$MIN_SIZE; SIZE_MULTIPLIER=1 ;;
    esac
    while [[ ${#SIZE_NUMBER} -gt 1 && ${SIZE_NUMBER#0} != "$SIZE_NUMBER" ]]; do
        SIZE_NUMBER=${SIZE_NUMBER#0}
    done
    MAX_SIZE_NUMBER=$((9223372036854775807 / SIZE_MULTIPLIER))
    if [[ ${#SIZE_NUMBER} -gt ${#MAX_SIZE_NUMBER} ||
          ( ${#SIZE_NUMBER} -eq ${#MAX_SIZE_NUMBER} &&
            $SIZE_NUMBER > $MAX_SIZE_NUMBER ) ]]; then
        usage_error "size is too large '$MIN_SIZE'"
    fi
    MIN_BYTES=$((10#$SIZE_NUMBER * SIZE_MULTIPLIER))
    SPOTLIGHT_QUERY="kMDItemFSSize > $MIN_BYTES && kMDItemDateAdded > \$time.today(-$DAYS)"
    SPOTLIGHT_WARNING='Spotlight is non-exhaustive: results can omit ~/Library, hidden directories, and system paths.'
fi

TMP_BASE=${TMPDIR:-/tmp}
TMPSUBDIR=$(mktemp -d "${TMP_BASE%/}/$SCRIPT_NAME.XXXXXXXXXXXX")
TIMESTAMP=$(date +%s)
OUTPUTFILE="$TMPSUBDIR/list_of_large_files__${TIMESTAMP}.txt"
RECORDS="$TMPSUBDIR/records.tsv"
DEDUPED_RECORDS="$TMPSUBDIR/deduped-records.tsv"
SORTED_RECORDS="$TMPSUBDIR/sorted-records.tsv"
DISCOVERY_ERRORS="$TMPSUBDIR/discovery-errors.txt"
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
        stat -f '%z %u %d %Sm' -t '%Y-%m-%d %H:%M:%S' -- "$1"
    else
        stat -c '%s %u %d %y' -- "$1"
    fi
}

stat_device() {
    if [[ $OS == Darwin ]]; then
        stat -f '%d' -- "$1"
    else
        stat -c '%d' -- "$1"
    fi
}

write_record() {
    local file=$1
    local required_device=$2
    local metadata remainder size owner_uid device modified
    if [[ $SPOTLIGHT == true && ( ! -f $file || -L $file ) ]]; then
        return 0
    fi
    escape_path "$file"
    if ! metadata=$(stat_file "$file" 2>>"$STAT_ERRORS"); then
        printf 'stat: %s: unable to read metadata\n' "$ESCAPED_PATH" \
            >>"$STAT_ERRORS"
        return 0
    fi
    remainder=$metadata
    size=${remainder%% *}
    remainder=${remainder#* }
    owner_uid=${remainder%% *}
    remainder=${remainder#* }
    device=${remainder%% *}
    modified=${remainder#* }
    if [[ ! $size =~ ^[0-9]+$ || ! $owner_uid =~ ^[0-9]+$ ||
          ! $device =~ ^[0-9]+$ ]]; then
        printf 'stat: %s: invalid metadata\n' "$ESCAPED_PATH" \
            >>"$STAT_ERRORS"
        return 0
    fi
    if [[ $SPOTLIGHT == true && $ALL_USERS == false &&
          $owner_uid != "$CURRENT_UID" ]]; then
        return 0
    fi
    if [[ $SPOTLIGHT == true && $ONE_FILE_SYSTEM == true &&
          $device != "$required_device" ]]; then
        return 0
    fi
    printf '%s\t%s\t%s\n' "$size" "$modified" "$ESCAPED_PATH"
}

set +e
DISCOVERY_STATUS=0
WRITER_STATUS=0
if [[ $SPOTLIGHT == true ]]; then
    : >"$RECORDS"
    for ROOT in "${ROOTS[@]}"; do
        ROOT_DEVICE=
        if [[ $ONE_FILE_SYSTEM == true ]]; then
            if ! ROOT_DEVICE=$(stat_device "$ROOT" 2>>"$DISCOVERY_ERRORS"); then
                escape_path "$ROOT"
                printf 'stat: %s: unable to determine root filesystem\n' \
                    "$ESCAPED_PATH" >>"$DISCOVERY_ERRORS"
                DISCOVERY_STATUS=1
                continue
            fi
        fi
        mdfind -0 -onlyin "$ROOT" "$SPOTLIGHT_QUERY" \
            2>>"$DISCOVERY_ERRORS" |
        while IFS= read -r -d '' FILE; do
            write_record "$FILE" "$ROOT_DEVICE"
        done >>"$RECORDS"
        PIPE_STATUS=("${PIPESTATUS[@]}")
        if [[ ${PIPE_STATUS[0]} -ne 0 ]]; then
            DISCOVERY_STATUS=1
        fi
        if [[ ${PIPE_STATUS[1]} -ne 0 ]]; then
            WRITER_STATUS=1
        fi
    done
else
    find "${FIND_OPTIONS[@]}" "${ROOTS[@]}" "${FIND_EXPRESSION[@]}" \
        2>"$DISCOVERY_ERRORS" |
    while IFS= read -r -d '' FILE; do
        write_record "$FILE" ''
    done >"$RECORDS"
    PIPE_STATUS=("${PIPESTATUS[@]}")
    DISCOVERY_STATUS=${PIPE_STATUS[0]}
    WRITER_STATUS=${PIPE_STATUS[1]}
fi
set -e

INCOMPLETE=false
if [[ $DISCOVERY_STATUS -ne 0 || $WRITER_STATUS -ne 0 ||
      -s $DISCOVERY_ERRORS || -s $STAT_ERRORS ]]; then
    INCOMPLETE=true
fi

RECORDS_FOR_REPORT=$RECORDS
if [[ $SPOTLIGHT == true && -s $RECORDS ]]; then
    awk -F '\t' '!seen[$3]++' "$RECORDS" >"$DEDUPED_RECORDS"
    RECORDS_FOR_REPORT=$DEDUPED_RECORDS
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
    if [[ $SPOTLIGHT == true ]]; then
        printf 'Discovery: Spotlight (non-exhaustive)\n'
        printf 'Warning: %s\n' "$SPOTLIGHT_WARNING"
    else
        printf 'Discovery: exhaustive\n'
    fi
    printf 'Roots:'
    printf ' %q' "${ROOTS[@]}"
    printf '\n'
    printf 'Minimum size: greater than %s\n' "$MIN_SIZE"
    printf 'Recency: %s\n' "$RECENCY_DESCRIPTION"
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
    if [[ -s $RECORDS_FOR_REPORT ]]; then
        sort -t $'\t' -k1,1nr "$RECORDS_FOR_REPORT" >"$SORTED_RECORDS"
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
        if [[ -s $DISCOVERY_ERRORS ]]; then
            cat "$DISCOVERY_ERRORS"
        fi
        if [[ -s $STAT_ERRORS ]]; then
            cat "$STAT_ERRORS"
        fi
        if [[ ! -s $DISCOVERY_ERRORS && $DISCOVERY_STATUS -ne 0 ]]; then
            printf 'discovery command exited with status %s\n' \
                "$DISCOVERY_STATUS"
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

if [[ $SPOTLIGHT == true ]]; then
    printf '%s: %s\n' "$SCRIPT_NAME" "$SPOTLIGHT_WARNING" >&2
elif [[ $DAYS_SET == true && $OS != Darwin ]]; then
    printf '%s\n' \
        "$SCRIPT_NAME: birth-time filtering is unavailable on this platform; using modification time only." >&2
fi

if [[ $INCOMPLETE == true ]]; then
    if [[ -s $DISCOVERY_ERRORS ]]; then
        cat "$DISCOVERY_ERRORS" >&2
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
