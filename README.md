# Woow_podman_mcp_edge

English | [繁體中文](README_zh-TW.md)

`woow-mcp-edge` is the public door to the WOOWTECH Podman MCP products
([Woow_podman__mcp_server](https://github.com/WOOWTECH/Woow_podman__mcp_server)): one rootless
nginx container that lets **only account token URLs** through to each product's MCP admin and
answers 404 to everything else, so the admin GUIs stay reachable from the host only.

```
Cloudflare Tunnel ──> 127.0.0.1:18590  woow-mcp-edge (nginx, host network)
                         /<product>/private_<token>/mcp ──> 127.0.0.1:185xx/private_<token>/mcp
                         anything else                  ──> 404
                      127.0.0.1:18591  /healthz (container healthcheck only)
```

| Product | MCP admin port |  | Product | MCP admin port |
|---|---|---|---|---|
| headscale | 18500 | | litellm | 18505 |
| emqx | 18501 | | nextcloud | 18506 |
| hermes | 18502 | | opendesign | 18507 |
| n8n | 18503 | | k8s | 18508 |
| odoo | 18504 | | | |

The product checks the token; the edge only decides which requests may reach a product at all.

## Files

| Path | Installed as | Purpose |
|---|---|---|
| `quadlet/woow-mcp-edge.container` | `~/.config/containers/systemd/woow-mcp-edge.container` | the unit (same on every host) |
| `config/nginx.conf` | `~/.config/woow-mcp-edge/nginx.conf` | rendered from the template and the settings |
| `config/nginx-product-hosts.conf.in` | (inside `nginx.conf`) | server block for one hostname per product |
| `config/woow-mcp-edge.env.example` | `~/.config/woow-mcp-edge/woow-mcp-edge.env` (0600) | per-host settings |
| `scripts/install.sh`, `scripts/uninstall.sh` | | install / update, remove |
| `scripts/lib/quadlet-lib.sh` | | the shared WOOWTECH Quadlet library (vendored, 1.8.0) |

## Requirements

Ubuntu 24.04, rootless podman 4.9.3, systemd user units with linger, `curl`. The image
`docker.io/nginxinc/nginx-unprivileged:1.29.3-alpine` is pulled by the installer (the unit has
`Pull=never`, so a boot never waits for a registry).

## Install

```bash
git clone https://github.com/WOOWTECH/Woow_podman_mcp_edge.git
cd Woow_podman_mcp_edge
scripts/install.sh          # first run: creates ~/.config/woow-mcp-edge/woow-mcp-edge.env and stops
scripts/install.sh          # after reviewing it (or run once with --yes to keep the defaults)
```

Options: `--yes` (create the settings file and go on), `--env-file FILE` (read the settings from
another file), `--no-start`, `--no-smoke`, `--dry-run` (render, validate with the Quadlet
generator and `nginx -t`, report what would change, change nothing).

The installer renders `nginx.conf`, checks it with the pinned image's `nginx -t`, installs only
what changed and restarts `woow-mcp-edge.service` only then. An unchanged re-run restarts nothing.

Then point the tunnel at the edge: in the Cloudflare Tunnel GUI
([Woow_cloudflare_tunnel_webgui](https://github.com/WOOWTECH/Woow_cloudflare_tunnel_webgui)) add a
public hostname, for example `mcp.example.com`, with the service `http://localhost:18590`. Token URLs
are then `https://mcp.example.com/<product>/private_<token>/mcp`.

## Settings

`~/.config/woow-mcp-edge/woow-mcp-edge.env`; run `scripts/install.sh` again after a change.

| Key | Default | Meaning |
|---|---|---|
| `EDGE_PRODUCT_HOST_SUFFIX` | empty | One hostname per product as well: with `-mcp.example.com`, `https://emqx-mcp.example.com/private_<token>/mcp`. Each such hostname needs its own tunnel route to `http://localhost:18590`. Lower case, starts with `-` or `.` |
| `EDGE_REMOTE_PORT` | empty | A second door with the same rules on this port, on all addresses, for a tunnel connector on another machine (for example a k3s cluster that reaches this host over a VPN) |
| `EDGE_REMOTE_PEERS` | empty | Addresses besides 127.0.0.1 that may use the doors (`a.b.c.d`, `a.b.c.d/nn`, IPv6), space separated. Everyone else gets 403 |

Fixed: the tunnel door `127.0.0.1:18590`, the healthcheck `127.0.0.1:18591` and the port map above.

## What passes and what does not

- Only the Streamable HTTP endpoint of a token URL: `/<product>/private_<token>/mcp` (and
  `/private_<token>/mcp` on a per-product hostname), what `claude mcp add --transport http`, Codex
  and Pi use. Unknown products, the admin GUI, `/api`, the legacy SSE endpoint: 404.
- Clients other than 127.0.0.1 and `EDGE_REMOTE_PEERS`: 403.
- Per client (Cloudflare's `CF-Connecting-IP`, else the TCP peer): 30 requests/s with a burst of
  200, 64 connections; above that 429.
- Token URLs are credentials. The access log prints only the product and `private_***`, and
  `error_log` stays at `crit` because lower levels print the request line.
- Streams both ways (SSE responses, large tool arguments), 1 h timeouts, 17 MiB bodies.

## Operations

```bash
systemctl --user status woow-mcp-edge
journalctl --user -u woow-mcp-edge -f      # masked access log
tests/smoke.sh                             # local checks: healthz, 404s
```

Update: `git pull` (or a new clone) and `scripts/install.sh`. The edge restarts only when its unit
or the rendered `nginx.conf` changed: for a second or two the MCP token URLs do not answer. The
products are not touched.

## Uninstall

`scripts/uninstall.sh` stops and removes the unit and the rendered `nginx.conf`. Every MCP token
URL behind the tunnel stops answering; the products keep running. The settings file and the image
are kept. Remove the tunnel route(s) as well.

## Tests

- `tests/test_render.py`: renders the template for the defaults and `tests/fixtures/*.env` with
  the repo's own `ql_render`/`render_args` and checks doors, peers, hostnames, routes, the port map
  and the masked log; bad settings are refused.
- `tests/nginx-t.sh`: the pinned image's `nginx -t` on every render.
- `tests/dryrun.sh`, `tests/lib-version.sh`, `tests/lock-release.sh`: the fleet's Quadlet checks
  (vendored with quadlet-lib).

## License

MIT, see [LICENSE](LICENSE).
