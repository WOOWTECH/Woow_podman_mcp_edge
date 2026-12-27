#!/usr/bin/env bash
# tests/smoke.sh: the installed edge answers the way config/nginx.conf says. Local HTTP requests
# only; changes nothing. scripts/install.sh runs it after a start or restart.
# shellcheck source-path=SCRIPTDIR
set -euo pipefail
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
# shellcheck source=../scripts/lib/quadlet-lib.sh
. "$REPO/scripts/lib/quadlet-lib.sh"
export QL_LOG_PREFIX=smoke
UNIT=woow-mcp-edge.service
DOOR=http://127.0.0.1:18590
HEALTH=http://127.0.0.1:18591
fail=0

# check <label> <url> <expected status regex>
check() {
  local code
  code=$(curl -s -o /dev/null -w '%{http_code}' -m 5 "$2" 2>/dev/null) || true
  if [[ $code =~ ^($3)$ ]]; then
    ql_info "ok   $1 ($code)"
  else
    ql_warn "FAIL $1: got ${code:-none}, want $3"
    fail=1
  fi
}

systemctl --user is-active --quiet "$UNIT" || ql_die "$UNIT is not active"
ql_wait_http "$HEALTH/healthz" 200 30 || ql_die "$HEALTH/healthz did not answer 200 within 30 s"
check 'healthcheck' "$HEALTH/healthz" 200
check 'the health port serves nothing else' "$HEALTH/" 404
check 'root answers 404' "$DOOR/" 404
check 'an admin GUI path answers 404' "$DOOR/emqx/" 404
check 'an API path answers 404' "$DOOR/emqx/api/v5/status" 404
check 'the legacy SSE endpoint answers 404' "$DOOR/emqx/private_smoke/sse" 404
check 'an unknown product answers 404' "$DOOR/nosuchproduct/private_smoke/mcp" 404
((fail == 0)) || ql_die "smoke checks failed"
ql_info "all smoke checks passed"
