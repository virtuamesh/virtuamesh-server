# VirtuaMesh Server · Docker 镜像

[![publish-docker-image](https://github.com/virtuamesh/virtuamesh-server/actions/workflows/publish.yaml/badge.svg)](https://github.com/virtuamesh/virtuamesh-server/actions/workflows/publish.yaml)

把 **VirtuaMesh 服务端**（控制面 API + 内嵌 DERP 中继 + STUN）打包成可直接运行的 Docker 镜像。

- 镜像内容来自 **官网下载页的官方安装包** `virtuamesh-server-linux-x64.tar.gz`，不在容器里编译源码，也不包含本仓库以外的任何私货。
- 基底是 **Ubuntu 24.04 LTS (noble)**（`mcr.microsoft.com/dotnet/runtime-deps:10.0-noble`，即 .NET 10 官方 runtime-deps 默认镜像）。VirtuaMesh 服务端是 self-contained 发布，自带 .NET 运行时，镜像只补 glibc / OpenSSL / ICU 等系统依赖。
- 每天自动检查官网版本，有新版本就重新构建并推送到 Docker Hub（见「自动发布」）。

```bash
docker pull virtuamesh/virtuamesh-server:latest
```

> 本仓库只是**打包项目**，VirtuaMesh 服务端本体是闭源商业软件，使用受厂商 EULA 约束（见 `NOTICE.md`）。本仓库的 Dockerfile / 脚本 / 文档以 Apache-2.0 授权。

---

## 目录

- [快速开始](#快速开始)
- [镜像标签](#镜像标签)
- [端口](#端口)
- [环境变量](#环境变量)
- [数据持久化](#数据持久化)
- [TLS 证书](#tls-证书)
- [数据库与多实例](#数据库与多实例)
- [许可证](#许可证)
- [反向代理](#反向代理)
- [升级与回滚](#升级与回滚)
- [自动发布工作流](#自动发布工作流)
- [故障排查](#故障排查)

---

## 快速开始

### 一条命令（SQLite，自签证书，适合先跑通）

```bash
docker run -d --name virtuamesh-server \
  -p 58443:58443 -p 58080:58080 \
  -v "$PWD/virtuamesh-data:/data" \
  -e VIRTUAMESH_HOSTNAME=mesh.example.com \
  virtuamesh/virtuamesh-server:latest
```

首启会自动生成 JWT 密钥、自签 TLS 证书、SQLite 库并建表。管理员密码在日志里：

```bash
docker logs virtuamesh-server | grep -i -A3 "admin"
```

打开 `https://<服务器IP>:58443/manager/`（自签证书会告警，继续即可）。

### Docker Compose（推荐）

```bash
cp .env.example .env      # 改 VIRTUAMESH_HOSTNAME / VIRTUAMESH_PUBLIC_IP
docker compose up -d
docker compose logs -f server
```

---

## 镜像标签

| 标签 | 含义 |
| --- | --- |
| `latest` | 最新发布的官方版本 |
| `1.0.20261122.222600` | 精确版本（生产环境请钉这个，便于回滚） |
| `1.0` | 当前 minor 线的最新补丁 |

同一版本同时推送到 `ghcr.io/virtuamesh/virtuamesh-server`，可作为 Docker Hub 限流时的备选。

**架构**：仅 `linux/amd64`。官方服务端只发 `virtuamesh-server-linux-x64.tar.gz`，没有 arm64 包，所以本镜像不提供 arm64（用 QEMU 模拟跑控制面会拖垮性能，不建议）。

---

## 端口

服务端进程会**同时监听**下面这些端口；容器只需要映射你实际要用的。

| 端口 | 协议 | 用途 | 配置键 | 必须 |
| --- | --- | --- | --- | --- |
| `58080` | TCP | HTTP 入口，收到请求后 307 跳到 HTTPS。给反向代理做健康检查/跳转用 | `Server:HttpPort` | 是 |
| `58443` | TCP | **HTTPS 主入口**：Web 管理台 `/manager/`、REST `/api/v1/**`、`/health`，**客户端注册/心跳的 gRPC 也走这个端口**（gRPC over TLS / HTTP2） | `Server:HttpsPort` | 是 |
| `50443` | TCP | 独立 gRPC 监听（h2c 明文 HTTP/2），供内部服务、脚本、多实例互调；客户端不连这个端口 | `Server:GrpcPort` | 否（`0` 可关） |
| `50444` | TCP | DERP WebSocket（HTTPS，**强制 HTTP/1.1**，避开 ALPN 协商导致的 WebSocket 握手失败） | `Server:DerpWebSocketPort` | 用中继时必开 |
| `8443` | TCP | **内嵌 DERP 中继**监听端口（默认明文 WebSocket；证书统一由 58443 负责） | `MeshRelay:Port` / `MeshRelay:UseHttps` | 用中继时必开 |
| `53478` | UDP | STUN（NAT 穿透、P2P 打洞）。**UDP 必须放行，否则节点只能走中继** | `StunServer:UdpPort` | 强烈建议 |
| `53478` | TCP | STUN over TCP（UDP 被封的网络里的兜底） | `StunServer:TcpPort` | 可选 |
| `53578` | TCP | STUN 自身的健康检查端口 | `StunServer:HealthCheckPort` | 可选 |
| `51820` | UDP | P2P / WireGuard 监听 | `P2P:WireGuardPort` | 可选 |
| `53479` | UDP | STUN alternate 端口（RFC 5780 双地址行为） | `StunServer:AlternatePort` | 可选 |

**最少要开**：`58443`（管后台 + 客户端连上来）+ `53478/udp`（打洞）；再想用内嵌中继就加 `8443`。`50443` 只有自建工具/多实例互调才需要。

客户端实际拿到的中继地址由 `MeshRelay:Hostname` 决定，**必须是公网可达的域名或 IP**；填 `localhost` 会导致远端客户端连不上中继（只能靠 P2P，跨 NAT 就废了）。

---

## 环境变量

三类变量：

1. **`VIRTUAMESH_*`** —— 程序自己读的（优先级最高，覆盖配置文件）
2. **`Section__Key`** —— ASP.NET Core 配置节覆盖，`__` 等价于 JSON 里的 `:`
3. **`VM_*`** —— 只给容器入口脚本用的（不传进程序）

### 1. 程序读取的 `VIRTUAMESH_*`

| 变量 | 默认值 | 作用 | 备注 |
| --- | --- | --- | --- |
| `VIRTUAMESH_JWT_KEY` | 自动生成 | JWT 签名密钥 | **≥32 字符**，缺失时进程拒绝启动。镜像内留空会在首启生成并持久化到 `/data/secrets/jwt.key`。多实例必须全部一致 |
| `VIRTUAMESH_DERP_AUTOREGISTER_SECRET` | 自动生成 | DERP 节点自注册密钥 | 仅 `MeshRelay__AutoRegister=true` 时用；缺失时匿名注册接口 fail-closed（拒绝） |
| `VIRTUAMESH_ADMIN_EMAIL` | `admin@virtuamesh.com` | 初始管理员邮箱 | 只在首次建库时生效 |
| `VIRTUAMESH_ADMIN_PASSWORD` | 随机生成 | 初始管理员密码 | 强度要求 ≥12 位含大小写+数字+符号；`DISABLE` 表示锁定默认管理员（接 OIDC/SSO 时用） |
| `VIRTUAMESH_SEED_DEMO_USERS` | 未设置 | 设为 `true` 创建演示只读账号 | **仅演示环境**，生产别开（公开口令） |
| `VIRTUAMESH_LICENSE_PATH` | `/opt/virtuamesh/licenses/virtuamesh.lic` | 许可证文件路径 | 镜像里只要把 `virtuamesh.lic` 放进 `/data/licenses/` 就会自动指向它 |
| `VIRTUAMESH_LOG_TO_FILE` | 镜像设为 `false` | 是否写文件日志 | 容器里建议 `false`，日志交给 `docker logs` / Loki |
| `VIRTUAMESH_LOG_RETENTION_DAYS` | `30` | 文件日志保留天数 | 仅在开启文件日志时有意义 |
| `VIRTUAMESH_DB_PROVIDER` | 跟随配置 | 强制数据库类型 `mysql`/`postgresql`/`sqlserver`/`sqlite` | 一般用 `Database__Provider` 更直观 |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | `http://localhost:4317` | OpenTelemetry 导出端点 | 有 Collector 时配 |
| `OTEL_TRACES_SAMPLER_ARG` | `0.1` | 采样率 | |
| `GEOLITE2_CITY_DB_PATH` | 无 | GeoLite2 City 库路径 | 节点地理位置展示用，需自备 mmdb |
| `ASPNETCORE_ENVIRONMENT` | 镜像内 `Production` | 运行环境 | 一般不要改 |

### 2. 容器入口脚本使用的 `VM_*` / `VIRTUAMESH_*`

| 变量 | 默认值 | 作用 |
| --- | --- | --- |
| `VM_DATA_DIR` | `/data` | 持久化根目录（改这个就要同步改挂载点） |
| `VIRTUAMESH_HOSTNAME` | `localhost` | 对外域名，写入中继宣告地址 + 自签证书 CN/SAN |
| `VIRTUAMESH_PUBLIC_IP` | 空 | 公网 IP，写入 `StunServer__PublicIp`（NAT 后必须填） |
| `VIRTUAMESH_CERT_PFX` | 空 | 正式证书 PFX 路径；不给就用 `/data/certs/virtuamesh.pfx`，再没有就生成自签 |
| `VIRTUAMESH_CERT_PASSWORD` | `virtuamesh` | PFX 口令 |
| `TZ` | `Asia/Shanghai` | 时区 |

### 3. 配置节覆盖（`__` 分隔）

最常用的几组，完整列表见 `Server/scripts/appsettings.Production.example.json`（源码仓库）。

| 变量 | 默认值 | 作用 |
| --- | --- | --- |
| `Server__HttpPort` | `58080` | HTTP 端口 |
| `Server__HttpsPort` | `58443` | HTTPS 端口 |
| `Server__GrpcPort` | `50443` | gRPC 端口，`0` 表示关闭 |
| `Server__DerpWebSocketPort` | `50444` | DERP WebSocket 端口 |
| `Server__CertificatePath` | `/data/certs/...` | PFX 路径（入口脚本会填） |
| `Server__CertificatePassword` | — | PFX 口令 |
| `Database__Provider` | `SQLite` | `SQLite` / `MySQL` / `PostgreSQL` / `SQLServer` |
| `Database__ConnectionString` | `Data Source=/data/virtuamesh/server/virtuamesh.db` | 连接串 |
| `Database__EnableRetryOnFailure` | `true` | 数据库抖动重试（MySQL 建议开） |
| `Redis__Enabled` | `false` | 多实例必须 `true`（分布式锁/限流/跨节点事件） |
| `Redis__ConnectionString` | 空 | `host:6379,password=xxx,defaultDatabase=0,abortConnect=false` |
| `MeshRelay__Enabled` | `true` | 是否启用内嵌 DERP 中继 |
| `MeshRelay__Port` | 镜像内 `8443` | 中继监听端口（官方 Production 配置是 58443，容器里改开避免和 HTTPS 冲突） |
| `MeshRelay__UseHttps` | 镜像内 `false` | 中继是否走 TLS（前置反代终结 TLS 时保持 `false`） |
| `MeshRelay__Hostname` | `VIRTUAMESH_HOSTNAME` | 客户端连接中继用的域名 |
| `MeshRelay__AutoRegister` | 镜像内 `false` | 是否把本机中继注册到控制面（多区域组网时开） |
| `MeshRelay__MeshEnabled` | `false` | 多区域 DERP mesh 转发 |
| `MeshRelay__MeshPeers` | `[]` | mesh 对端列表（JSON） |
| `StunServer__Enabled` | `true` | 是否启用 STUN |
| `StunServer__PublicIp` | `VIRTUAMESH_PUBLIC_IP` | STUN 反射地址 |
| `StunServer__Realm` | `virtuamesh.com` | STUN realm |
| `P2P__Enabled` | `true` | 是否启用 P2P 直连 |
| `P2P__WireGuardPort` | `51820` | P2P WireGuard 端口 |
| `IpAllocation__DefaultCidr` | `100.64.0.0/24` | 虚拟网段（IPv4） |
| `IpAllocation__DefaultCidrV6` | `fd9e:6f2c:3a08::/48` | 虚拟网段（IPv6） |
| `Updates__PublicBaseUrl` | `https://www.virtuamesh.com` | 客户端更新包下载域名 |
| `Updates__Directory` | `/data/virtuamesh/server/updates` | 更新包本地目录 |
| `Scim__Token` | 空 | SCIM 2.0 bearer token（空=接口 404） |
| `Maintenance__DrainToken` | 空 | 滚动升级排空令牌（空=接口 404） |
| `Oidc__Enabled` / `Oidc__Authority` / `Oidc__ClientId` / `Oidc__ClientSecret` | `false` / 空 | 企业 SSO 登录 |

---

## 数据持久化

全部状态都在 `/data` 一个卷里，备份它就能整体迁移：

```
/data
├── virtuamesh/server/
│   ├── virtuamesh.db        # 默认 SQLite 库（换成 MySQL 后不再使用）
│   ├── logs/                # 开启文件日志时的滚动日志
│   └── updates/             # 客户端更新包目录
├── certs/
│   ├── self-signed.pfx      # 未挂载正式证书时自动生成
│   └── virtuamesh.pfx       # 放这里会被自动采用
├── secrets/
│   ├── jwt.key              # 自动生成的 JWT 密钥（0700）
│   └── derp-register.key    # 自动生成的 DERP 注册密钥
└── licenses/
    └── virtuamesh.lic       # 放这里即自动生效
```

```bash
# 冷备份（SQLite 也适用：先停容器）
docker compose stop server
tar czf virtuamesh-backup-$(date +%F).tar.gz data/
docker compose start server
```

---

## TLS 证书

优先级：`VIRTUAMESH_CERT_PFX` → `/data/certs/virtuamesh.pfx` → 自动生成自签证书。

挂正式证书：

```bash
# 证书链必须包含中间证书，否则 Android 客户端会握手失败
openssl pkcs12 -export -out data/certs/virtuamesh.pfx \
  -inkey privkey.pem -in fullchain.pem -passout pass:你的口令

docker run ... -e VIRTUAMESH_CERT_PASSWORD=你的口令 ...
```

证书文件被替换后**无需重启**：程序会监视 PFX 并在新连接上使用新证书。

---

## 数据库与多实例

默认 SQLite 只适合单机。要多副本 / 高可用，改 MySQL + Redis：

```yaml
services:
  server:
    environment:
      Database__Provider: MySQL
      Database__ConnectionString: "Server=mysql;Port=3306;Database=virtuamesh;User Id=virtuamesh;Password=***;Charset=utf8mb4;SslMode=None;AllowPublicKeyRetrieval=True;"
      Redis__Enabled: "true"
      Redis__ConnectionString: "redis:6379,password=***,defaultDatabase=0,abortConnect=false"
      VIRTUAMESH_JWT_KEY: "所有实例必须完全一致"
```

表结构由程序首启自动创建（幂等），不需要手工执行 SQL；`database-init-*.sql` 只是给 DBA 审计用的。

Redis 必须用**内网地址**，不要用 mesh 虚拟 IP——客户端重启会导致限流/锁全部超时。

---

## 许可证

未导入 `.lic` 时服务能启动，但创建网络 / 节点 / ACL 会被拒绝（免费版也需要在 virtuamesh.com 领取）：

```bash
cp virtuamesh.lic data/licenses/
docker compose restart server
```

---

## 反向代理

把 443 交给 Nginx/Caddy，服务端只暴露回环：

```nginx
server {
  listen 443 ssl http2;
  server_name mesh.example.com;
  ssl_certificate     /etc/nginx/certs/fullchain.pem;
  ssl_certificate_key /etc/nginx/certs/privkey.pem;

  # Web 管理台 + REST
  location / {
    proxy_pass https://127.0.0.1:58443;
    proxy_ssl_verify off;              # 上游是自签证书时
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-Proto https;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
  }

  # DERP WebSocket 必须单独转发，并允许 Upgrade
  location /derp {
    proxy_pass https://127.0.0.1:50444;
    proxy_ssl_verify off;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_read_timeout 3600s;
  }
}
```

⚠️ gRPC（50443）和 STUN（53478/udp）**不要**塞进 HTTP 反代，直接映射端口即可。

---

## 升级与回滚

```bash
# 升级到新的精确版本
docker compose pull && docker compose up -d

# 回滚
VM_TAG=1.0.20261122.222600 docker compose up -d
```

数据库迁移是向前兼容的一次性升级（程序启动时执行），**降级大版本前请先备份 `/data`**。

---

## 自动发布工作流

仓库内置 `.github/workflows/publish.yaml`：

**触发方式与模式**

| 触发 | 行为 |
| --- | --- |
| 每天 03:20 UTC | 有新版本则构建并推送 |
| 打 `v*` tag | 构建该版本并推送 |
| 手动 `workflow_dispatch` | 可指定版本、强制重建、取消勾选 `push_image` 只验证 |
| **推送 main 分支** | **只做验证构建 + 冒烟，不推送镜像** |
| 未配置 `DOCKERHUB_TOKEN` | 自动降级为验证模式：`docker build` + 冒烟，不推送、不发 Release |

1. **触发**：每天 `03:20 UTC` 定时 + 手动 `workflow_dispatch` + 打 `v*` tag + 推 `main`（仅验证）。
2. **查版本**：`scripts/resolve-release.py` 读 `https://api.virtuamesh.com/client/download/releases`，取 `latest.version` 与 `files[].filePath`（绝对 URL，**不按版本号拼路径**，官方存在文件仍在上一个版本目录的情况）。
3. **查重**：查 Docker Hub 上是否已有 `${VERSION}` 标签，有就跳过（`force` 可强制重建）。
4. **校验**：下载安装包算 SHA256，作为 `VM_SHA256` 传入构建，Dockerfile 内 `sha256sum -c` 二次校验。
5. **构建推送**：`docker/build-push-action` 推 Docker Hub + GHCR，带 provenance/SBOM。
6. **冒烟测试**：临时起容器，轮询 `http://127.0.0.1:18080/health`，120 秒不通则构建失败（不会推坏镜像）。
7. **发版**：`gh release create v<版本>`，正文含拉取命令与安装包校验和。

需要的 Secrets：`DOCKERHUB_USERNAME`、`DOCKERHUB_TOKEN`（**Access Token，不是密码**；权限 Read & Write）。
命名空间不是 `virtuamesh` 时，在仓库 Variables 里加 `DOCKERHUB_NAMESPACE`（workflow 会用它替换默认值），无需改代码。

本地手动构建：

```bash
python3 scripts/resolve-release.py --hash        # 拿到三个值
docker build \
  --build-arg VM_VERSION=1.0.20261122.222600 \
  --build-arg VM_SERVER_URL=<server_url> \
  --build-arg VM_WEB_URL=<web_url> \
  --build-arg VM_SHA256=<sha256> \
  -t virtuamesh/virtuamesh-server:dev .
```

一条命令复现 CI 的「构建 + 冒烟」（需要本机有 Docker）：

```bash
./scripts/verify-local.sh              # 解析最新版本 → build → 起容器 → 轮询 /health
./scripts/verify-local.sh --with-hash  # 同上，额外校验安装包 SHA256
```

---

## 故障排查

| 现象 | 原因 / 处理 |
| --- | --- |
| 容器反复重启，日志报 `JWT key is not configured` | 显式传了空的 `VIRTUAMESH_JWT_KEY=""`。要么不传（自动生成），要么给 ≥32 字符的值 |
| 启动即退出，报证书相关异常 | `/data/certs` 不可写，自签证书生成失败。检查卷权限 |
| `/manager/` 返回 404 | 构建时 `VM_WEB_URL` 拿不到（`virtuamesh-server-web.zip`），API 正常但管理台缺失。重建镜像即可 |
| 客户端能连 58443 但显示“中继不可用” | `MeshRelay__Hostname` 是 `localhost`，或 8443/50444 没映射 |
| 所有节点都走中继、延迟高 | 53478/udp 未放行（云安全组 + 宿主防火墙都要放） |
| 浏览器 `ERR_CERT_AUTHORITY_INVALID` | 用的是自签证书。换正式证书或把 CA 装进客户端信任库 |
| Android 客户端握手失败 | PFX 里缺中间证书，用 `fullchain.pem` 重新打包 |
| `health: starting` 一直不 healthy | 首启建库较慢；`docker logs` 看是否卡在数据库连接（多实例配错 MySQL 地址） |

诊断辅助：`GET /health`（存活）、`GET /health/ready`（就绪）、`GET /health/detail`（依赖明细）、`GET /api/v1/health-status/diagnostics`（端口自检，会列出每个端口是否在监听）。

---

## 许可

- 本仓库的构建脚本与文档：Apache-2.0
- VirtuaMesh 服务端二进制：厂商 EULA（`NOTICE.md`），**镜像仅为分发便利，不构成额外授权**
- 基底镜像与系统包：各自原有许可
