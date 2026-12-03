#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${PATH:-}"

. "$SCRIPT_DIR/lib-node.sh"

if ! opl_resolve_node; then
  echo "[opl-remote-compute] Error: Node.js >= 22.18 (or >= 22.6 with strip-types) not found." >&2
  exit 127
fi

if [ -n "$OPL_NODE_TS_FLAGS" ]; then
  exec "$OPL_NODE_BIN" "$OPL_NODE_TS_FLAGS" "$REPO_DIR/src/remote-compute-mcp.ts"
fi
exec "$OPL_NODE_BIN" "$REPO_DIR/src/remote-compute-mcp.ts"
