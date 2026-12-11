#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then exec bash "$0" "$@"; fi
set -Eeuo pipefail
MODE="${1:-install}"
case "$MODE" in install|update|reconfigure-ports) ;; *) echo "仅支持 install/update" >&2; exit 1 ;; esac
DEPLOY_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd -- "$DEPLOY_DIR/.." && pwd)"
SOFTWARE_ROOT="$(cd -- "$BASE_DIR/.." && pwd)"
ENV_FILE="$SOFTWARE_ROOT/deploy/.env"
SECRETS_FILE="$SOFTWARE_ROOT/deploy/.secrets"
# shellcheck source=./lib.sh
source "$DEPLOY_DIR/lib.sh"
require_root "$@"
check_docker
load_global_config
SUB2API_HTTP_PORT="${SUB2API_HTTP_PORT:-7010}"
SUB2API_BIND_IP="${SUB2API_BIND_IP:-0.0.0.0}"
validate_port SUB2API_HTTP_PORT "$SUB2API_HTTP_PORT"
validate_ipv4 SUB2API_BIND_IP "$SUB2API_BIND_IP"
for key in SUB2API_POSTGRES_PASSWORD SUB2API_REDIS_PASSWORD SUB2API_JWT_SECRET SUB2API_TOTP_ENCRYPTION_KEY; do
    if [[ "$MODE" == reconfigure-ports ]]; then
        [[ -n "${!key:-}" ]] || fail "已有认证配置不可用：$key"
    else
        ensure_hex_secret "$key"
    fi
done
# Upstream AutoSetupFromEnv independently generates an omitted admin email
# or password. Do not impose an extra "both-or-neither" wrapper requirement.
# Nonempty email is validated by upstream; only enforce its documented
# 8-72 UTF-8 byte password constraint for a user-supplied nonempty password.
SUB2API_ADMIN_EMAIL="${SUB2API_ADMIN_EMAIL:-}"
SUB2API_ADMIN_PASSWORD="${SUB2API_ADMIN_PASSWORD:-}"
if [ -n "$SUB2API_ADMIN_PASSWORD" ]; then
    validate_upstream_admin_password "$SUB2API_ADMIN_PASSWORD"
fi
export SUB2API_HTTP_PORT SUB2API_BIND_IP SUB2API_ADMIN_EMAIL SUB2API_ADMIN_PASSWORD
for name in sub2api sub2api-postgres sub2api-redis; do verify_container_owner "$name" sub2api; done
if [ "$MODE" = update ]; then
    docker container inspect sub2api >/dev/null 2>&1 || fail "找不到现有 Sub2API，请先安装"
    [ -d "$BASE_DIR/data/postgres" ] || fail "PostgreSQL 数据目录缺失，已中止，防止意外初始化新数据库"
fi
if [[ "$MODE" == reconfigure-ports ]]; then
    for dir in "$BASE_DIR/data" "$BASE_DIR/data/app" "$BASE_DIR/data/postgres" "$BASE_DIR/data/redis"; do
        [[ -d "$dir" && ! -L "$dir" ]] || fail "已有持久化目录不可用"
    done
else
    install -d -m 0700 "$BASE_DIR/data" "$BASE_DIR/data/app" "$BASE_DIR/data/postgres" "$BASE_DIR/data/redis"
fi
IMAGE_SOURCES_LIB="$SOFTWARE_ROOT/deploy/lib/image-sources.sh"
[ -f "$IMAGE_SOURCES_LIB" ] || IMAGE_SOURCES_LIB="$SOFTWARE_ROOT/lib/image-sources.sh"
[ -f "$IMAGE_SOURCES_LIB" ] || fail "镜像源公共脚本不存在，请通过 deploy.sh 同步部署文件。"
# shellcheck source=../../lib/image-sources.sh
source "$IMAGE_SOURCES_LIB"
source "$SOFTWARE_ROOT/deploy/lib/versions.sh"
deploy_load_versions "$SOFTWARE_ROOT" || exit 1
DEPLOY_SUB2API_IMAGE="$SUB2API_IMAGE"
DEPLOY_SUB2API_POSTGRES_IMAGE="$SUB2API_POSTGRES_IMAGE"
DEPLOY_SUB2API_REDIS_IMAGE="$SUB2API_REDIS_IMAGE"
IMAGE_CONFIG_FILE="$SOFTWARE_ROOT/deploy/.env"
[ -f "$IMAGE_CONFIG_FILE" ] || IMAGE_CONFIG_FILE="$ENV_FILE"
if [[ "$MODE" != reconfigure-ports ]]; then
    deploy_prepare_images "$SOFTWARE_ROOT" "$IMAGE_CONFIG_FILE" \
        DEPLOY_SUB2API_IMAGE DEPLOY_SUB2API_POSTGRES_IMAGE DEPLOY_SUB2API_REDIS_IMAGE
fi

cd "$DEPLOY_DIR"
PORT_MAPPING_LIB="$SOFTWARE_ROOT/deploy/lib/docker-port-mapping.sh"
[ -f "$PORT_MAPPING_LIB" ] || PORT_MAPPING_LIB="$SOFTWARE_ROOT/lib/docker-port-mapping.sh"
DEPLOY_PORT_MAPPING_OVERRIDE=""
if [[ -e "$BASE_DIR/deploy/docker-port-mapping.env" || -L "$BASE_DIR/deploy/docker-port-mapping.env" ]]; then
    [ -f "$PORT_MAPPING_LIB" ] || { echo "缺少 Docker 端口映射公共模块，请同步 Deploy" >&2; exit 1; }
    # shellcheck source=../../lib/docker-port-mapping.sh
    source "$PORT_MAPPING_LIB"
    deploy_prepare_port_mapping "$BASE_DIR" || exit 1
fi
compose() {
    if [[ -n "${DEPLOY_PORT_MAPPING_OVERRIDE:-}" ]]; then
        deploy_compose_optional_ports "$DEPLOY_DIR/docker-compose.yaml" "$DEPLOY_PORT_MAPPING_OVERRIDE" -f "$DEPLOY_DIR/docker-compose.yaml" "$@"
    else
        docker compose -f "$DEPLOY_DIR/docker-compose.yaml" "$@"
    fi
}
if [[ "$MODE" == reconfigure-ports ]]; then
    [[ "${DEPLOY_PORT_MAPPING_SERVICE:-}" == sub2api ]] || fail "即时端口编辑只支持 Sub2API 业务服务，不允许数据库或 Redis"
    DEPLOY_SUB2API_IMAGE="$(deploy_existing_service_image "$BASE_DIR" sub2api sub2api sub2api)" || exit 1
    DEPLOY_SUB2API_POSTGRES_IMAGE="$(deploy_existing_service_image "$BASE_DIR" sub2api postgres sub2api-postgres)" || exit 1
    DEPLOY_SUB2API_REDIS_IMAGE="$(deploy_existing_service_image "$BASE_DIR" sub2api redis sub2api-redis)" || exit 1
    export DEPLOY_SUB2API_IMAGE DEPLOY_SUB2API_POSTGRES_IMAGE DEPLOY_SUB2API_REDIS_IMAGE
    for dependency in sub2api-postgres sub2api-redis; do
        [[ "$(docker inspect -f '{{.State.Health.Status}}' "$dependency")" == healthy ]] || fail "现有依赖服务未健康"
    done
    compose config --quiet
    compose up -d --no-deps --no-build --pull never --wait --wait-timeout 180 sub2api
    exit 0
fi
compose config --quiet || fail "Compose 配置校验失败"
compose pull
echo "正在${MODE} Sub2API、PostgreSQL 和 Redis..."
if ! compose up -d --wait --wait-timeout 180; then
    compose ps || true
    compose logs --tail=80 || true
    fail "服务未在等待窗口内全部健康，请检查日志"
fi
echo "Sub2API 已启动：http://<服务器IP>:$SUB2API_HTTP_PORT（绑定 $SUB2API_BIND_IP）"
echo "持久化目录：$BASE_DIR/data"
if [ -z "$SUB2API_ADMIN_EMAIL" ] || [ -z "$SUB2API_ADMIN_PASSWORD" ]; then echo "首次管理员缺省凭据由官方生成：请查看 sudo docker logs sub2api 并妥善保存。"; fi
compose ps
