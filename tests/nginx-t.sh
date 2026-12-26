#!/usr/bin/env bash
# tests/nginx-t.sh: the real nginx (the image quadlet/woow-mcp-edge.container pins) accepts the
# rendered nginx.conf, for the example settings and for every tests/fixtures/*.env. Needs podman
# (pulls the image when missing); starts only throwaway `nginx -t` containers without network.
# shellcheck source-path=SCRIPTDIR
set -euo pipefail
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
# shellcheck source=../scripts/lib/quadlet-lib.sh
. "$REPO/scripts/lib/quadlet-lib.sh"
# shellcheck source=../scripts/render-args.sh
. "$REPO/scripts/render-args.sh"
export QL_LOG_PREFIX=nginx-t QL_ENV_MODE_CHECK=0
IMAGE=$(sed -n 's/^Image=//p' "$REPO/quadlet/woow-mcp-edge.container")
WORK=$(mktemp -d "${TMPDIR:-/tmp}/nginx-t.XXXXXX")
ql_cleanup work rm -rf "$WORK"
podman image exists "$IMAGE" || podman pull -q "$IMAGE" >/dev/null

fails=0 n=0
for env in "$REPO/config/woow-mcp-edge.env.example" "$REPO"/tests/fixtures/*.env; do
  name=$(basename "$env" .env)
  n=$((n + 1))
  if ! (
    ql_env_load "$env"
    RENDER_ARGS=()
    render_args "$env"
    ql_render "$REPO/config/nginx.conf" "$env" "$REPO/quadlet/render-vars" - "${RENDER_ARGS[@]}" >"$WORK/$name.conf"
  ); then
    echo "FAIL $name: render"
    fails=$((fails + 1))
    continue
  fi
  chmod 644 "$WORK/$name.conf"
  if podman run --rm --network none --read-only --tmpfs /tmp \
    -v "$WORK/$name.conf:/etc/nginx/nginx.conf:ro" --entrypoint nginx "$IMAGE" -t; then
    echo "ok   $name"
  else
    echo "FAIL $name: nginx -t"
    fails=$((fails + 1))
  fi
done
echo "$n render(s), $fails failed ($IMAGE)"
((fails == 0))
