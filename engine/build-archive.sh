#!/usr/bin/env bash
#
# Builds the Go engine as a native static library (c-archive) for linking into
# the SwiftUI app. Produces dist/libwaengine.a and dist/libwaengine.h.
#
# Invoked by the Xcode "Build Go engine (c-archive)" run-script build phase, and
# runnable standalone:  ./build-archive.sh [arm64|amd64]
set -euo pipefail
cd "$(dirname "$0")"

# Xcode strips PATH down to /usr/bin:/bin; make sure Homebrew's go is reachable.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

ARCH="${1:-arm64}"
OUT="dist"
mkdir -p "$OUT"

if ! command -v go >/dev/null 2>&1; then
  echo "error: go toolchain not found on PATH" >&2
  exit 1
fi

echo ">> Building libwaengine.a (darwin/${ARCH}, c-archive)…"
CGO_ENABLED=1 GOOS=darwin GOARCH="${ARCH}" GOFLAGS=-mod=mod \
  go build -buildmode=c-archive -trimpath -ldflags="-s -w" \
  -o "${OUT}/libwaengine.a" .

echo ">> Done: ${OUT}/libwaengine.a"
ls -lh "${OUT}/libwaengine.a"
