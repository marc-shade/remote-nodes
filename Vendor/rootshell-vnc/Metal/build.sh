#!/bin/bash
# Compile the macOS Core Image effect offline. No compiler or source at runtime.
# Use a new directory to preserve the last reviewed resource.
set -euo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out="${1:?Give an absolute path for a new output directory}"
[[ "$out" = /* && ! -e "$out" && ! -L "$out" ]] || exit 64
cd "$(dirname "$0")"
/bin/mkdir -m 700 "$out"
# Metal records the absolute source filename in its compiled IR. Use stdin so
# this resource never contains the home directory of the person building it.
/usr/bin/xcrun -sdk macosx metal -c -fcikernel -x metal -ffile-compilation-dir=. \
    -mmacosx-version-min=15.0 - -o "$out/VNCBrightness.air" < VNCBrightness.ci.metal
/usr/bin/xcrun -sdk macosx metallib -cikernel "$out/VNCBrightness.air" \
    -o "$out/VNCBrightness.metallib"
/usr/bin/shasum -a 256 "$out/VNCBrightness.metallib"
