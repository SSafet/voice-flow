#!/usr/bin/env bash
set -euo pipefail
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?usage: render-frontend-proof.sh <output-dir>}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/vf-frontend-proof.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
SOURCES=()
for source in "$PROJECT_DIR"/swift/*.swift; do
    [ "$(basename "$source")" = main.swift ] || SOURCES+=("$source")
done
swiftc -D VOICE_FLOW_QA "${SOURCES[@]}" "$PROJECT_DIR"/tests/frontend_proof/*.swift \
    -framework Cocoa -framework AVFoundation -framework CoreGraphics -framework ApplicationServices \
    -framework Accelerate -framework Security -framework ScreenCaptureKit -lsqlite3 \
    -sdk "$(xcrun --show-sdk-path)" -suppress-warnings -o "$WORK/frontend_proof"
mkdir -p "$WORK/config"
VOICE_FLOW_CONFIG_ROOT="$WORK/config" "$WORK/frontend_proof" "$OUT"
