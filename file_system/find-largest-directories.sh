#!/usr/bin/env bash

# Find the largest directories under one or more roots.

set -euo pipefail

SCRIPT_NAME=${0##*/}
DEPTH=1
LIMIT=100
LIMIT_SET=false
ONE_FILE_SYSTEM=false
THRESHOLD=100
EXTENSIONS="bmp,gif,ico,jpeg,jpg,png,svg,tif,tiff,webp"
SEARCH_IMAGES=false
CHECK_SNAPSHOTS=false
ROOTS=()

usage() {
    cat <<EOF
Usage: $SCRIPT_NAME [OPTIONS] [--] [ROOT ...]

Rank directories by current allocated disk usage. Roots default to the current
directory. Historical growth is not measured.

Options:
  --depth=N            Include directories through depth N (default: 1).
  --limit=N            Report at most N directory rows (default: 100).
  --one-file-system    Do not cross filesystem boundaries below each root.
  --check-snapshots    Run read-only APFS and data-volume diagnostics before
                        directory traversal (macOS only).
  --search-images      Also count immediate image files in each directory.
  --threshold=N        Report directories with at least N images (default: 100).
  --extensions=LIST    Comma-separated image extensions.
                        Default: bmp,gif,ico,jpeg,jpg,png,svg,tif,tiff,webp
  -h, --help           Show this help and exit.
  --                   End options; remaining arguments are roots.

Both --option=value and --option value forms are supported.
The report path is printed before the report contents. Traversal errors preserve
partial results, mark the report incomplete, and exit nonzero. No privilege
escalation is performed internally.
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
        --depth=*)
            DEPTH=${1#*=}
            shift
            ;;
        --depth)
            [[ $# -ge 2 ]] || usage_error '--depth requires a value'
            DEPTH=$2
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
        --one-file-system)
            ONE_FILE_SYSTEM=true
            shift
            ;;
        --check-snapshots)
            CHECK_SNAPSHOTS=true
            shift
            ;;
        --search-images)
            SEARCH_IMAGES=true
            shift
            ;;
        --threshold=*)
            THRESHOLD=${1#*=}
            shift
            ;;
        --threshold)
            [[ $# -ge 2 ]] || usage_error '--threshold requires a value'
            THRESHOLD=$2
            shift 2
            ;;
        --extensions=*)
            EXTENSIONS=${1#*=}
            shift
            ;;
        --extensions)
            [[ $# -ge 2 ]] || usage_error '--extensions requires a value'
            EXTENSIONS=$2
            shift 2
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

[[ $DEPTH =~ ^[0-9]+$ ]] || usage_error "invalid nonnegative depth '$DEPTH'"
if [[ $LIMIT_SET == true ]]; then
    [[ $LIMIT =~ ^[1-9][0-9]*$ ]] ||
        usage_error "invalid positive integer limit '$LIMIT'"
fi
[[ $THRESHOLD =~ ^[1-9][0-9]*$ ]] ||
    usage_error "invalid positive integer threshold '$THRESHOLD'"
[[ -n $EXTENSIONS ]] || usage_error 'image extension list cannot be empty'
IFS=',' read -r -a EXT_ARRAY <<<"$EXTENSIONS"
IMAGE_EXPRESSION=()
for EXT in "${EXT_ARRAY[@]}"; do
    [[ $EXT =~ ^[A-Za-z0-9]+$ ]] ||
        usage_error "invalid image extension '$EXT'"
    if [[ ${#IMAGE_EXPRESSION[@]} -eq 0 ]]; then
        IMAGE_EXPRESSION+=(-iname "*.$EXT")
    else
        IMAGE_EXPRESSION+=(-o -iname "*.$EXT")
    fi
done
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
if [[ $CHECK_SNAPSHOTS == true && $OS != Darwin ]]; then
    usage_error '--check-snapshots is available only on macOS'
fi

TMP_BASE=${TMPDIR:-/tmp}
TMPSUBDIR=$(mktemp -d "${TMP_BASE%/}/$SCRIPT_NAME.XXXXXXXXXXXX")
TIMESTAMP=$(date +%s)
OUTPUTFILE="$TMPSUBDIR/list_of_large_directories__${TIMESTAMP}.txt"
RAW_RECORDS="$TMPSUBDIR/raw-du-records.tsv"
RECORDS="$TMPSUBDIR/directory-records.tsv"
SORTED_RECORDS="$TMPSUBDIR/sorted-directory-records.tsv"
DU_ERRORS="$TMPSUBDIR/du-errors.txt"
IMAGE_ERRORS="$TMPSUBDIR/image-errors.txt"
IMAGE_RESULTS="$TMPSUBDIR/image-results.txt"
SNAPSHOT_REPORT="$TMPSUBDIR/snapshot-diagnostics.txt"
SNAPSHOT_ERRORS="$TMPSUBDIR/snapshot-errors.txt"

escape_path() {
    local value=$1
    value=${value//\\/\\\\}
    value=${value//$'\t'/\\t}
    value=${value//$'\r'/\\r}
    value=${value//$'\n'/\\n}
    ESCAPED_PATH=$value
}

SNAPSHOT_STATUS=0
run_snapshot_command() {
    local label=$1
    local output status
    shift
    printf '## %s\n' "$label" >>"$SNAPSHOT_REPORT"
    printf 'Command:' >>"$SNAPSHOT_REPORT"
    printf ' %q' "$@" >>"$SNAPSHOT_REPORT"
    printf '\n' >>"$SNAPSHOT_REPORT"
    if output=$("$@" 2>&1); then
        status=0
    else
        status=$?
    fi
    if [[ -n $output ]]; then
        printf '%s\n' "$output" >>"$SNAPSHOT_REPORT"
    fi
    printf 'Exit status: %s\n\n' "$status" >>"$SNAPSHOT_REPORT"
    if [[ $status -ne 0 ]]; then
        SNAPSHOT_STATUS=1
        printf '%s (exit %s):\n%s\n' "$label" "$status" "$output" \
            >>"$SNAPSHOT_ERRORS"
    fi
}

if [[ $CHECK_SNAPSHOTS == true ]]; then
    : >"$SNAPSHOT_REPORT"
    : >"$SNAPSHOT_ERRORS"
    run_snapshot_command 'Data volume free space' \
        df -h /System/Volumes/Data
    run_snapshot_command 'Time Machine local snapshots' \
        tmutil listlocalsnapshots /
    run_snapshot_command 'APFS snapshots on the data volume' \
        diskutil apfs listSnapshots /System/Volumes/Data
fi

DU_OPTIONS=(-k -d "$DEPTH")
if [[ $ONE_FILE_SYSTEM == true ]]; then
    DU_OPTIONS+=(-x)
fi

set +e
du "${DU_OPTIONS[@]}" "${ROOTS[@]}" >"$RAW_RECORDS" 2>"$DU_ERRORS"
DU_STATUS=$?
while IFS=$'\t' read -r SIZE DIR_PATH; do
    if [[ ! $SIZE =~ ^[0-9]+$ ]]; then
        printf 'du: invalid size record: %s\n' "$SIZE" >>"$DU_ERRORS"
        continue
    fi
    escape_path "$DIR_PATH"
    printf '%s\t%s\n' "$SIZE" "$ESCAPED_PATH"
done <"$RAW_RECORDS" >"$RECORDS"
WRITER_STATUS=$?
set -e

IMAGE_STATUS=0
IMAGE_WRITER_STATUS=0
if [[ $SEARCH_IMAGES == true ]]; then
    FIND_OPTIONS=(-P)
    FIND_EXPRESSION=()
    if [[ $ONE_FILE_SYSTEM == true ]]; then
        if [[ $OS == Darwin ]]; then
            FIND_OPTIONS+=(-x)
        else
            FIND_EXPRESSION+=(-xdev)
        fi
    fi
    FIND_EXPRESSION+=(-type f \( "${IMAGE_EXPRESSION[@]}" \) -print0)
    set +e
    find "${FIND_OPTIONS[@]}" "${ROOTS[@]}" "${FIND_EXPRESSION[@]}" \
        2>"$IMAGE_ERRORS" |
    while IFS= read -r -d '' FILE; do
        escape_path "$FILE"
        printf '%s\n' "$ESCAPED_PATH"
    done |
    sort -u |
    awk -v threshold="$THRESHOLD" '
        {
            directory = $0
            sub(/\/[^\/]*$/, "", directory)
            if (directory == $0) {
                directory = "."
            }
            if (directory == "") {
                directory = "/"
            }
            if (directory == previous) {
                count++
            } else {
                if (previous != "" && count >= threshold) {
                    printf "%s\t%s image files\n", previous, count
                }
                previous = directory
                count = 1
            }
        }
        END {
            if (previous != "" && count >= threshold) {
                printf "%s\t%s image files\n", previous, count
            }
        }
    ' >"$IMAGE_RESULTS"
    PIPE_STATUS=("${PIPESTATUS[@]}")
    IMAGE_STATUS=${PIPE_STATUS[0]}
    IMAGE_WRITER_STATUS=0
    if [[ ${PIPE_STATUS[1]} -ne 0 || ${PIPE_STATUS[2]} -ne 0 ||
          ${PIPE_STATUS[3]} -ne 0 ]]; then
        IMAGE_WRITER_STATUS=1
    fi
    set -e
fi

INCOMPLETE=false
if [[ $DU_STATUS -ne 0 || $WRITER_STATUS -ne 0 ||
      $IMAGE_STATUS -ne 0 || $IMAGE_WRITER_STATUS -ne 0 ||
      $SNAPSHOT_STATUS -ne 0 || -s $DU_ERRORS || -s $IMAGE_ERRORS ||
      -s $SNAPSHOT_ERRORS ]]; then
    INCOMPLETE=true
fi

format_records() {
    awk -F '\t' '
        function human(kib, units, unit_index) {
            split("B KiB MiB GiB TiB PiB", units, " ")
            unit_index = 2
            while (kib >= 1024 && unit_index < 6) {
                kib /= 1024
                unit_index++
            }
            if (unit_index == 2) {
                return sprintf("%d %s", kib, units[unit_index])
            }
            return sprintf("%.1f %s", kib, units[unit_index])
        }
        {
            printf "%s\t%s\t%s\n", $1, human($1), $2
        }
    '
}

{
    printf 'Largest directories\n'
    printf 'Generated: %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
    printf 'Roots:'
    printf ' %q' "${ROOTS[@]}"
    printf '\n'
    printf 'Depth: %s\n' "$DEPTH"
    printf 'Result limit: %s\n' "$LIMIT"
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
    if [[ $CHECK_SNAPSHOTS == true ]]; then
        printf '\nSnapshot diagnostics:\n'
        cat "$SNAPSHOT_REPORT"
    fi
    printf '\nKiB\tSize\tPath\n'
    if [[ -s $RECORDS ]]; then
        sort -t $'\t' -k1,1nr "$RECORDS" >"$SORTED_RECORDS"
        head -n "$LIMIT" "$SORTED_RECORDS" | format_records
    else
        printf 'No directories matched.\n'
    fi
    if [[ $SEARCH_IMAGES == true ]]; then
        printf '\nDirectories with at least %s image files:\n' "$THRESHOLD"
        if [[ -s $IMAGE_RESULTS ]]; then
            cat "$IMAGE_RESULTS"
        else
            printf 'No directories matched.\n'
        fi
    fi
    if [[ $INCOMPLETE == true ]]; then
        printf '\nDiagnostics:\n'
        if [[ -s $SNAPSHOT_ERRORS ]]; then
            cat "$SNAPSHOT_ERRORS"
        fi
        if [[ -s $DU_ERRORS ]]; then
            cat "$DU_ERRORS"
        fi
        if [[ -s $IMAGE_ERRORS ]]; then
            cat "$IMAGE_ERRORS"
        fi
        if [[ ! -s $DU_ERRORS && $DU_STATUS -ne 0 ]]; then
            printf 'du exited with status %s\n' "$DU_STATUS"
        fi
        if [[ $WRITER_STATUS -ne 0 ]]; then
            printf 'directory record writer exited with status %s\n' \
                "$WRITER_STATUS"
        fi
        if [[ ! -s $IMAGE_ERRORS && $IMAGE_STATUS -ne 0 ]]; then
            printf 'image directory search exited with status %s\n' \
                "$IMAGE_STATUS"
        fi
        if [[ $IMAGE_WRITER_STATUS -ne 0 ]]; then
            printf 'image record writer exited with status %s\n' \
                "$IMAGE_WRITER_STATUS"
        fi
        if [[ $OS == Darwin ]]; then
            printf '%s\n' 'macOS permission or TCC failures may require Full Disk Access for the terminal running this scan.'
        fi
    fi
} >"$OUTPUTFILE"

printf '%s\n' "$OUTPUTFILE"
cat "$OUTPUTFILE"

if [[ $INCOMPLETE == true ]]; then
    if [[ -s $SNAPSHOT_ERRORS ]]; then
        cat "$SNAPSHOT_ERRORS" >&2
    fi
    if [[ -s $DU_ERRORS ]]; then
        cat "$DU_ERRORS" >&2
    fi
    if [[ -s $IMAGE_ERRORS ]]; then
        cat "$IMAGE_ERRORS" >&2
    fi
    printf '%s: scan incomplete; partial report preserved at %s\n' \
        "$SCRIPT_NAME" "$OUTPUTFILE" >&2
    if [[ $OS == Darwin ]]; then
        printf '%s\n' \
            'For protected macOS paths, grant the terminal Full Disk Access and rerun.' >&2
    fi
    exit 1
fi
