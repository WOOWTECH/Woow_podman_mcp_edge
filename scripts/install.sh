#!/usr/bin/env bash
# scripts/install.sh: install or update woow-mcp-edge as a rootless Quadlet unit (podman 4.9.3,
# systemd --user, linger). Idempotent: an unchanged re-run changes and restarts nothing.
#
#   scripts/install.sh [--yes] [--env-file FILE] [--no-start] [--no-smoke] [--dry-run]
#
#   --yes            first install: create ~/.config/woow-mcp-edge/woow-mcp-edge.env from
#                    config/woow-mcp-edge.env.example and go on with the defaults (without it
#                    the script stops after creating the file, so you can review it)
#   --env-file FILE  read the settings from FILE instead (staging, dry runs); FILE must exist
#   --no-start       install the files and daemon-reload only
#   --no-smoke       skip tests/smoke.sh
#   --dry-run        render and validate, report what would change; change nothing
#
# The settings only change ~/.config/woow-mcp-edge/nginx.conf; the unit is the same on every
# host. woow-mcp-edge.service restarts only when its unit or the rendered nginx.conf changed:
# for a second or two the MCP token URLs behind the tunnel do not answer. The products and
# their admin GUIs are not touched.
# shellcheck source-path=SCRIPTDIR
set -euo pipefail
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
[[ -r $REPO/scripts/lib/quadlet-lib.sh ]] || {
  printf '%s: ERROR: %s\n' "${0##*/}" "no scripts/lib/quadlet-lib.sh under $REPO: run this from a clone of WOOWTECH/Woow_podman_mcp_edge" >&2
  exit 1
}
# shellcheck source=lib/quadlet-lib.sh
. "$REPO/scripts/lib/quadlet-lib.sh"
ql_require_own_lineage "$REPO" WOOWTECH/Woow_podman_mcp_edge
# shellcheck source=render-args.sh
. "$REPO/scripts/render-args.sh"

# ---- per-repo settings -----------------------------------------------------------------
APP=woow-mcp-edge
ENV_FILE=$HOME/.config/$APP/$APP.env
EXAMPLE_ENV=$REPO/config/$APP.env.example
VARS=$REPO/quadlet/render-vars
UNIT=woow-mcp-edge.service
CONTAINER=woow-mcp-edge
PODMAN_MIN=4.9
PORTS=(18590 18591)
# ------------------------------------------------------------------------------------------

yes=0 env_override='' no_start=0 no_smoke=0
while (($#)); do
  case $1 in
    --yes | --accept-defaults) yes=1 ;;
    --env-file) env_override=${2:?--env-file needs a file}; shift ;;
    --no-start) no_start=1 ;;
    --no-smoke) no_smoke=1 ;;
    --dry-run) export QL_DRY_RUN=1 ;;
    -h | --help) sed -n '2,18p' "$0"; exit 0 ;;
    *) ql_die "unknown option $1 (see --help)" ;;
  esac
  shift
done
export QL_APP=$APP
dry=0
[[ ${QL_DRY_RUN:-0} == 1 ]] && dry=1
QDIR=${QL_QUADLET_DIR:-$HOME/.config/containers/systemd}

unit_up() {
  local s
  s=$(systemctl --user is-active "$1" 2>/dev/null || true)
  [[ $s == active || $s == activating || $s == reloading ]]
}
port_busy() { [[ -n $(ss -ltnH "( sport = :$1 )" 2>/dev/null) ]]; }

# ---- 1. host preflight ---------------------------------------------------------------------
ql_preflight "$PODMAN_MIN"
ql_enable_linger
ql_lock "$APP"

# ---- 2. per-host settings (D2: rendered from the env file, never committed) ---------------
if [[ -n $env_override ]]; then
  [[ -f $env_override ]] || ql_die "--env-file $env_override does not exist"
  ENV_FILE=$env_override
else
  ql_env_ensure "$EXAMPLE_ENV" "$ENV_FILE"
  if [[ $QL_ENV_CREATED == 1 ]] && ((!yes)); then
    ql_info "created $ENV_FILE with the defaults (one shared hostname, no second door); review it, then run $0 again (or pass --yes)"
    exit 0
  fi
  if ((dry)) && [[ ! -f $ENV_FILE ]]; then
    ql_info "[dry-run] using the example settings"
    ENV_FILE=$EXAMPLE_ENV
    export QL_ENV_MODE_CHECK=0
  fi
fi
ql_env_load "$ENV_FILE"
RENDER_ARGS=()
render_args "$ENV_FILE"
remote_port=$(ql_env_get EDGE_REMOTE_PORT '')

# ---- 3. conflicts ----------------------------------------------------------------------------
ql_check_container_collision "$CONTAINER" "$UNIT"
if ! unit_up "$UNIT"; then
  for p in "${PORTS[@]}" ${remote_port:+"$remote_port"}; do
    if port_busy "$p"; then ql_die "port $p is already in use; free it first (or pick another EDGE_REMOTE_PORT in $ENV_FILE)"; fi
  done
fi

# ---- 4. render the unit and nginx.conf, validate with the 4.9.3 generator --------------------
WORK=$(mktemp -d "${TMPDIR:-/tmp}/$APP-install.XXXXXX")
ql_cleanup work rm -rf "$WORK"
mkdir -p "$WORK/src" "$WORK/out/config"
cp -p "$REPO"/quadlet/*.container "$WORK/src/"
ql_render "$WORK/src" "$ENV_FILE" "$VARS" "$WORK/out" "${RENDER_ARGS[@]}"
ql_render "$REPO/config/nginx.conf" "$ENV_FILE" "$VARS" "$WORK/out/config" "${RENDER_ARGS[@]}"
refs=()
[[ -d $QDIR ]] && refs=(--ref-dir "$QDIR")
ql_dryrun "$WORK/out" --verify "${refs[@]}" || ql_die "the rendered unit failed the dry-run; nothing was installed"
for f in "$WORK/out"/*; do
  u=$(ql_unit_for "$f")
  [[ -z $u ]] || ql_check_unit_shadow "$u" "$APP"
done

# ---- 5. image (Pull=never: fetched here, before any unit changes), then nginx -t --------------
IMAGE=$(sed -n 's/^Image=//p' "$WORK/out/$CONTAINER.container")
[[ -n $IMAGE ]] || ql_die "no Image= in $CONTAINER.container"
if ! podman image exists "$IMAGE"; then
  if ((dry)); then
    ql_info "[dry-run] would pull $IMAGE"
  else
    ql_info "pulling $IMAGE"
    podman pull "$IMAGE" >/dev/null || ql_die "podman pull $IMAGE failed; nothing was changed"
  fi
fi
if podman image exists "$IMAGE"; then
  if ! podman run --rm --network none --read-only --tmpfs /tmp \
    -v "$WORK/out/config/nginx.conf:/etc/nginx/nginx.conf:ro" \
    --entrypoint nginx "$IMAGE" -t -q >"$WORK/nginx-t.log" 2>&1; then
    cat "$WORK/nginx-t.log" >&2
    ql_die "nginx -t rejected the rendered nginx.conf; nothing was installed"
  fi
  ql_info "nginx -t: the rendered nginx.conf is valid"
else
  ql_info "[dry-run] nginx -t skipped: $IMAGE is not on this host yet"
fi
((dry)) || ql_pull_images "$WORK/out"

# ---- 6. install, then start or restart only what changed -------------------------------------
changed=$(ql_install_files "$WORK/out" "$APP")
[[ -z $changed ]] || ql_info "changed: $(tr '\n' ' ' <<<"$changed")"
if grep -qx 'config/nginx.conf' <<<"$changed"; then ql_mark_changed "$APP" "$UNIT"; fi
if ((dry)); then
  ql_info "dry-run complete; nothing was changed"
  exit 0
fi
if ((no_start)); then
  systemctl --user daemon-reload
  ql_info "installed; not started (--no-start). Start with: systemctl --user start $UNIT"
  exit 0
fi
ql_apply_units "$APP" "$UNIT"

# ---- 7. smoke --------------------------------------------------------------------------------
if ((!no_smoke)); then
  "$REPO/tests/smoke.sh" || ql_die "smoke checks failed; see: journalctl --user -u $UNIT -n 50"
fi
ql_info "installed. Tunnel route(s): http://localhost:18590$([[ -z $remote_port ]] || printf '; second door on port %s' "$remote_port")"
