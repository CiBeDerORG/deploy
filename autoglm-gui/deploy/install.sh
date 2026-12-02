#!/usr/bin/env bash
set -euo pipefail
set +x
umask 077

fail() { printf 'AutoGLM-GUI：%s\n' "$*" >&2; exit 1; }

MODE="${1:-install}"
case "$MODE" in install|update|uninstall) ;; *) fail "不支持的操作：$MODE" ;; esac

DEPLOY_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
BASE_DIR="$(dirname -- "$DEPLOY_DIR")"
SOFTWARE_ROOT="$(dirname -- "$BASE_DIR")"

# shellcheck source=../../lib/platform.sh
source "$SOFTWARE_ROOT/deploy/lib/platform.sh"
deploy_require_root "$@"
docker compose version >/dev/null || fail "需要 Docker Compose v2"

# 校验同名 Compose 项目的工作目录，防止误接管独立部署。
containers="$(docker ps -aq --filter label=com.docker.compose.project=autoglm-gui)" ||
    fail "无法读取 Docker 项目状态"
while IFS= read -r container; do
    [ -n "$container" ] || continue
    owner="$(docker inspect --format '{{ index .Config.Labels "com.docker.compose.project.working_dir" }}|{{ index .Config.Labels "com.docker.compose.project.config_files" }}|{{ index .Config.Labels "com.docker.compose.service" }}' "$container")"
    [ "$owner" = "$DEPLOY_DIR|$DEPLOY_DIR/docker-compose.yaml|autoglm-gui" ] ||
        fail "同名 Compose 项目属于其他部署"
done <<< "$containers"

# shellcheck source=../../lib/app-config.sh
source "$SOFTWARE_ROOT/deploy/lib/app-config.sh"
deploy_load_app_config "$SOFTWARE_ROOT" autoglm-gui
# shellcheck source=../../lib/versions.sh
source "$SOFTWARE_ROOT/deploy/lib/versions.sh"
deploy_load_versions "$SOFTWARE_ROOT"

DEPLOY_AUTOGLM_GUI_IMAGE="$AUTOGLM_GUI_IMAGE"
export DEPLOY_AUTOGLM_GUI_IMAGE

compose() {
    docker compose --env-file /dev/null --project-name autoglm-gui \
        --project-directory "$DEPLOY_DIR" -f "$DEPLOY_DIR/docker-compose.yaml" "$@"
}

if [ "$MODE" = uninstall ]; then
    compose down
    printf 'AutoGLM-GUI 已卸载，配置及数据保留在 %s\n' "$BASE_DIR"
    exit 0
fi

port="${AUTOGLM_GUI_HTTP_PORT:-}"
[[ "$port" =~ ^[0-9]{1,5}$ ]] && (( 10#$port >= 1 && 10#$port <= 65535 )) ||
    fail "Web 访问端口必须为 1 至 65535"
bind_ip="${AUTOGLM_GUI_BIND_IP:-}"
[[ "$bind_ip" =~ ^(0|[1-9][0-9]{0,2})(\.(0|[1-9][0-9]{0,2})){3}$ ]] ||
    fail "Web 监听地址必须为 IPv4 地址"
IFS=. read -r -a octets <<< "$bind_ip"
for octet in "${octets[@]}"; do
    (( octet <= 255 )) || fail "Web 监听地址必须为 IPv4 地址"
done

for dir in "$BASE_DIR/data" "$BASE_DIR/data/autoglm" "$BASE_DIR/data/adb" "$BASE_DIR/data/logs"; do
    [ ! -L "$dir" ] || fail "数据目录不能是符号链接：$dir"
    mkdir -p -- "$dir"
done

# shellcheck source=../../lib/image-sources.sh
source "$SOFTWARE_ROOT/deploy/lib/image-sources.sh"
image_config="$SOFTWARE_ROOT/deploy/.env"
[ -f "$image_config" ] || image_config="$ENV_FILE"
deploy_prepare_images "$SOFTWARE_ROOT" "$image_config" DEPLOY_AUTOGLM_GUI_IMAGE
compose config --quiet
compose pull autoglm-gui || fail "镜像拉取失败，现有容器保持原状"
compose up -d --pull never --wait --wait-timeout 150 autoglm-gui ||
    fail "容器未通过健康检查，请查看 Docker 日志"
printf 'AutoGLM-GUI 已就绪：http://%s:%s/\n' "$bind_ip" "$port"
