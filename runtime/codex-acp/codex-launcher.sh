#!/bin/sh
set -eu
: "${VOICE_FLOW_CODEX_BINARY:?Voice Flow sets the Codex CLI path}"
exec "$VOICE_FLOW_CODEX_BINARY" "$@" \
    -c 'mcp_servers={}' \
    -c 'approval_policy="on-request"' \
    -c 'approvals_reviewer="user"' \
    -c 'permissions.vf-workspace.extends=":workspace"' \
    -c 'permissions.vf-workspace.network.enabled=true' \
    -c 'permissions.vf-workspace.description="Voice Flow workspace with network"' \
    -c 'permissions.vf-workspace-offline.extends=":workspace"' \
    -c 'permissions.vf-workspace-offline.network.enabled=false' \
    -c 'permissions.vf-workspace-offline.description="Voice Flow workspace without network"' \
    -c 'permissions.vf-observe.extends=":read-only"' \
    -c 'permissions.vf-observe.network.enabled=true' \
    -c 'permissions.vf-observe.description="Voice Flow read-only with network"' \
    -c 'permissions.vf-observe-offline.extends=":read-only"' \
    -c 'permissions.vf-observe-offline.network.enabled=false' \
    -c 'permissions.vf-observe-offline.description="Voice Flow read-only without network"'
