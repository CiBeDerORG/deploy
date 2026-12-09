#!/usr/bin/env bash
set -Eeuo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"
prepare_runtime
check_owner
# 仅初始化本应用自有目录，不递归修改用户指定的项目目录或旧认证数据。
for dir in "$BASE_DIR/data" "$BASE_DIR/workspace"; do
  [[ ! -L "$dir" ]] || fail '应用数据目录不能是符号链接'
  if [[ ! -e "$dir" ]]; then
    mkdir -m 0700 -- "$dir"
    if ! deploy_is_macos; then chown "$DSH_RUN_UID:$DSH_RUN_GID" "$dir"; fi
  fi
  [[ -d "$dir" ]] || fail '应用数据目录类型错误'
done
validate_work_dir
compose config --quiet
compose build --pull deepseek-harness
# 失败时关闭对外入口，保留数据与容器诊断信息；不输出上游含令牌日志。
if ! compose up -d --no-build --wait --wait-timeout 240 deepseek-harness; then
  compose stop deepseek-harness || true
  fail 'DSH 或认证插件未就绪，已停止容器'
fi
if ! bash "$HERE/get-install-result.sh" >/dev/null; then
  compose stop deepseek-harness || true
  fail '未能安全读取认证初始化结果，已停止容器'
fi
printf 'DSH 容器已就绪： http://%s/（初始化凭据通过独立受控通道读取）\n' "$DSH_PUBLIC_AUTHORITY"
