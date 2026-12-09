#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="$PROJECT_DIR/runtime/codex-acp"
MANIFEST="$SOURCE/versions.json"
DESTINATION="${1:?usage: prepare-codex-acp-runtime.sh DESTINATION}"
CACHE="${VOICE_FLOW_CODEX_ACP_CACHE:-$HOME/Library/Caches/VoiceFlow/codex-acp}"

read_manifest() {
    /usr/bin/plutil -extract "$1" raw -o - "$MANIFEST"
}

sha256() {
    /usr/bin/shasum -a 256 "$1" | /usr/bin/awk '{print $1}'
}

integrity() {
    printf 'sha512-%s' "$(/usr/bin/openssl dgst -sha512 -binary "$1" | /usr/bin/base64)"
}

VERSION="$(read_manifest version)"
URL="$(read_manifest tarballURL)"
TARBALL_SHA="$(read_manifest tarballSHA256)"
TARBALL_INTEGRITY="$(read_manifest tarballIntegrity)"
ADAPTER_SHA="$(read_manifest adapterSHA256)"
TARBALL="$CACHE/codex-acp-$VERSION.tgz"
if [ "$(read_manifest npxPackage)" != "$(read_manifest package)@$VERSION" ]; then
    echo "codex-acp manifest: npxPackage must be $(read_manifest package)@$VERSION" >&2
    exit 1
fi

tarball_valid() {
    [ -f "$TARBALL" ] && [ "$(sha256 "$TARBALL")" = "$TARBALL_SHA" ] \
        && [ "$(integrity "$TARBALL")" = "$TARBALL_INTEGRITY" ]
}

if ! tarball_valid; then
    mkdir -p "$CACHE"
    DOWNLOAD="$(mktemp "$CACHE/download.XXXXXX")"
    /usr/bin/curl -fsSL --retry 3 --proto '=https' --tlsv1.2 "$URL" -o "$DOWNLOAD"
    /bin/mv "$DOWNLOAD" "$TARBALL"
    if ! tarball_valid; then
        /bin/rm -f "$TARBALL"
        echo "codex-acp $VERSION tarball does not match its pinned checksums" >&2
        exit 1
    fi
fi

STAGE="$(mktemp -d /tmp/voice-flow-codex-acp.XXXXXX)"
trap '/bin/rm -rf "$STAGE"' EXIT
/usr/bin/tar -xzf "$TARBALL" -C "$STAGE" package/dist/index.js package/LICENSE package/package.json
if [ "$(sha256 "$STAGE/package/dist/index.js")" != "$ADAPTER_SHA" ]; then
    echo "codex-acp $VERSION adapter does not match its pinned SHA-256" >&2
    exit 1
fi
if [ "$(/usr/bin/plutil -extract version raw -o - "$STAGE/package/package.json")" != "$VERSION" ]; then
    echo "codex-acp tarball is not version $VERSION" >&2
    exit 1
fi
if ! /usr/bin/cmp -s "$STAGE/package/LICENSE" "$SOURCE/CODEX-ACP-LICENSE"; then
    echo "codex-acp $VERSION license differs from the reviewed copy" >&2
    exit 1
fi

mkdir -p "$DESTINATION"
/bin/cp "$STAGE/package/dist/index.js" "$DESTINATION/codex-acp.mjs"
/bin/cp "$SOURCE/codex-launcher.sh" "$DESTINATION/codex-launcher.sh"
/bin/cp "$MANIFEST" "$DESTINATION/versions.json"
/bin/cp "$SOURCE/CODEX-ACP-LICENSE" "$DESTINATION/CODEX-ACP-LICENSE"
/bin/chmod 644 "$DESTINATION/codex-acp.mjs" "$DESTINATION/versions.json" "$DESTINATION/CODEX-ACP-LICENSE"
/bin/chmod 755 "$DESTINATION/codex-launcher.sh"
echo "Prepared codex-acp $VERSION ($ADAPTER_SHA)"
