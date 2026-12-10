#!/usr/bin/env bash
# Runs Fiji headless from ${FIJI_PATH}/Fiji.app, passing on every argument.
#
# Fiji installations made before 1.0.0 (Java 8) have the ImageJ-linux64 launcher and keep
# using it, as before. Installations made since (Java 21, see modules/fiji.nf) only have
# fiji-linux-x64, which does not take --ij2 and --console.
set -euo pipefail

app="${FIJI_PATH:?FIJI_PATH is not set}/Fiji.app"

if [ -x "${app}/ImageJ-linux64" ]; then
    exec "${app}/ImageJ-linux64" --ij2 --headless --console "$@"
fi
exec "${app}/fiji-linux-x64" --headless "$@"
