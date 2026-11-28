# VirtuaMesh Server

Self-hosted control plane for **VirtuaMesh** — a zero-trust virtual mesh network built on WireGuard.
This image packages the official Linux server build: control-plane API, embedded DERP relay and STUN.

- **Source** — official package `virtuamesh-server-linux-x64.tar.gz`, downloaded at build time from [virtuamesh.com/download](https://www.virtuamesh.com/download/). Nothing is compiled inside the image.
- **Base** — Ubuntu 24.04 LTS (`mcr.microsoft.com/dotnet/runtime-deps:10.0-noble`).
- **Architecture** — `linux/amd64`.
- **Tags** — `<version>` (e.g. `1.0.20261122.222600`), `1.0`, `latest`. Tags follow upstream release numbers, so pin one for reproducible deployments.

## Quick start

```bash
docker run -d --name virtuamesh-server \
  -p 58443:58443 -p 58080:58080 \
  -v "$PWD/data:/data" \
  -e VIRTUAMESH_HOSTNAME=mesh.example.com \
  virtuamesh/virtuamesh-server:latest
```

On first start the container generates a JWT signing key, a self-signed TLS certificate and a SQLite database, then creates the admin account.

```bash
docker logs virtuamesh-server | grep -i admin    # initial admin password
```

Open `https://<host>:58443/manager/` and sign in.

## Ports

| Port | Proto | Purpose | Required |
|------|-------|---------|----------|
| 58443 | TCP | HTTPS: web console, REST API, **client gRPC** | yes |
| 58080 | TCP | HTTP entry, redirects to HTTPS | no |
| 50444 | TCP | DERP WebSocket (HTTPS, HTTP/1.1) | when using relay |
| 8443 | TCP | embedded DERP relay (plain WebSocket) | when using relay |
| 53478 | UDP | STUN — needed for NAT traversal | strongly recommended |
| 53478 | TCP | STUN over TCP fallback | optional |
| 50443 | TCP | standalone gRPC (h2c), internal tooling | optional |
| 53578 | TCP | STUN health check | optional |
| 51820 | UDP | P2P / WireGuard listener | optional |

`VIRTUAMESH_HOSTNAME` must be a publicly reachable DNS name or IP — clients use it to reach the relay.

## Environment variables

| Variable | Default | Description |
|----------|---------|-------------|
| `VIRTUAMESH_HOSTNAME` | `localhost` | Public hostname advertised to clients, also the certificate CN/SAN |
| `VIRTUAMESH_PUBLIC_IP` | – | Public IP used by STUN when the host is behind NAT |
| `VIRTUAMESH_JWT_KEY` | auto-generated | JWT signing key (≥32 chars), persisted to `/data/secrets/jwt.key`. Must be identical across replicas |
| `VIRTUAMESH_ADMIN_EMAIL` | `admin@virtuamesh.com` | Initial admin account (first boot only) |
| `VIRTUAMESH_ADMIN_PASSWORD` | random, printed in logs | Initial admin password (`DISABLE` locks the default account) |
| `VIRTUAMESH_LICENSE_PATH` | `/data/licenses/virtuamesh.lic` | License file — a valid `.lic` is required to create networks and nodes |
| `VIRTUAMESH_CERT_PFX` / `VIRTUAMESH_CERT_PASSWORD` | self-signed | Mount your own certificate (PFX must include the intermediate chain) |
| `Database__Provider` | `SQLite` | `MySQL` / `PostgreSQL` / `SQLServer` for production or multi-replica |
| `Database__ConnectionString` | SQLite under `/data` | Connection string for the chosen provider |
| `Redis__Enabled` / `Redis__ConnectionString` | `false` | Required when running more than one replica |
| `MeshRelay__Port` / `MeshRelay__UseHttps` | `8443` / `false` | Embedded relay listener |
| `MeshRelay__Hostname` | `VIRTUAMESH_HOSTNAME` | Relay address handed to clients |
| `StunServer__PublicIp` | `VIRTUAMESH_PUBLIC_IP` | Address STUN advertises |
| `VIRTUAMESH_LOG_TO_FILE` | `false` | Write logs to file as well as stdout |
| `TZ` | `Asia/Shanghai` | Container timezone |

The complete list (all `Section__Key` overrides) is in the [GitHub repository](https://github.com/virtuamesh/virtuamesh-server#环境变量).

## Persistence

Everything stateful lives under `/data`:

```
/data
├── virtuamesh/server/   # SQLite database, updates
├── certs/               # self-signed PFX, or mount your own
├── secrets/             # jwt.key (chmod 700)
├── licenses/            # virtuamesh.lic
└── logs/                # only when file logging is enabled
```

Back up `/data` to migrate an installation.

## Reverse proxy

Terminate TLS at 443 and forward to the container; keep gRPC (58443) and STUN (53478/udp) on direct ports — do not put them behind an HTTP proxy.

```nginx
location / {
  proxy_pass https://127.0.0.1:58443;
  proxy_ssl_verify off;
  proxy_set_header Host $host;
  proxy_set_header X-Forwarded-Proto https;
}
location /derp {
  proxy_pass https://127.0.0.1:50444;
  proxy_ssl_verify off;
  proxy_http_version 1.1;
  proxy_set_header Upgrade $http_upgrade;
  proxy_set_header Connection "upgrade";
}
```

## Links

- Website — <https://www.virtuamesh.com>
- Downloads — <https://www.virtuamesh.com/download/>
- Documentation — <https://docs.virtuamesh.com/>
- Packaging repo / issues — <https://github.com/virtuamesh/virtuamesh-server>

## License

The image contains the official VirtuaMesh server binary and is distributed under the VirtuaMesh End User License Agreement. The Dockerfile, entrypoint and CI scripts in the packaging repository are Apache-2.0. See `NOTICE.md` for details.
