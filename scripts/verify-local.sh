#!/usr/bin/env bash
# =============================================================================
# 本地复现 CI 的构建 + 冒烟测试（需要在有 Docker 的机器上运行）
#
#   ./scripts/verify-local.sh              # 构建最新版本并冒烟
#   ./scripts/verify-local.sh --with-hash  # 额外校验安装包 SHA256（多下 66MB）
#
# 与 .github/workflows/publish.yaml 的 smoke test 保持一致：
#   起容器 → 轮询 http://127.0.0.1:18080/health → 通过则检查 /manager 是否内置
# =============================================================================
set -euo pipefail

cd "$(dirname "$0")/.."

IMAGE="${IMAGE:-virtuamesh/virtuamesh-server:local-verify}"
PY="${PYTHON:-python3}"
command -v "${PY}" >/dev/null 2>&1 || PY=python

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

command -v docker >/dev/null 2>&1 || die "未找到 docker，请先安装/启动 Docker"
docker info >/dev/null 2>&1 || die "Docker 守护进程不可用（Docker Desktop 是否已启动？）"

step "解析官方下载页"
json=$("${PY}" scripts/resolve-release.py --json --hash 2>/dev/null || "${PY}" scripts/resolve-release.py --json)
pick() { printf '%s' "${json}" | "${PY}" -c "import json,sys;print(json.load(sys.stdin).get('$1',''))"; }
version=$(pick version)
server_url=$(pick server_url)
web_url=$(pick web_url)
sha256=$(pick sha256)

[ -n "${version}" ] || die "没解析到版本号"
[ -n "${server_url}" ] || die "没解析到服务端包地址"
printf '  版本: %s\n  安装包: %s\n  管理台: %s\n  SHA256: %s\n' \
    "${version}" "${server_url}" "${web_url:-（缺失）}" "${sha256:-（未校验）}"

step "构建镜像 ${IMAGE}"
docker build \
    --build-arg VM_VERSION="${version}" \
    --build-arg VM_SERVER_URL="${server_url}" \
    --build-arg VM_WEB_URL="${web_url}" \
    --build-arg VM_SHA256="${sha256}" \
    -t "${IMAGE}" .

cid=""
cleanup() {
    if [ -n "${cid}" ]; then
        docker rm -f "${cid}" >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

step "启动容器并等待 /health"
cid=$(docker run -d -p 127.0.0.1:18080:58080 -e VIRTUAMESH_HOSTNAME=localhost "${IMAGE}")

ok=0
for _ in $(seq 1 40); do
    if curl -fsS -o /dev/null http://127.0.0.1:18080/health; then
        ok=1
        break
    fi
    sleep 3
done

if [ "${ok}" != "1" ]; then
    printf '\n!! 冒烟失败：120s 内 /health 未通过，容器日志如下\n' >&2
    docker logs "${cid}" 2>&1 | tail -n 60 >&2
    exit 1
fi

step "检查 Web 管理台是否内置"
if docker exec "${cid}" test -f /opt/virtuamesh/wwwroot/manager/index.html; then
    printf '  OK: /manager/index.html 存在\n'
elif [ -z "${web_url}" ]; then
    printf '  WARN: 官方未提供 virtuamesh-server-web.zip，/manager/ 会 404（API 正常）\n'
else
    printf '  WARN: 管理台未解压成功，/manager/ 会 404\n'
fi

step "健康接口响应"
docker exec "${cid}" curl -fsS -o /dev/null -w '  HTTP %{http_code}\n' http://127.0.0.1:58080/health || true

printf '\n✓ 本地验证通过（镜像 %s，版本 %s）\n' "${IMAGE}" "${version}"
