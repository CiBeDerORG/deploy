#!/usr/bin/env bash
set -Eeuo pipefail
# 仅供有权限的主机管理员、或 Agent 专用凭据接口调用。
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"
command -v docker >/dev/null || fail '需要 Docker'
check_owner
[[ "$(docker inspect -f '{{.State.Health.Status}}' deepseek-harness)" == healthy ]] || fail 'DSH 服务未就绪'
started="$(docker inspect -f '{{.State.StartedAt}}' deepseek-harness)"
exec docker exec deepseek-harness node /opt/dsh/install-result.mjs "$started"
