#!/usr/bin/env bash
# scripts/uninstall.sh: remove the woow-mcp-edge unit and its rendered nginx.conf.
#
#   scripts/uninstall.sh [--dry-run]
#
# THIS CLOSES THE PUBLIC MCP DOOR: every MCP token URL behind the tunnel stops answering. The
# products and their admin GUIs keep running. Kept: ~/.config/woow-mcp-edge/woow-mcp-edge.env
# and the nginx image. Remove the tunnel route(s) to port 18590 as well.
# shellcheck source-path=SCRIPTDIR
set -euo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=lib/quadlet-lib.sh
. "$HERE/lib/quadlet-lib.sh"
APP=woow-mcp-edge
export QL_LOG_PREFIX=uninstall QL_APP=$APP
while (($#)); do
  case $1 in
    --dry-run) export QL_DRY_RUN=1 ;;
    -h | --help) sed -n '2,8p' "$0"; exit 0 ;;
    *) ql_die "unknown option $1 (see --help)" ;;
  esac
  shift
done
ql_require_rootless
ql_lock "$APP"
ql_uninstall_units "$APP"
ql_info "kept: $HOME/.config/$APP/$APP.env and the nginx image"
