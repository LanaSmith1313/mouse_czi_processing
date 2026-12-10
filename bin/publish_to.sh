#!/usr/bin/env bash
# Copy files or folders into a destination folder, local or remote.
#
#   publish_to.sh <dest> <item> [<item> ...]
#
# <dest> is "user@host:/path/to/folder" (copied over SSH) or "/path/to/folder"
# (copied locally). The folder is created if needed. Symlinks are followed,
# so the staged files of a Nextflow task are copied as real data.
#
# Network shares (CIFS/SMB) give transient I/O errors, often after the bytes are
# across, so mkdir is retried 3 times and each rsync 5 times with backoff.
# rsync --inplace lets a retry resume cheaply.
set -uo pipefail

if [ $# -lt 2 ]; then
    echo "usage: $0 <dest> <item> [<item> ...]" >&2
    exit 2
fi
dest="$1"; shift

host=""
dir="$dest"
if [[ "$dest" == *@*:* ]]; then
    host="${dest%%:*}"
    dir="${dest#*:}"
fi

make_dir() {
    if [ -n "$host" ]; then
        ssh -o BatchMode=yes "$host" "mkdir -p '$dir'"
    else
        mkdir -p "$dir"
    fi
}

for attempt in 1 2 3; do
    if make_dir; then break; fi
    if [ "$attempt" -eq 3 ]; then echo "ERROR: could not create $dest after 3 attempts" >&2; exit 1; fi
    echo "mkdir attempt $attempt failed; retrying in $((attempt * 2))s..."
    sleep $((attempt * 2))
done

for item in "$@"; do
    success=0
    for attempt in 1 2 3 4 5; do
        if rsync -rltvL --inplace --no-perms --no-owner --no-group --no-times --modify-window=1 \
            "$item" "$dest/"; then
            success=1
            break
        fi
        backoff=$((2 ** attempt))
        echo "rsync of $item failed on attempt $attempt; retrying in ${backoff}s..."
        sleep "$backoff"
    done
    if [ "$success" -ne 1 ]; then echo "ERROR: rsync of $item to $dest failed after 5 attempts" >&2; exit 1; fi
done

echo "Published to $dest/"
