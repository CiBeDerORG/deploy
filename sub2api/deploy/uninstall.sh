#!/usr/bin/env bash
# Sub2API 卸载：不调用 Compose，不解析镜像/密钥/端口变量。
# 只删除属于 sub2api Compose 项目的容器和网络；保留持久化数据、卷、配置与密钥。
set -Eeuo pipefail

DEPLOY_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd -- "$DEPLOY_DIR/.." && pwd)"
SOFTWARE_ROOT="$(cd -- "$BASE_DIR/.." && pwd)"

# shellcheck source=./lib.sh
source "$DEPLOY_DIR/lib.sh"
require_root "$@"
check_docker

# 固定容器名若被其他 Compose 项目占用，拒绝误删。
for name in sub2api sub2api-postgres sub2api-redis; do
    verify_container_owner "$name" sub2api
done

# Compose down/config 会先插值所有服务配置；卸载不应依赖 versions.env、
# .env、密钥或 Compose 文件完整性。直接按 Compose project label 清理容器。
mapfile -t container_ids < <(docker container ls -aq --filter 'label=com.docker.compose.project=sub2api')
if (( ${#container_ids[@]} > 0 )); then
    docker container rm -f "${container_ids[@]}"
fi

# 删除该 Compose 项目创建的网络，避免残留；不处理任何 volume。
mapfile -t network_ids < <(docker network ls -q --filter 'label=com.docker.compose.project=sub2api')
if (( ${#network_ids[@]} > 0 )); then
    docker network rm "${network_ids[@]}"
fi

echo "Sub2API 容器及项目网络已卸载。"
echo "持久化数据、Docker volumes、配置和密钥均已保留于 $BASE_DIR"
