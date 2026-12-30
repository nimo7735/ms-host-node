# ms-host-node

Lightweight container running official `nginx` (Debian bookworm) + `sing-box` (VLESS over WebSocket) designed for low-memory PaaS platforms (e.g. 0.25 vCPU / 512 MB RAM such as Ghaymah Cloud or Docker-based hosts).

No secrets, UUIDs, or IPs are stored in this repository or built into the image. All sensitive parameters are injected at runtime via environment variables.

## Environment Variables

| Variable | Required | Default | Description |
| :--- | :--- | :--- | :--- |
| `UUID` | **Yes** | *(none)* | Standard 36-char UUIDv4 for VLESS authentication. Container exits immediately if omitted or invalid. |
| `WS_PATH` | Recommended | Deterministic `/s-<16hex>` derived from `UUID` | WebSocket path (leading `/` added automatically if omitted). Setting an explicit random path is recommended; if omitted, a non-guessable path is deterministically derived from `UUID` so it remains stable across cold starts and restarts. |
| `PORT` | No | `8080` | External HTTP listen port for nginx (non-root compatible). |
| `LOG_LEVEL` | No | `warn` | `sing-box` log level (`trace`, `debug`, `info`, `warn`, `error`, `fatal`, `panic`). |
| `GOMEMLIMIT` | No | `384MiB` | Go runtime soft memory limit to prevent OOM on 512 MB plans. |

## Endpoints

- `GET /` — Static status page (`HTTP 200`).
- `GET /healthz` — Lightweight readiness/liveness probe (`HTTP 200 ok`).
- `GET <WS_PATH>` — WebSocket upgrade endpoint proxied to `sing-box` on `127.0.0.1:10000` (supports `early_data` via `Sec-WebSocket-Protocol`).

## Local Build & Verification

```bash
docker build -t ms-host-node:test .
docker run --rm -p 8080:8080 \
  -e UUID=<your-uuid-v4> \
  -e WS_PATH=/<your-custom-path> \
  ms-host-node:test
```
