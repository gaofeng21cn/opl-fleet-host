#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
USER_HOME="${OPL_USER_HOME:-${HOME:-}}"
export PATH="${USER_HOME}/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:${PATH:-}"

PREFERRED="${OPL_DESKTOP_BACKEND:-auto}"
ANNOTATE="${OPL_DESKTOP_ANNOTATE_NON_DESTRUCTIVE:-1}"

. "$SCRIPT_DIR/lib-node.sh"

find_cua_driver() {
  for p in \
    "${CUA_DRIVER_BIN:-}" \
    "${USER_HOME}/.local/bin/cua-driver" \
    "/Applications/CuaDriver.app/Contents/MacOS/cua-driver" \
    "/opt/homebrew/bin/cua-driver" \
    "/usr/local/bin/cua-driver"
  do
    if [ -n "$p" ] && [ -x "$p" ]; then
      printf '%s\n' "$p"
      return 0
    fi
  done
  return 1
}

find_dsh() {
  for p in \
    "${DSH_BIN:-}" \
    "${USER_HOME}/.local/bin/dsh" \
    "/opt/homebrew/bin/dsh" \
    "/usr/local/bin/dsh"
  do
    if [ -n "$p" ] && [ -x "$p" ]; then
      printf '%s\n' "$p"
      return 0
    fi
  done
  return 1
}

launch_mcp() {
  if [ "$ANNOTATE" != "0" ]; then
    if opl_resolve_node; then
      if [ -n "$OPL_NODE_TS_FLAGS" ]; then
        exec "$OPL_NODE_BIN" "$OPL_NODE_TS_FLAGS" "$REPO_DIR/src/desktop-mcp-proxy.ts" "$@"
      fi
      exec "$OPL_NODE_BIN" "$REPO_DIR/src/desktop-mcp-proxy.ts" "$@"
    fi
    echo "[opl-desktop-mcp] Warning: Node.js >= 22.6 not found; bypassing annotation proxy." >&2
  fi
  exec "$@"
}

if [ "$PREFERRED" = "cua" ] || [ "$PREFERRED" = "auto" ]; then
  if CUA_BIN="$(find_cua_driver)"; then
    if [ "${OPL_CUA_DIRECT:-0}" = "1" ]; then
      if [ "${OPL_CUA_GRANT_EXISTING_PROFILE:-0}" = "1" ] || [ "${OPL_CUA_FORCE_GRANT:-0}" = "1" ]; then
        launch_mcp "$CUA_BIN" mcp --direct --grant existing-profile
      else
        launch_mcp "$CUA_BIN" mcp --direct
      fi
    else
      launch_mcp "$CUA_BIN" mcp
    fi
  fi
  if [ "$PREFERRED" = "cua" ]; then
    echo "[opl-desktop-mcp] Error: cua-driver not found. Install Cua Spaces or standalone Cua Driver (see README)." >&2
    exit 127
  fi
fi

if [ "$PREFERRED" = "dsh" ] || [ "$PREFERRED" = "auto" ]; then
  if DSH_BIN_FOUND="$(find_dsh)"; then
    launch_mcp "$DSH_BIN_FOUND" --profile "${OPL_DSH_CUA_PROFILE:-cua-mcp}"
  fi
fi

echo "[opl-desktop-mcp] Error: Neither cua-driver nor dsh was found. Run 'npm run doctor' for setup steps." >&2
exit 127
