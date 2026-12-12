#!/usr/bin/env bash
# Fresh MetaCubeXD All-in-One installer. Legacy files are migration inputs only.
set -Eeuo pipefail
MODE="${1:-install}"
case "$MODE" in install|update|reconfigure-ports) ;; *) printf '用法：install.sh [install|update]\n' >&2; exit 2 ;; esac
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
MODULE="$(cd -- "$HERE/.." && pwd)"
ROOT="$(cd -- "$MODULE/.." && pwd)"
# shellcheck source=./common.sh
source "$HERE/common.sh"
# shellcheck source=./migrate.sh
source "$HERE/migrate.sh"
must_be_root
# Native mode reuses data/all-in-one. Never start both writers at the same time.
# This is a safety check only; all original Docker install/update steps follow.
if command -v systemctl >/dev/null 2>&1 &&
   { systemctl is-active --quiet deploy-mihomo.service ||
     systemctl is-enabled --quiet deploy-mihomo.service; }; then
    die "检测到宿主机 Mihomo 正在运行或设置为开机启动；切回 Docker 前请先执行 systemctl disable --now deploy-mihomo，避免重启后两种模式争用端口/配置"
fi
docker_ready
load_settings "$ROOT"

MIHOMO_MIXED_PORT="${MIHOMO_MIXED_PORT:-7011}"
MIHOMO_API_PORT="${MIHOMO_API_PORT:-7012}"         # Backwards-compatible name: Web/Agent
MIHOMO_CORE_API_PORT="${MIHOMO_CORE_API_PORT:-7013}"
MIHOMO_PROXY_BIND_IP="${MIHOMO_PROXY_BIND_IP:-127.0.0.1}"
MIHOMO_API_BIND_IP="${MIHOMO_API_BIND_IP:-0.0.0.0}"
MIHOMO_CORE_API_BIND_IP="${MIHOMO_CORE_API_BIND_IP:-0.0.0.0}"
MIHOMO_PROXY_USER="${MIHOMO_PROXY_USER:-deploy}"
TZ="${TZ:-Asia/Shanghai}"

for key in MIHOMO_MIXED_PORT MIHOMO_API_PORT MIHOMO_CORE_API_PORT; do
    check_port "$key" "${!key}"
done
(( 10#$MIHOMO_MIXED_PORT != 10#$MIHOMO_API_PORT &&
   10#$MIHOMO_MIXED_PORT != 10#$MIHOMO_CORE_API_PORT &&
   10#$MIHOMO_API_PORT != 10#$MIHOMO_CORE_API_PORT )) ||
    die "7011 代理、7012 Web 和 7013 内核 API 的宿主机端口不能冲突"
for key in MIHOMO_PROXY_BIND_IP MIHOMO_API_BIND_IP MIHOMO_CORE_API_BIND_IP; do
    check_ipv4 "$key" "${!key}"
done
assert_our_container
if [ "$MODE" = update ]; then
    docker container inspect mihomo >/dev/null 2>&1 ||
        die "尚无已安装的 Mihomo 容器，请先运行 sudo bash deploy.sh mihomo"
fi
if [[ "$MODE" == reconfigure-ports ]]; then
    [[ -n "${MIHOMO_API_SECRET:-}" && -n "${MIHOMO_CONTROL_TOKEN:-}" ]] || die "已有认证配置不可用"
else
    secret_when_blank MIHOMO_API_SECRET
    secret_when_blank MIHOMO_CONTROL_TOKEN
fi
export MIHOMO_MIXED_PORT MIHOMO_API_PORT MIHOMO_CORE_API_PORT
export MIHOMO_PROXY_BIND_IP MIHOMO_API_BIND_IP MIHOMO_CORE_API_BIND_IP
export MIHOMO_API_SECRET MIHOMO_CONTROL_TOKEN TZ

IMAGE_SOURCES_LIB="$ROOT/deploy/lib/image-sources.sh"
[ -f "$IMAGE_SOURCES_LIB" ] || IMAGE_SOURCES_LIB="$ROOT/lib/image-sources.sh"
[ -f "$IMAGE_SOURCES_LIB" ] || die "镜像源公共脚本不存在，请通过 deploy.sh 同步部署文件。"
# shellcheck source=../../lib/image-sources.sh
source "$IMAGE_SOURCES_LIB"
source "$SOFTWARE_ROOT/deploy/lib/versions.sh"
deploy_load_versions "$SOFTWARE_ROOT" || exit 1
DEPLOY_MIHOMO_IMAGE="$MIHOMO_IMAGE"
IMAGE_CONFIG_FILE="$ROOT/deploy/.env"
[ -f "$IMAGE_CONFIG_FILE" ] || IMAGE_CONFIG_FILE="$ENV_FILE"
if [[ "$MODE" != reconfigure-ports ]]; then
    deploy_prepare_images "$ROOT" "$IMAGE_CONFIG_FILE" DEPLOY_MIHOMO_IMAGE
    bash "$HERE/proxy-network.sh" ensure
fi
cd "$HERE"
PORT_MAPPING_LIB="$SOFTWARE_ROOT/deploy/lib/docker-port-mapping.sh"
[ -f "$PORT_MAPPING_LIB" ] || PORT_MAPPING_LIB="$SOFTWARE_ROOT/lib/docker-port-mapping.sh"
DEPLOY_PORT_MAPPING_OVERRIDE=""
if [[ -e "$MODULE/deploy/docker-port-mapping.env" || -L "$MODULE/deploy/docker-port-mapping.env" ]]; then
    [ -f "$PORT_MAPPING_LIB" ] || { echo "缺少 Docker 端口映射公共模块，请同步 Deploy" >&2; exit 1; }
    # shellcheck source=../../lib/docker-port-mapping.sh
    source "$PORT_MAPPING_LIB"
    deploy_prepare_port_mapping "$MODULE" || exit 1
fi
compose() {
    if [[ -n "${DEPLOY_PORT_MAPPING_OVERRIDE:-}" ]]; then
        deploy_compose_optional_ports "$HERE/docker-compose.yaml" "$DEPLOY_PORT_MAPPING_OVERRIDE" -f "$HERE/docker-compose.yaml" "$@"
    else
        docker compose -f "$HERE/docker-compose.yaml" "$@"
    fi
}
if [[ "$MODE" == reconfigure-ports ]]; then
    [[ "${DEPLOY_PORT_MAPPING_SERVICE:-}" == mihomo && -d "$MODULE/data/all-in-one" && ! -L "$MODULE/data/all-in-one" && -f "$MODULE/data/all-in-one/active.yaml" ]] || die "端口声明或已有 Profile 不可用"
    DEPLOY_MIHOMO_IMAGE="$(deploy_existing_service_image "$MODULE" mihomo mihomo mihomo)" || exit 1
    export DEPLOY_MIHOMO_IMAGE
    compose config --quiet
    compose up -d --no-deps --no-build --pull never --wait --wait-timeout 120 mihomo
else
compose config --quiet || die "Compose 配置校验失败"
# Download and inspect the complete official image while the old container stays up.
compose pull || die "无法拉取官方完整版镜像；旧容器没有被替换"
docker run --rm --network none --entrypoint /bin/sh "$DEPLOY_MIHOMO_IMAGE" -ec \
    'test -x /usr/local/bin/mihomo && test -f /app/server/index.mjs && test -d /app/ui-dist' ||
    die "拉取的镜像缺少官方 Web、Agent 或内核；旧容器没有被替换"

# New installation: atomic first-time seeding. Existing full-version Profiles
# are never rewritten, even when user has edited/imported them in Web.
initialize_aio "$MODULE/data" "$HERE/default-profile.yaml" "$MIHOMO_API_PORT"

# Validate with exactly the image's bundled mihomo BEFORE replacing the container.
docker run --rm --entrypoint /usr/local/bin/mihomo \
    --mount "type=bind,source=$MODULE/data/all-in-one,target=/data" \
    "$DEPLOY_MIHOMO_IMAGE" -t -d /data -f /data/active.yaml >/dev/null 2>&1 ||
    die "已有配置未通过完整版内核验证，旧容器不受影响；请检查备份和 Profile"

echo "预检通过，开始切换同名 mihomo 容器（代理会短暂中断）..."
compose up -d --force-recreate --wait --wait-timeout 120 ||
    die "完整版 Web/Agent 健康检查失败，原始 config.yaml 保留；查看 docker logs mihomo"
fi

# A healthy Web server alone does not prove the supervised kernel has started.
for attempt in $(seq 1 30); do
    if docker exec mihomo node -e \
        'fetch("http://127.0.0.1:9090/version",{headers:{Authorization:"Bearer "+process.env.CLASH_SECRET}}).then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))' \
        >/dev/null 2>&1; then
        echo "Web/Agent 与内核均已验收。"
        echo "Web：http://<NAS-IP>:$MIHOMO_API_PORT/；内核 API：$MIHOMO_CORE_API_PORT；代理：$MIHOMO_PROXY_BIND_IP:$MIHOMO_MIXED_PORT"
        echo "Docker 共享代理保持 mihomo:7890；全部数据：$MODULE/data/all-in-one"
        echo "注意：官方 CONTROL_TOKEN 会送往浏览器，并不是网页登录保护；请限制 7012/7013 的来源。"
        compose ps
        exit 0
    fi
    sleep 1
done
die "Web 已启动但内核在等待窗口内未就绪；查看 docker logs mihomo，旧文件仍保留"
