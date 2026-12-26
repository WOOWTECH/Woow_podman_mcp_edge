# Woow_podman_mcp_edge

[English](README.md) | 繁體中文

`woow-mcp-edge` 是 WOOWTECH Podman MCP 產品
（[Woow_podman__mcp_server](https://github.com/WOOWTECH/Woow_podman__mcp_server)）的對外入口：一個
rootless nginx 容器，**只讓帳號的 token 網址**通到各產品的 MCP 管理服務，其他一律回 404，所以各產品的
管理介面只能從主機本機開。

```
Cloudflare Tunnel ──> 127.0.0.1:18590  woow-mcp-edge（nginx，主機網路）
                         /<產品>/private_<token>/mcp ──> 127.0.0.1:185xx/private_<token>/mcp
                         其他任何路徑               ──> 404
                      127.0.0.1:18591  /healthz（只給容器健康檢查用）
```

| 產品 | MCP 管理埠 |  | 產品 | MCP 管理埠 |
|---|---|---|---|---|
| headscale | 18500 | | litellm | 18505 |
| emqx | 18501 | | nextcloud | 18506 |
| hermes | 18502 | | opendesign | 18507 |
| n8n | 18503 | | k8s | 18508 |
| odoo | 18504 | | | |

token 由產品自己驗證；入口只決定哪些請求可以碰到產品。

## 檔案

| 路徑 | 安裝到 | 用途 |
|---|---|---|
| `quadlet/woow-mcp-edge.container` | `~/.config/containers/systemd/woow-mcp-edge.container` | unit（每台主機都一樣） |
| `config/nginx.conf` | `~/.config/woow-mcp-edge/nginx.conf` | 由範本和設定檔產生 |
| `config/nginx-product-hosts.conf.in` | （併進 `nginx.conf`） | 「每個產品一個網域」的 server 區塊 |
| `config/woow-mcp-edge.env.example` | `~/.config/woow-mcp-edge/woow-mcp-edge.env`（0600） | 每台主機的設定 |
| `scripts/install.sh`、`scripts/uninstall.sh` | | 安裝／更新、移除 |
| `scripts/lib/quadlet-lib.sh` | | WOOWTECH 共用的 Quadlet 函式庫（原樣內附，1.8.0） |

## 系統需求

Ubuntu 24.04、rootless podman 4.9.3、啟用 linger 的 systemd 使用者服務、`curl`。映像
`docker.io/nginxinc/nginx-unprivileged:1.29.3-alpine` 由安裝程式下載（unit 設了 `Pull=never`，開機時
不會等映像倉庫）。

## 安裝

```bash
git clone https://github.com/WOOWTECH/Woow_podman_mcp_edge.git
cd Woow_podman_mcp_edge
scripts/install.sh          # 第一次：建立 ~/.config/woow-mcp-edge/woow-mcp-edge.env 後停下
scripts/install.sh          # 看過設定後再跑一次（或第一次就加 --yes，直接用預設值）
```

選項：`--yes`（建立設定檔後繼續）、`--env-file 檔案`（改讀別的設定檔）、`--no-start`、`--no-smoke`、
`--dry-run`（產生設定、用 Quadlet 產生器和 `nginx -t` 檢查、列出會改什麼，但不更動任何東西）。

安裝程式會產生 `nginx.conf`、用固定版本映像的 `nginx -t` 檢查，只安裝有變的檔案，也只有這時才重啟
`woow-mcp-edge.service`。沒有變動時重跑，什麼都不會重啟。

接著把通道指到入口：在 Cloudflare Tunnel GUI
（[Woow_cloudflare_tunnel_webgui](https://github.com/WOOWTECH/Woow_cloudflare_tunnel_webgui)）新增公開
網域，例如 `mcp.example.com`，服務填 `http://localhost:18590`。token 網址就是
`https://mcp.example.com/<產品>/private_<token>/mcp`。

## 設定

`~/.config/woow-mcp-edge/woow-mcp-edge.env`；改完重跑 `scripts/install.sh`。

| 設定 | 預設 | 說明 |
|---|---|---|
| `EDGE_PRODUCT_HOST_SUFFIX` | 空 | 另外提供「每個產品一個網域」：設 `-mcp.example.com` 時是 `https://emqx-mcp.example.com/private_<token>/mcp`。每個這種網域都要在通道各加一條指到 `http://localhost:18590` 的路由。小寫，開頭是 `-` 或 `.` |
| `EDGE_REMOTE_PORT` | 空 | 第二道門：同樣的規則開在這個埠、所有位址上，給另一台機器上的通道連接器用（例如經 VPN 連到這台的 k3s 叢集） |
| `EDGE_REMOTE_PEERS` | 空 | 除了 127.0.0.1 之外可以進門的位址（`a.b.c.d`、`a.b.c.d/nn`、IPv6），以空白分隔。其他人一律 403 |

固定不變：通道入口 `127.0.0.1:18590`、健康檢查 `127.0.0.1:18591`、上面的產品埠號表。

## 什麼會通過、什麼不會

- 只有 token 網址的 Streamable HTTP 端點：`/<產品>/private_<token>/mcp`（每個產品一個網域時是
  `/private_<token>/mcp`），也就是 `claude mcp add --transport http`、Codex、Pi 用的那種。不認識的
  產品、管理介面、`/api`、舊的 SSE 端點：404。
- 127.0.0.1 和 `EDGE_REMOTE_PEERS` 以外的連線：403。
- 每個用戶端（Cloudflare 的 `CF-Connecting-IP`，沒有時用 TCP 來源）：每秒 30 個請求、瞬間 200、
  64 條連線；超過回 429。
- token 網址就是帳密。存取日誌只記產品和 `private_***`；`error_log` 固定在 `crit`，因為更低的等級會
  印出整行請求。
- 雙向串流（SSE 回應、大的工具參數），逾時 1 小時，請求上限 17 MiB。

## 日常操作

```bash
systemctl --user status woow-mcp-edge
journalctl --user -u woow-mcp-edge -f      # 已遮蔽 token 的存取日誌
tests/smoke.sh                             # 本機檢查：healthz、各種 404
```

更新：`git pull`（或重新 clone）後跑 `scripts/install.sh`。只有 unit 或產生出來的 `nginx.conf` 有變時才
重啟，那一兩秒 MCP token 網址連不上；產品本身不受影響。

## 解除安裝

`scripts/uninstall.sh` 會停止並移除 unit 和產生出來的 `nginx.conf`。通道後面所有 MCP token 網址都會
停止回應，產品照常運作。設定檔和映像會保留。通道的路由也要一起移除。

## 測試

- `tests/test_render.py`：用 repo 自己的 `ql_render`／`render_args` 產生預設值和
  `tests/fixtures/*.env` 的設定，檢查入口、允許的位址、網域、路由、埠號表和日誌遮蔽；錯誤設定會被拒絕。
- `tests/nginx-t.sh`：每一份產生結果都跑固定版本映像的 `nginx -t`。
- `tests/dryrun.sh`、`tests/lib-version.sh`、`tests/lock-release.sh`：WOOWTECH 共用的 Quadlet 檢查
  （隨 quadlet-lib 內附）。

## 授權

MIT，見 [LICENSE](LICENSE)。
