#!/usr/bin/env bash

## Summary: find largest files recursively
#+
#+ * History:
#+     * 2025-06-06: Added option to search for directories containing a large number of image files.
#+
##

#TMPSUBDIR=$(mktemp -d "${TMPDIR:-/tmp/}$(basename 0).XXXXXXXXXXXX")
# 
# TIMESTAMP="$(date +%s)"
# 
# OUTPUTFILE="${TMPSUBDIR}/list_of_large_directories__${TIMESTAMP}.txt"
# 
# touch $OUTPUTFILE
# 
# du -hs * | sort -rh | head -100 >> $OUTPUTFILE
# 
# echo ${OUTPUTFILE}
# 
# cat ${OUTPUTFILE}



# Default parameter values
THRESHOLD=100 # threashold for the count of image files
EXTENSIONS="bmp,gif,ico,jpeg,jpg,png,svg,tif,tiff,webp"
SEARCH_IMAGES=false

# Parse arguments
while [[ $# -gt 0 ]]; do
  case "$1" in
    --threshold=*)
      THRESHOLD="${1#*=}"
      shift
      ;;
    --extensions=*)
      EXTENSIONS="${1#*=}"
      shift
      ;;
    --search-images)
      SEARCH_IMAGES=true
      shift
      ;;
    *)
      echo "Unknown argument: $1"
      echo "Usage: $0 [--search-images] [--threshold=NUMBER] [--extensions=jpg,jpeg,png]"
      exit 1
      ;;
  esac
done

# Create temp directory
TMPSUBDIR=$(mktemp -d "${TMPDIR:-/tmp/}$(basename "$0").XXXXXXXXXXXX")
TIMESTAMP="$(date +%s)"
OUTPUTFILE="${TMPSUBDIR}/list_of_large_directories__${TIMESTAMP}.txt"

touch "$OUTPUTFILE"

# Disk usage listing
echo "Top 100 largest directories:" >> "$OUTPUTFILE"
du -hs -- * 2>/dev/null | sort -rh | head -100 >> "$OUTPUTFILE"

# Optionally search for folders with many image files
if [ "$SEARCH_IMAGES" = true ]; then
  echo -e "\nDirectories with more than $THRESHOLD image files:" >> "$OUTPUTFILE"

  # Convert comma-separated extensions to -o -name pattern
  IFS=',' read -r -a EXT_ARRAY <<< "$EXTENSIONS"
  FIND_EXPR=""
  for EXT in "${EXT_ARRAY[@]}"; do
    FIND_EXPR="$FIND_EXPR -iname '*.$EXT' -o"
  done
  # Remove trailing -o
  FIND_EXPR="${FIND_EXPR::-3}"

  # Search directories
  find . -type d | while read -r DIR; do
    COUNT=$(find "$DIR" -maxdepth 1 -type f \( $FIND_EXPR \) 2>/dev/null | wc -l)
    if [ "$COUNT" -ge "$THRESHOLD" ]; then
      echo "$DIR has $COUNT image files" >> "$OUTPUTFILE"
    fi
  done
fi

# Output results
echo "$OUTPUTFILE"
cat "$OUTPUTFILE"

## END
