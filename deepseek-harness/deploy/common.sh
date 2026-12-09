#!/usr/bin/env bash
# 生命周期脚本和私密结果查询共用固定容器归属核验。
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd -- "$HERE/.." && pwd)"
SOFTWARE_ROOT="$(cd -- "$BASE_DIR/.." && pwd)"
fail() { printf '%s\n' "$*" >&2; exit 1; }
check_owner() {
  local work project config
  if docker container inspect deepseek-harness >/dev/null 2>&1; then
    work="$(docker inspect -f '{{ index .Config.Labels "com.docker.compose.project.working_dir" }}' deepseek-harness)"
    project="$(docker inspect -f '{{ index .Config.Labels "com.docker.compose.project" }}' deepseek-harness)"
    config="$(docker inspect -f '{{ index .Config.Labels "com.docker.compose.project.config_files" }}' deepseek-harness)"
    [[ "$project" == deepseek-harness && "$work" == "$HERE" && "$config" == "$HERE/docker-compose.yaml" ]] || fail '同名容器不属于本部署，拒绝操作'
  fi
}
valid_ip() {
  local a b c d extra item
  IFS=. read -r a b c d extra <<< "$1"
  [[ -z "${extra:-}" && "$1" == "$a.$b.$c.$d" && "$1" != 0.0.0.0 ]] || return 1
  for item in "$a" "$b" "$c" "$d"; do
    [[ "$item" =~ ^(0|[1-9][0-9]{0,2})$ ]] && ((10#$item <= 255)) || return 1
  done
}
prepare_runtime() {
  local lib="$SOFTWARE_ROOT/deploy/lib" key value
  [[ -f "$lib/platform.sh" ]] || lib="$SOFTWARE_ROOT/lib"
  # shellcheck source=../../lib/platform.sh
  source "$lib/platform.sh"
  deploy_require_root || exit 1
  # shellcheck source=../../lib/app-config.sh
  source "$lib/app-config.sh"
  deploy_load_app_config "$SOFTWARE_ROOT" deepseek-harness || exit 1
  # shellcheck source=../../lib/versions.sh
  source "$lib/versions.sh"
  deploy_load_versions "$SOFTWARE_ROOT" || exit 1
  for key in DSH_BASE_IMAGE DSH_LOCAL_IMAGE DSH_VERSION DSH_AUTH_VERSION; do
    [[ -n "${!key:-}" ]] || fail "缺少仓库版本字段 $key"
  done
  command -v docker >/dev/null && docker compose version >/dev/null || fail '需要 Docker 和 Compose v2'
  valid_ip "${DSH_BIND_IP:-}" || fail 'DSH_BIND_IP 必须为具体 IPv4 地址'
  [[ "${DSH_PORT:-}" =~ ^[1-9][0-9]{0,4}$ ]] && (( DSH_PORT <= 65535 )) || fail 'DSH_PORT 无效'
  for value in "${DSH_RUN_UID:-}" "${DSH_RUN_GID:-}"; do
    [[ "$value" =~ ^[1-9][0-9]{0,8}$ ]] || fail '容器 UID/GID 必须为正整数（不允许 root）'
  done
  export DSH_PUBLIC_AUTHORITY="$DSH_BIND_IP:$DSH_PORT"
  [[ "$DSH_PORT" != 80 ]] || DSH_PUBLIC_AUTHORITY="$DSH_BIND_IP"
  export DSH_EFFECTIVE_WORK_DIR="${DSH_WORK_DIR:-$BASE_DIR/workspace}"
  [[ "$DSH_EFFECTIVE_WORK_DIR" = /* && "$DSH_EFFECTIVE_WORK_DIR" != / && "$DSH_EFFECTIVE_WORK_DIR" != *$'\n'* ]] || fail '工作目录必须是绝对路径且不能为根目录'
}
# 规范化真实目录，拒绝将宿主根目录、系统运行目录或本应用部署凭据挂入 Agent 工作区。
validate_work_dir() {
  local work root private dir
  work="$(cd -- "$DSH_EFFECTIVE_WORK_DIR" && pwd -P)" || fail '指定工作目录不存在'
  root="$(cd -- "$SOFTWARE_ROOT" && pwd -P)"
  case "$work" in /|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/run|/run/*|/var/run|/var/run/*|/private/var/run|/private/var/run/*) fail '工作目录不能映射宿主系统运行目录' ;; esac
  [[ "$root" != "$work" && "$root" != "$work/"* ]] || fail '工作目录不能包含整个软件根目录'
  for dir in data config deploy; do
    private="$(cd -- "$BASE_DIR/$dir" && pwd -P)" || fail '应用目录不可用'
    [[ "$work" != "$private" && "$work" != "$private/"* && "$private" != "$work/"* ]] || fail '工作目录不能包含应用配置、数据或部署目录'
  done
  [[ ! -S "$work/docker.sock" && ! -S "$work/var/run/docker.sock" && ! -S "$work/run/docker.sock" ]] || fail '工作目录不能暴露 Docker Socket'
  export DSH_EFFECTIVE_WORK_DIR="$work"
}
compose() { docker compose -p deepseek-harness -f "$HERE/docker-compose.yaml" "$@"; }
