# shellcheck shell=bash
# scripts/render-args.sh: install-time values that are computed, not typed (decision D2).
# Sourced by scripts/install.sh and tests/dryrun.sh (after scripts/lib/quadlet-lib.sh), so CI
# renders exactly what a host gets.
#
#   render_args <envfile>  validate the loaded env (ql_env_load it first) and set
#                          RENDER_ARGS=(EDGE_PEER_LINES=... EDGE_REMOTE_LISTEN_DEFAULT=...
#                                       EDGE_PRODUCT_SERVER=...)
#
# The three values are whole nginx lines (empty when the feature is off), so config/nginx.conf
# renders without stray blank lines:
#   EDGE_PEER_LINES             one "<cidr> 1;" geo line per EDGE_REMOTE_PEERS entry
#   EDGE_REMOTE_LISTEN_DEFAULT  "listen <EDGE_REMOTE_PORT> default_server;" for the shared server
#   EDGE_PRODUCT_SERVER         config/nginx-product-hosts.conf.in rendered for
#                               EDGE_PRODUCT_HOST_SUFFIX (one hostname per product)

EDGE_REPO=${EDGE_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)}

# edge_cidr <value>: print the value as a CIDR (a bare address gets /32 or /128), or fail.
edge_cidr() {
  local v=$1 addr pfx='' o
  addr=${v%%/*}
  [[ $v == */* ]] && pfx=${v#*/}
  if [[ $addr =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]]; then
    for o in "${BASH_REMATCH[@]:1}"; do ((10#$o <= 255)) || return 1; done
    [[ -n $pfx ]] || pfx=32
    [[ $pfx =~ ^[0-9]{1,2}$ ]] || return 1
    if ((10#$pfx < 1 || 10#$pfx > 32)); then return 1; fi
  elif [[ $addr == *:* && $addr =~ ^[0-9A-Fa-f:]+$ ]]; then
    [[ -n $pfx ]] || pfx=128
    [[ $pfx =~ ^[0-9]{1,3}$ ]] || return 1
    if ((10#$pfx < 1 || 10#$pfx > 128)); then return 1; fi
  else
    return 1
  fi
  printf '%s/%s' "$addr" "$((10#$pfx))"
}

render_args() {
  local env=${1:?usage: render_args <envfile>}
  local suffix port peers p cidr regex listen_default='' listen='' peer_lines='' server=''
  suffix=$(ql_env_get EDGE_PRODUCT_HOST_SUFFIX '')
  port=$(ql_env_get EDGE_REMOTE_PORT '')
  peers=$(ql_env_get EDGE_REMOTE_PEERS '')

  if [[ -n $port ]]; then
    ql_assert_match "EDGE_REMOTE_PORT in $env" "$port" '[1-9][0-9]{3,4}'
    ((port <= 65535)) || ql_die "EDGE_REMOTE_PORT in $env: $port is not a port"
    if ((port == 18590 || port == 18591 || (port >= 18500 && port <= 18508))); then
      ql_die "EDGE_REMOTE_PORT in $env: $port is taken (18590 tunnel door, 18591 healthcheck, 18500-18508 the MCP admins)"
    fi
    listen_default=$'\n'"        listen $port default_server;"
    listen=$'\n'"        listen $port;"
  fi

  for p in $peers; do
    cidr=$(edge_cidr "$p") || ql_die "EDGE_REMOTE_PEERS in $env: '$p' is not an address or a CIDR (a.b.c.d, a.b.c.d/nn, IPv6; /0 is refused)"
    peer_lines+=$'\n'"$(printf '        %-17s 1;' "$cidr")"
  done
  if [[ -n $peers && -z $port ]]; then
    ql_warn "EDGE_REMOTE_PEERS is set but EDGE_REMOTE_PORT is empty: without the second door those peers cannot reach the edge"
  elif [[ -n $port && -z $peers ]]; then
    ql_warn "EDGE_REMOTE_PORT is set but EDGE_REMOTE_PEERS is empty: the second door admits nobody but this host"
  fi

  if [[ -n $suffix ]]; then
    ql_assert_match "EDGE_PRODUCT_HOST_SUFFIX in $env" "$suffix" '[-.][a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+'
    regex=${suffix//./\\.}
    server=$(ql_render "$EDGE_REPO/config/nginx-product-hosts.conf.in" - "$EDGE_REPO/quadlet/render-vars" - \
      EDGE_PRODUCT_HOST_SUFFIX="$suffix" EDGE_PRODUCT_HOST_REGEX="$regex" EDGE_REMOTE_LISTEN="$listen") ||
      ql_die "cannot render config/nginx-product-hosts.conf.in"
    server=$'\n\n'"$server"
  fi

  # shellcheck disable=SC2034 # read by the caller (install.sh, tests/dryrun.sh)
  RENDER_ARGS=(EDGE_PEER_LINES="$peer_lines" EDGE_REMOTE_LISTEN_DEFAULT="$listen_default" EDGE_PRODUCT_SERVER="$server")
}
