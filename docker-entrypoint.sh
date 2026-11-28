#!/bin/sh
# =============================================================================
# VirtuaMesh Server 容器入口
# 职责：
#   1. 准备 /data 持久化目录
#   2. 缺少 JWT 密钥 / DERP 注册密钥时自动生成并持久化（只在首次）
#   3. 未挂载正式证书时生成自签 PFX（否则 Kestrel 的 HTTPS 监听会启动失败）
#   4. 把容器友好的默认值写进环境变量，再 exec 官方二进制（PID 1，能收 SIGTERM）
# =============================================================================
set -eu

log() { printf '[entrypoint] %s\n' "$*"; }
die() { printf '[entrypoint] ERROR: %s\n' "$*" >&2; exit 1; }

APP_HOME="${APP_HOME:-/opt/virtuamesh}"
DATA_DIR="${VM_DATA_DIR:-/data}"
CERT_DIR="${DATA_DIR}/certs"
SECRET_DIR="${DATA_DIR}/secrets"
LICENSE_DIR="${DATA_DIR}/licenses"

mkdir -p \
    "${DATA_DIR}/virtuamesh/server" \
    "${DATA_DIR}/virtuamesh/server/updates" \
    "${CERT_DIR}" \
    "${SECRET_DIR}" \
    "${LICENSE_DIR}" \
    "${DATA_DIR}/logs"
chmod 700 "${SECRET_DIR}" 2>/dev/null || true

[ -x "${APP_HOME}/VirtuaMesh.Api" ] || die "${APP_HOME}/VirtuaMesh.Api 不存在，镜像构建不完整"

# ---------------------------------------------------------------------------
# 1) JWT 签名密钥（>=32 字符，缺失时进程会拒绝启动）
# ---------------------------------------------------------------------------
if [ -z "${VIRTUAMESH_JWT_KEY:-}" ]; then
    if [ ! -s "${SECRET_DIR}/jwt.key" ]; then
        (umask 077; openssl rand -base64 48 > "${SECRET_DIR}/jwt.key")
        log "已生成随机 JWT 密钥：${SECRET_DIR}/jwt.key（多实例请改用外部统一密钥）"
    else
        log "复用已有 JWT 密钥：${SECRET_DIR}/jwt.key"
    fi
    VIRTUAMESH_JWT_KEY="$(cat "${SECRET_DIR}/jwt.key")"
    export VIRTUAMESH_JWT_KEY
fi

# ---------------------------------------------------------------------------
# 2) DERP 自注册密钥（仅在 MeshRelay:AutoRegister=true 时被用到）
#    - 默认不开自注册（单机部署不需要），因此这里只做“有就复用/没有就生成”
#    - 生成后持久化，多机 / 多区域共用同一密钥时必须显式注入同一个值
# ---------------------------------------------------------------------------
if [ -z "${VIRTUAMESH_DERP_AUTOREGISTER_SECRET:-}" ] && [ "${MeshRelay__AutoRegister:-false}" = "true" ]; then
    if [ ! -s "${SECRET_DIR}/derp-register.key" ]; then
        (umask 077; openssl rand -base64 48 > "${SECRET_DIR}/derp-register.key")
        log "已生成随机 DERP 注册密钥：${SECRET_DIR}/derp-register.key"
    fi
    VIRTUAMESH_DERP_AUTOREGISTER_SECRET="$(cat "${SECRET_DIR}/derp-register.key")"
    export VIRTUAMESH_DERP_AUTOREGISTER_SECRET
fi

# ---------------------------------------------------------------------------
# 3) TLS 证书
#    优先用挂载的 PFX（VIRTUAMESH_CERT_PFX 或 /data/certs/virtuamesh.pfx），
#    否则生成一张自签证书，保证 58443 / 50444 两个 HTTPS 端口能起来。
# ---------------------------------------------------------------------------
CERT_PASS="${VIRTUAMESH_CERT_PASSWORD:-}"
CERT_PFX="${VIRTUAMESH_CERT_PFX:-}"
if [ -z "${CERT_PFX}" ] && [ -f "${CERT_DIR}/virtuamesh.pfx" ]; then
    CERT_PFX="${CERT_DIR}/virtuamesh.pfx"
fi

if [ -z "${CERT_PFX}" ]; then
    CERT_PFX="${CERT_DIR}/self-signed.pfx"
    CERT_PASS="${CERT_PASS:-virtuamesh}"
fi

if [ ! -f "${CERT_PFX}" ]; then
    HOST="${VIRTUAMESH_HOSTNAME:-localhost}"
    log "未找到证书，为 ${HOST} 生成自签证书：${CERT_PFX}"
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -sha256 \
        -keyout "${CERT_DIR}/.self-signed.key" \
        -out "${CERT_DIR}/.self-signed.crt" \
        -subj "/CN=${HOST}" \
        -addext "subjectAltName=DNS:${HOST},DNS:localhost,IP:127.0.0.1" >/dev/null 2>&1 \
        || die "自签证书生成失败（该发行版 openssl 缺少 -addext？）"
    openssl pkcs12 -export \
        -out "${CERT_PFX}" \
        -inkey "${CERT_DIR}/.self-signed.key" \
        -in "${CERT_DIR}/.self-signed.crt" \
        -passout "pass:${CERT_PASS}" >/dev/null 2>&1 \
        || die "PFX 打包失败"
    rm -f "${CERT_DIR}/.self-signed.key" "${CERT_DIR}/.self-signed.crt"
    log "自签证书已生成，口令见 VIRTUAMESH_CERT_PASSWORD（默认 virtuamesh）"
fi

Server__CertificatePath="${Server__CertificatePath:-${CERT_PFX}}"
Server__CertificatePassword="${Server__CertificatePassword:-${CERT_PASS}}"
export Server__CertificatePath Server__CertificatePassword

# ---------------------------------------------------------------------------
# 4) 容器内固定端口（与 EXPOSE / 文档一致）
#    服务端会同时监听这 4 个端口，容器只映射需要的即可。
# ---------------------------------------------------------------------------
: "${Server__HttpPort:=58080}";           export Server__HttpPort
: "${Server__HttpsPort:=58443}";          export Server__HttpsPort
: "${Server__GrpcPort:=50443}";           export Server__GrpcPort
: "${Server__DerpWebSocketPort:=50444}";  export Server__DerpWebSocketPort

# ---------------------------------------------------------------------------
# 5) 内嵌 DERP 中继
#    Production 配置默认 58443 + HTTPS，会和 Kestrel 的 HTTPS 端口重合；
#    容器里改为独占 8443 明文 WebSocket（证书统一由 58443 那套负责），
#    这也是官方 deploy/docker-compose.yml 的做法。
# ---------------------------------------------------------------------------
: "${MeshRelay__Port:=8443}";                             export MeshRelay__Port
: "${MeshRelay__UseHttps:=false}";                        export MeshRelay__UseHttps
: "${MeshRelay__Hostname:=${VIRTUAMESH_HOSTNAME:-localhost}}"; export MeshRelay__Hostname
# 单机部署不需要自注册；要做多区域 DERP 网格时置 true，并注入同一份注册密钥
: "${MeshRelay__AutoRegister:=false}";                    export MeshRelay__AutoRegister

# 客户端拿到的中继地址 / STUN 反射地址必须是外网可达的域名或 IP
if [ -n "${VIRTUAMESH_PUBLIC_IP:-}" ]; then
    : "${StunServer__PublicIp:=${VIRTUAMESH_PUBLIC_IP}}"
    export StunServer__PublicIp
    log "STUN 对外宣告地址：${StunServer__PublicIp}"
fi

# ---------------------------------------------------------------------------
# 6) 许可证（可选）
#    未导入 .lic 时服务能启动，但创建网络/节点会被拒绝（免费版同样需要在
#    virtuamesh.com 领取许可）。把 virtuamesh.lic 放进 /data/licenses/ 即可。
# ---------------------------------------------------------------------------
if [ -f "${LICENSE_DIR}/virtuamesh.lic" ]; then
    : "${VIRTUAMESH_LICENSE_PATH:=${LICENSE_DIR}/virtuamesh.lic}"
    export VIRTUAMESH_LICENSE_PATH
    log "检测到许可证：${VIRTUAMESH_LICENSE_PATH}"
fi

log "版本标签=${VM_VERSION:-unknown} 数据目录=${DATA_DIR} 管理员=${VIRTUAMESH_ADMIN_EMAIL:-admin@virtuamesh.com}"
log "端口 HTTP=${Server__HttpPort} HTTPS=${Server__HttpsPort} gRPC=${Server__GrpcPort} DERP-WS=${Server__DerpWebSocketPort} 中继=${MeshRelay__Port}"

cd "${APP_HOME}"
exec "$@"
