#!/usr/bin/env bash
set -Eeuo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"
check_owner
prepare_runtime
normalize_work_dir
select_runtime_identity
[[ -d "$BASE_DIR/data" && ! -L "$BASE_DIR/data" && -d "$DSH_EFFECTIVE_WORK_DIR" ]] || fail '已有持久化目录不可用'
# 仅使用当前已安装版本的本地镜像，绝不在端口编辑中更新或构建镜像。
image="$(docker image inspect -f '{{.Id}}' "$DSH_LOCAL_IMAGE")" || fail '已安装镜像不可用'
if docker container inspect deepseek-harness >/dev/null 2>&1; then
  [[ "$(docker inspect -f '{{.Image}}' deepseek-harness)" == "$image" ]] || fail '容器与本地版本不一致，请先完成应用更新'
fi
compose config --quiet
compose up -d --no-build --pull never --wait --wait-timeout 240 deepseek-harness
