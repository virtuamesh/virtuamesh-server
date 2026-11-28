# syntax=docker/dockerfile:1.7
# =============================================================================
# VirtuaMesh Server —— 官方下载页二进制包的容器封装
# -----------------------------------------------------------------------------
# 本镜像不在容器里编译任何源码：直接把官方下载页（www.virtuamesh.com/download）
# 发布的 virtuamesh-server-linux-x64.tar.gz 解包进镜像，因此
#   · 不需要 .NET SDK / 源码 / 私有仓库权限，谁都能构建
#   · 镜像内容 == 官网安装包内容，便于核对
#
# 基底：mcr.microsoft.com/dotnet/runtime-deps:10.0-bookworm-slim
#       = Debian 12 (bookworm) slim + .NET 自包含程序所需的原生依赖
#         (glibc / libssl3 / libicu / zlib / krb5)。
#       VirtuaMesh 服务端是 self-contained 发布（自带 .NET 运行时），
#       所以只需要这些系统库，不需要 aspnet 镜像。
#
# 架构：官方仅提供 linux-x64 服务端包 → 本镜像只支持 linux/amd64。
#       （ARM64 服务器请走源码构建或等官方出 arm64 包，不要在 amd64 镜像上跑 QEMU。）
# =============================================================================

ARG BASE_IMAGE=mcr.microsoft.com/dotnet/runtime-deps:10.0-bookworm-slim
FROM ${BASE_IMAGE}

ARG VM_VERSION=unknown
ARG VM_SERVER_URL=""
ARG VM_WEB_URL=""
ARG VM_SHA256=""

LABEL org.opencontainers.image.title="VirtuaMesh Server" \
      org.opencontainers.image.description="VirtuaMesh 控制面（REST/gRPC API + 内嵌 DERP 中继 + STUN），由官方 Linux 安装包封装" \
      org.opencontainers.image.version="${VM_VERSION}" \
      org.opencontainers.image.url="https://www.virtuamesh.com/download/" \
      org.opencontainers.image.source="https://github.com/virtuamesh/virtuamesh-server" \
      org.opencontainers.image.vendor="VirtuaMesh" \
      org.opencontainers.image.licenses="LicenseRef-VirtuaMesh-EULA" \
      org.opencontainers.image.base.name="docker.io/library/debian:bookworm-slim"

ENV DEBIAN_FRONTEND=noninteractive \
    ASPNETCORE_ENVIRONMENT=Production \
    DOTNET_EnableDiagnostics=0 \
    VIRTUAMESH_LOG_TO_FILE=false \
    TZ=Asia/Shanghai \
    APP_HOME=/opt/virtuamesh \
    VM_DATA_DIR=/data

# curl: 容器内健康检查 + 首次启动的依赖自检
# openssl: 未挂载证书时生成自签 PFX
# unzip: 解出 Web 管理台（virtuamesh-server-web.zip）
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        openssl \
        unzip \
        tzdata \
        procps \
        libcap2-bin; \
    rm -rf /var/lib/apt/lists/*

WORKDIR ${APP_HOME}

# ---- 官方服务端包 -----------------------------------------------------------
# VM_SERVER_URL 由工作流解析下载页接口后传入，形如：
#   https://download.virtuamesh.com/upload/download/<版本>/virtuamesh-server-linux-x64.tar.gz
# 注意：版本号目录与“最新版本号”不一定一致（官方存在文件仍在上一个版本目录的情况），
#      所以这里直接用绝对 URL，不自己拼版本路径。
RUN set -eux; \
    test -n "${VM_SERVER_URL}" || { echo "ERROR: 必须通过 --build-arg VM_SERVER_URL 指定官方服务端包地址" >&2; exit 1; }; \
    curl -fsSL --retry 3 --retry-delay 5 --connect-timeout 20 -o /tmp/server.tgz "${VM_SERVER_URL}"; \
    if [ -n "${VM_SHA256}" ]; then \
        echo "${VM_SHA256}  /tmp/server.tgz" | sha256sum -c -; \
    fi; \
    tar -xzf /tmp/server.tgz -C "${APP_HOME}"; \
    rm -f /tmp/server.tgz; \
    chmod +x "${APP_HOME}/VirtuaMesh.Api"; \
    test -x "${APP_HOME}/VirtuaMesh.Api"; \
    rm -f "${APP_HOME}"/*.pdb || true

# ---- Web 管理台（/manager/） ------------------------------------------------
# 服务端 tar 包里不含 wwwroot/manager，必须另取 virtuamesh-server-web.zip。
# 取不到时不让构建失败（API 仍可运行），但会在构建日志里明确警告。
RUN set -eux; \
    mkdir -p "${APP_HOME}/wwwroot"; \
    if [ -n "${VM_WEB_URL}" ]; then \
        if curl -fsSL --retry 3 --retry-delay 5 --connect-timeout 20 -o /tmp/web.zip "${VM_WEB_URL}"; then \
            unzip -oq /tmp/web.zip -d "${APP_HOME}/wwwroot" || true; \
        else \
            echo "WARN: virtuamesh-server-web.zip 下载失败，/manager/ 将返回 404" >&2; \
        fi; \
        rm -f /tmp/web.zip; \
    fi; \
    if [ -f "${APP_HOME}/wwwroot/manager/index.html" ]; then \
        echo "OK: Web 管理台已内置 /manager/index.html"; \
    else \
        echo "WARN: 未内置 Web 管理台，/manager/ 将返回 404（API 不受影响）" >&2; \
    fi

# ---- 运行期目录 -------------------------------------------------------------
# /data            持久化根目录（SQLite / 证书 / JWT 密钥 / 许可证 / 日志）
# /data/virtuamesh/server  默认 SQLite 库与 updates 目录（来自 appsettings.Production.json）
RUN set -eux; \
    mkdir -p \
        "${VM_DATA_DIR}/virtuamesh/server" \
        "${VM_DATA_DIR}/virtuamesh/server/updates" \
        "${VM_DATA_DIR}/certs" \
        "${VM_DATA_DIR}/secrets" \
        "${VM_DATA_DIR}/licenses" \
        "${VM_DATA_DIR}/logs"; \
    chmod 700 "${VM_DATA_DIR}/secrets"

COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

VOLUME ["/data"]

# 58080 HTTP（跳 HTTPS） | 58443 HTTPS/REST/gRPC over TLS | 50443 gRPC(h2c)
# 50444 DERP WebSocket（HTTPS，强制 HTTP/1.1） | 8443 内嵌中继（默认明文 WS）
# 53478 STUN(TCP/UDP) | 53578 STUN 健康检查 | 51820 P2P WireGuard(UDP)
EXPOSE 58080 58443 50443 50444 8443 53478/tcp 53478/udp 53578 51820/udp

# HTTP 端口按设计会 307 跳 HTTPS，3xx 也算“进程在正常应答”
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=5 \
    CMD curl -fsS -o /dev/null http://127.0.0.1:58080/health \
        || curl -fsSk -o /dev/null https://127.0.0.1:58443/health \
        || exit 1

ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
CMD ["/opt/virtuamesh/VirtuaMesh.Api"]
