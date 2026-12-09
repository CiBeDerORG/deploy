#!/usr/bin/env bash
set -Eeuo pipefail
repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$repo/deepseek-harness/deploy/common.sh"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
SOFTWARE_ROOT="$tmp/software"
BASE_DIR="$SOFTWARE_ROOT/deepseek-harness"
mkdir -p "$BASE_DIR/config" "$BASE_DIR/deploy" "$SOFTWARE_ROOT/deploy"
deploy_is_macos() { return 1; }
deploy_chown_if_needed() { chown "$@"; }
docker() { return 1; }

# 不存在的目录自动创建，旧环境变量不能决定运行身份。
DSH_EFFECTIVE_WORK_DIR="$tmp/new/project"
DSH_RUN_UID=9876 DSH_RUN_GID=9876
prepare_directories
[[ "$(stat -c '%u:%g' "$DSH_EFFECTIVE_WORK_DIR")" == 1000:1000 ]]
[[ "$(stat -c '%u:%g' "$BASE_DIR/data")" == 1000:1000 ]]
[[ "$(stat -c '%a' "$DSH_EFFECTIVE_WORK_DIR")" == 700 ]]
# 保留已有认证数据的身份，不修改用户项目文件的所有者。
printf 'existing' > "$BASE_DIR/data/preserve"
mkdir "$tmp/existing"
chown 12345:12346 "$tmp/existing"
touch "$tmp/existing/original"
DSH_EFFECTIVE_WORK_DIR="$tmp/existing"
prepare_directories
[[ "$DSH_RUN_UID:$DSH_RUN_GID" == 1000:1000 ]]
[[ "$(stat -c '%u:%g' "$tmp/existing/original")" == 0:0 ]]
[[ "$(cat "$BASE_DIR/data/preserve")" == existing ]]
# 首次安装匹配已有非 root 工作目录的身份。
rm -rf -- "$BASE_DIR/data"
prepare_directories
[[ "$DSH_RUN_UID:$DSH_RUN_GID" == 12345:12346 ]]
[[ "$(stat -c '%u:%g' "$BASE_DIR/data")" == 12345:12346 ]]
# 现有容器的身份优先，防止更新时改变认证数据访问身份。
docker() {
  if [[ "$1 $2" == 'container inspect' ]]; then return 0; fi
  if [[ "$1" == inspect ]]; then printf '12345:12346\n'; return 0; fi
  return 1
}
select_runtime_identity
[[ "$DSH_RUN_UID:$DSH_RUN_GID" == 12345:12346 ]]
# 禁止映射系统目录、软件根目录及经符号链接访问的私有目录。
ln -s "$BASE_DIR/config" "$tmp/alias"
for target in / /etc/new "$SOFTWARE_ROOT" "$BASE_DIR/data" "$tmp/alias/sub" "$tmp/../escape"; do
  if (DSH_EFFECTIVE_WORK_DIR="$target"; normalize_work_dir) >/dev/null 2>&1; then
    echo '不安全的工作目录被接受' >&2; exit 1
  fi
done
# Docker 探测异常时不能自动授权；权限错误时仅授权一次后重试。
probe_directory() { [[ "$1" == /data ]] && return 0; return 125; }
grant_workspace_access() { touch "$tmp/granted"; }
if (verify_directory_permissions) >/dev/null 2>&1; then exit 1; fi
[[ ! -e "$tmp/granted" ]]
probe_directory() {
  [[ "$1" == /data || -e "$tmp/granted" ]] && return 0
  return 73
}
verify_directory_permissions
[[ -f "$tmp/granted" ]]
echo 'DSH 工作目录自动权限回归通过'
