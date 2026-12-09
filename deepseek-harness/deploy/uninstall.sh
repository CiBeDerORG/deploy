#!/usr/bin/env bash
set -Eeuo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"
prepare_runtime
check_owner
compose down
echo '已卸载容器；保留工作目录、配置、认证与会话数据、镜像。'
