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
# 应用包内的版本快照由中央 lib/versions.env 生成。
# 不依赖宿主已有的共享版本读取器，且绝不执行版本文件中的内容。
load_dsh_versions() {
  local file="$HERE/versions.env" line version_key version_value seen='|' required
  required='DSH_BASE_IMAGE DSH_LOCAL_IMAGE DSH_VERSION DSH_AUTH_VERSION'
  [[ -f "$file" && ! -L "$file" ]] || fail 'DSH 安装包缺少版本快照，请刷新应用源后重试'
  for version_key in $required; do unset "$version_key"; done
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%
  local lib="$SOFTWARE_ROOT/deploy/lib"
  [[ -f "$lib/platform.sh" ]] || lib="$SOFTWARE_ROOT/lib"
  # shellcheck source=../../lib/platform.sh
  source "$lib/platform.sh"
  deploy_require_root || exit 1
  # shellcheck source=../../lib/app-config.sh
  source "$lib/app-config.sh"
  deploy_load_app_config "$SOFTWARE_ROOT" deepseek-harness || exit 1
  load_dsh_versions
  command -v docker >/dev/null && docker compose version >/dev/null || fail '需要 Docker 和 Compose v2'
  valid_ip "${DSH_BIND_IP:-}" || fail 'DSH_BIND_IP 必须为具体 IPv4 地址'
  [[ "${DSH_PORT:-}" =~ ^[1-9][0-9]{0,4}$ ]] && (( DSH_PORT <= 65535 )) || fail 'DSH_PORT 无效'
  # 旧配置可能保留已废弃字段，绝不直接信任它们作为运行身份。
  # 卸载只需要解析 Compose 配置；安装阶段另行计算实际运行身份。
  export DSH_RUN_UID=1000 DSH_RUN_GID=1000
  export DSH_PUBLIC_AUTHORITY="$DSH_BIND_IP:$DSH_PORT"
  [[ "$DSH_PORT" != 80 ]] || DSH_PUBLIC_AUTHORITY="$DSH_BIND_IP"
  export DSH_EFFECTIVE_WORK_DIR="${DSH_WORK_DIR:-$BASE_DIR/workspace}"
  [[ "$DSH_EFFECTIVE_WORK_DIR" = /* && "$DSH_EFFECTIVE_WORK_DIR" != / && "$DSH_EFFECTIVE_WORK_DIR" != *$'\n'* ]] || fail '工作目录必须是绝对路径且不能为根目录'
}
# 在创建任何目录之前规范化路径，包括尚不存在的末级目录。
normalize_work_dir() {
  local target="$DSH_EFFECTIVE_WORK_DIR" parent suffix='' leaf root app private dir
  [[ "$target" = /* && "$target" != *$'\n'* && "$target" != *$'\r'* ]] || fail '工作目录必须是绝对路径'
  while [[ "$target" != / && "$target" == */ ]]; do target="${target%/}"; done
  case "$target/" in *//*|*/./*|*/../*) fail '工作目录不能包含空路径段、. 或 ..' ;; esac
  parent="$target"
  while [[ ! -e "$parent" && ! -L "$parent" ]]; do
    leaf="${parent##*/}"
    suffix="/$leaf$suffix"
    parent="${parent%/*}"
    [[ -n "$parent" ]] || parent=/
  done
  [[ -d "$parent" ]] || fail '工作目录或父目录不是目录'
  parent="$(cd -- "$parent" && pwd -P)" || fail '无法解析工作目录'
  target="${parent%/}$suffix"
  [[ -n "$target" ]] || target=/
  root="$(cd -- "$SOFTWARE_ROOT" && pwd -P)" || fail '软件根目录不可用'
  app="$(cd -- "$BASE_DIR" && pwd -P)" || fail '应用目录不可用'
  # 禁止系统目录、Docker 运行目录和部署管理配置成为工作区。
  case "$target" in
    /|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/run|/run/*|/var/run|/var/run/*|/private/var/run|/private/var/run/*|/etc|/etc/*|/private/etc|/private/etc/*|/usr|/usr/*|/bin|/bin/*|/sbin|/sbin/*|/lib|/lib/*|/lib64|/lib64/*|/boot|/boot/*|/root|/root/*|/var/lib/docker|/var/lib/docker/*|/var/lib/containerd|/var/lib/containerd/*|/System|/System/*) fail '工作目录不能映射宿主系统或 Docker 运行目录' ;;
  esac
  [[ "$root" != "$target" && "$root" != "$target/"* ]] || fail '工作目录不能包含整个软件根目录'
  for private in "$app/data" "$app/config" "$app/deploy" "$root/deploy" "$root/.easyhostagent-apps"; do
    # 同时校验真实位置，防止通过目录别名访问私有配置。
    if [[ -d "$private" ]]; then
      dir="$(cd -- "$private" && pwd -P)" || fail '应用目录不可用'
      [[ "$target" != "$dir" && "$target" != "$dir/"* && "$dir" != "$target/"* ]] || fail '工作目录不能包含应用数据或部署配置'
    fi
    [[ "$target" != "$private" && "$target" != "$private/"* && "$private" != "$target/"* ]] || fail '工作目录不能包含应用数据或部署配置'
  done
  [[ ! -S "$target/docker.sock" && ! -S "$target/var/run/docker.sock" && ! -S "$target/run/docker.sock" ]] || fail '工作目录不能暴露 Docker Socket'
  export DSH_EFFECTIVE_WORK_DIR="$target"
}

directory_identity() {
  if deploy_is_macos; then stat -f '%u:%g' "$1"; else stat -c '%u:%g' -- "$1"; fi
}
valid_identity() { [[ "$1" =~ ^[1-9][0-9]{0,8}:[1-9][0-9]{0,8}$ ]]; }

# 优先沿用受管容器身份，其次已有持久化目录的所有者，最后才根据新工作目录选择。
select_runtime_identity() {
  local identity='' entries data="$BASE_DIR/data" work="$DSH_EFFECTIVE_WORK_DIR"
  if docker container inspect deepseek-harness >/dev/null 2>&1; then
    identity="$(docker inspect -f '{{.Config.User}}' deepseek-harness)" || fail '无法读取现有容器运行身份'
    valid_identity "$identity" || fail '现有容器身份无效，拒绝自动变更认证数据所有者'
  elif deploy_is_macos; then
    identity="$(id -u):$(id -g)"
    valid_identity "$identity" || fail 'macOS 请使用当前非 root 登录用户运行部署'
  else
    if [[ -d "$data" ]]; then
      identity="$(directory_identity "$data")" || fail '无法读取应用数据目录所有者'
      if ! valid_identity "$identity"; then
        # 非空旧数据不能通过递归 chown 迁移，避免破坏凭据和会话。
        entries="$(ls -A -- "$data")" || fail '无法检查已有认证数据目录'
        [[ -z "$entries" ]] || fail '已有认证数据目录身份无效，请核对目录所有者'
        identity=''
      fi
    fi
    if [[ -z "$identity" && -d "$work" ]]; then
      identity="$(directory_identity "$work")" || fail '无法读取工作目录所有者'
    fi
    valid_identity "$identity" || identity='1000:1000'
  fi
  export DSH_RUN_UID="${identity%:*}" DSH_RUN_GID="${identity#*:}"
}

prepare_directories() {
  local data="$BASE_DIR/data" work owner entries
  [[ ! -L "$data" ]] || fail '应用数据目录不能是符号链接'
  [[ ! -e "$data" || -d "$data" ]] || fail '应用数据目录类型错误'
  normalize_work_dir
  work="$DSH_EFFECTIVE_WORK_DIR"
  select_runtime_identity
  if [[ ! -d "$data" ]]; then
    mkdir -m 0700 -- "$data" || fail '无法创建应用数据目录'
    deploy_chown_if_needed "$DSH_RUN_UID:$DSH_RUN_GID" "$data" || fail '无法设置应用数据目录所有者'
  elif ! deploy_is_macos; then
    owner="$(directory_identity "$data")" || fail '无法读取应用数据目录所有者'
    if [[ "$owner" != "$DSH_RUN_UID:$DSH_RUN_GID" ]]; then
      entries="$(ls -A -- "$data")" || fail '无法检查已有认证数据目录'
      [[ -z "$entries" ]] || fail '运行身份与已有认证数据目录不一致，拒绝递归修改'
      deploy_chown_if_needed "$DSH_RUN_UID:$DSH_RUN_GID" "$data" || fail '无法设置空数据目录所有者'
    fi
  fi
  if [[ ! -d "$work" ]]; then
    # 只创建所选目录并修改新目录的所有者，不改动已存在的父目录或项目文件。
    (umask 022; mkdir -p -- "$work") || fail '无法创建工作目录'
    [[ ! -L "$work" && -d "$work" ]] || fail '新建工作目录类型异常'
    chmod 0700 "$work" || fail '无法设置新工作目录权限'
    deploy_chown_if_needed "$DSH_RUN_UID:$DSH_RUN_GID" "$work" || fail '无法设置新工作目录所有者'
  fi
  normalize_work_dir
  [[ "$DSH_EFFECTIVE_WORK_DIR" == "$work" ]] || fail '工作目录在创建过程中发生变化'
}

# 用实际镜像和运行身份验证挂载权限；不启动服务、不映射端口。
# 73 专用于容器内权限失败，Docker 本身故障时不尝试变更宿主权限。
probe_directory() {
  compose run --rm --no-deps -T --entrypoint /bin/bash deepseek-harness -c '
    set -eu
    target="$1"
    [[ -r "$target" && -w "$target" && -x "$target" ]] || exit 73
    umask 077
    probe="$(mktemp -d "$target/.dsh-permission.XXXXXXXX")" || exit 73
    trap "rm -rf -- \"\$probe\"" EXIT
    printf "%s" dsh > "$probe/check" || exit 73
    [[ "$(cat "$probe/check")" == dsh ]] || exit 73
    rm -- "$probe/check" && rmdir -- "$probe" || exit 73
    trap - EXIT
  ' -- "$1"
}

grant_workspace_access() {
  local work="$DSH_EFFECTIVE_WORK_DIR" owner
  # macOS 文件共享权限由 Docker Desktop 和当前登录用户管理。
  deploy_is_macos && fail '工作目录不可写，请检查 macOS 文件共享及当前用户权限'
  owner="$(directory_identity "$work")" || fail '无法读取工作目录所有者'
  if [[ "${owner%:*}" == "$DSH_RUN_UID" ]]; then
    chmod u+rwx "$work" || fail '无法授予工作目录所有者读写权限'
  else
    command -v setfacl >/dev/null 2>&1 || fail '现有目录需要 ACL 授权，请先安装 acl 工具或为运行用户授权'
    setfacl -m "u:$DSH_RUN_UID:rwx" -- "$work" || fail '无法为容器用户授权工作目录，文件系统可能不支持 ACL'
  fi
}

verify_directory_permissions() {
  local status
  probe_directory /data || fail '容器无法读写认证数据目录，请核对挂载和运行身份'
  if probe_directory /workspace; then return 0; else status=$?; fi
  [[ "$status" -eq 73 ]] || fail '工作目录容器检查未能执行，未修改宿主权限'
  grant_workspace_access
  probe_directory /workspace || fail '自动授权后工作目录仍无法读写，请核对文件系统及 Docker 挂载权限'
}
compose() { docker compose -p deepseek-harness -f "$HERE/docker-compose.yaml" "$@"; }
\r'}"
    case "$line" in ''|\#*) continue ;; esac
    [[ "$line" == *=* ]] || fail 'DSH 安装包版本格式无效'
    version_key="${line%%=*}"
    version_value="${line#*=}"
    case " $required " in *" $version_key "*) ;; *) fail 'DSH 安装包包含未知版本字段' ;; esac
    [[ "$seen" != *"|$version_key|"* && "$version_value" =~ ^[a-zA-Z0-9._:/@+-]+$ ]] || fail 'DSH 安装包版本字段重复或无效'
    seen="$seen$version_key|"
    export "$version_key=$version_value"
  done < "$file"
  for version_key in $required; do
    [[ -n "${!version_key:-}" ]] || fail "DSH 安装包缺少版本字段 $version_key"
  done
}
prepare_runtime() {
  local lib="$SOFTWARE_ROOT/deploy/lib"
  [[ -f "$lib/platform.sh" ]] || lib="$SOFTWARE_ROOT/lib"
  # shellcheck source=../../lib/platform.sh
  source "$lib/platform.sh"
  deploy_require_root || exit 1
  # shellcheck source=../../lib/app-config.sh
  source "$lib/app-config.sh"
  deploy_load_app_config "$SOFTWARE_ROOT" deepseek-harness || exit 1
  load_dsh_versions
  command -v docker >/dev/null && docker compose version >/dev/null || fail '需要 Docker 和 Compose v2'
  valid_ip "${DSH_BIND_IP:-}" || fail 'DSH_BIND_IP 必须为具体 IPv4 地址'
  [[ "${DSH_PORT:-}" =~ ^[1-9][0-9]{0,4}$ ]] && (( DSH_PORT <= 65535 )) || fail 'DSH_PORT 无效'
  # 旧配置可能保留已废弃字段，绝不直接信任它们作为运行身份。
  # 卸载只需要解析 Compose 配置；安装阶段另行计算实际运行身份。
  export DSH_RUN_UID=1000 DSH_RUN_GID=1000
  export DSH_PUBLIC_AUTHORITY="$DSH_BIND_IP:$DSH_PORT"
  [[ "$DSH_PORT" != 80 ]] || DSH_PUBLIC_AUTHORITY="$DSH_BIND_IP"
  export DSH_EFFECTIVE_WORK_DIR="${DSH_WORK_DIR:-$BASE_DIR/workspace}"
  [[ "$DSH_EFFECTIVE_WORK_DIR" = /* && "$DSH_EFFECTIVE_WORK_DIR" != / && "$DSH_EFFECTIVE_WORK_DIR" != *$'\n'* ]] || fail '工作目录必须是绝对路径且不能为根目录'
}
# 在创建任何目录之前规范化路径，包括尚不存在的末级目录。
normalize_work_dir() {
  local target="$DSH_EFFECTIVE_WORK_DIR" parent suffix='' leaf root app private dir
  [[ "$target" = /* && "$target" != *$'\n'* && "$target" != *$'\r'* ]] || fail '工作目录必须是绝对路径'
  while [[ "$target" != / && "$target" == */ ]]; do target="${target%/}"; done
  case "$target/" in *//*|*/./*|*/../*) fail '工作目录不能包含空路径段、. 或 ..' ;; esac
  parent="$target"
  while [[ ! -e "$parent" && ! -L "$parent" ]]; do
    leaf="${parent##*/}"
    suffix="/$leaf$suffix"
    parent="${parent%/*}"
    [[ -n "$parent" ]] || parent=/
  done
  [[ -d "$parent" ]] || fail '工作目录或父目录不是目录'
  parent="$(cd -- "$parent" && pwd -P)" || fail '无法解析工作目录'
  target="${parent%/}$suffix"
  [[ -n "$target" ]] || target=/
  root="$(cd -- "$SOFTWARE_ROOT" && pwd -P)" || fail '软件根目录不可用'
  app="$(cd -- "$BASE_DIR" && pwd -P)" || fail '应用目录不可用'
  # 禁止系统目录、Docker 运行目录和部署管理配置成为工作区。
  case "$target" in
    /|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/run|/run/*|/var/run|/var/run/*|/private/var/run|/private/var/run/*|/etc|/etc/*|/private/etc|/private/etc/*|/usr|/usr/*|/bin|/bin/*|/sbin|/sbin/*|/lib|/lib/*|/lib64|/lib64/*|/boot|/boot/*|/root|/root/*|/var/lib/docker|/var/lib/docker/*|/var/lib/containerd|/var/lib/containerd/*|/System|/System/*) fail '工作目录不能映射宿主系统或 Docker 运行目录' ;;
  esac
  [[ "$root" != "$target" && "$root" != "$target/"* ]] || fail '工作目录不能包含整个软件根目录'
  for private in "$app/data" "$app/config" "$app/deploy" "$root/deploy" "$root/.easyhostagent-apps"; do
    # 同时校验真实位置，防止通过目录别名访问私有配置。
    if [[ -d "$private" ]]; then
      dir="$(cd -- "$private" && pwd -P)" || fail '应用目录不可用'
      [[ "$target" != "$dir" && "$target" != "$dir/"* && "$dir" != "$target/"* ]] || fail '工作目录不能包含应用数据或部署配置'
    fi
    [[ "$target" != "$private" && "$target" != "$private/"* && "$private" != "$target/"* ]] || fail '工作目录不能包含应用数据或部署配置'
  done
  [[ ! -S "$target/docker.sock" && ! -S "$target/var/run/docker.sock" && ! -S "$target/run/docker.sock" ]] || fail '工作目录不能暴露 Docker Socket'
  export DSH_EFFECTIVE_WORK_DIR="$target"
}

directory_identity() {
  if deploy_is_macos; then stat -f '%u:%g' "$1"; else stat -c '%u:%g' -- "$1"; fi
}
valid_identity() { [[ "$1" =~ ^[1-9][0-9]{0,8}:[1-9][0-9]{0,8}$ ]]; }

# 优先沿用受管容器身份，其次已有持久化目录的所有者，最后才根据新工作目录选择。
select_runtime_identity() {
  local identity='' entries data="$BASE_DIR/data" work="$DSH_EFFECTIVE_WORK_DIR"
  if docker container inspect deepseek-harness >/dev/null 2>&1; then
    identity="$(docker inspect -f '{{.Config.User}}' deepseek-harness)" || fail '无法读取现有容器运行身份'
    valid_identity "$identity" || fail '现有容器身份无效，拒绝自动变更认证数据所有者'
  elif deploy_is_macos; then
    identity="$(id -u):$(id -g)"
    valid_identity "$identity" || fail 'macOS 请使用当前非 root 登录用户运行部署'
  else
    if [[ -d "$data" ]]; then
      identity="$(directory_identity "$data")" || fail '无法读取应用数据目录所有者'
      if ! valid_identity "$identity"; then
        # 非空旧数据不能通过递归 chown 迁移，避免破坏凭据和会话。
        entries="$(ls -A -- "$data")" || fail '无法检查已有认证数据目录'
        [[ -z "$entries" ]] || fail '已有认证数据目录身份无效，请核对目录所有者'
        identity=''
      fi
    fi
    if [[ -z "$identity" && -d "$work" ]]; then
      identity="$(directory_identity "$work")" || fail '无法读取工作目录所有者'
    fi
    valid_identity "$identity" || identity='1000:1000'
  fi
  export DSH_RUN_UID="${identity%:*}" DSH_RUN_GID="${identity#*:}"
}

prepare_directories() {
  local data="$BASE_DIR/data" work owner entries
  [[ ! -L "$data" ]] || fail '应用数据目录不能是符号链接'
  [[ ! -e "$data" || -d "$data" ]] || fail '应用数据目录类型错误'
  normalize_work_dir
  work="$DSH_EFFECTIVE_WORK_DIR"
  select_runtime_identity
  if [[ ! -d "$data" ]]; then
    mkdir -m 0700 -- "$data" || fail '无法创建应用数据目录'
    deploy_chown_if_needed "$DSH_RUN_UID:$DSH_RUN_GID" "$data" || fail '无法设置应用数据目录所有者'
  elif ! deploy_is_macos; then
    owner="$(directory_identity "$data")" || fail '无法读取应用数据目录所有者'
    if [[ "$owner" != "$DSH_RUN_UID:$DSH_RUN_GID" ]]; then
      entries="$(ls -A -- "$data")" || fail '无法检查已有认证数据目录'
      [[ -z "$entries" ]] || fail '运行身份与已有认证数据目录不一致，拒绝递归修改'
      deploy_chown_if_needed "$DSH_RUN_UID:$DSH_RUN_GID" "$data" || fail '无法设置空数据目录所有者'
    fi
  fi
  if [[ ! -d "$work" ]]; then
    # 只创建所选目录并修改新目录的所有者，不改动已存在的父目录或项目文件。
    (umask 022; mkdir -p -- "$work") || fail '无法创建工作目录'
    [[ ! -L "$work" && -d "$work" ]] || fail '新建工作目录类型异常'
    chmod 0700 "$work" || fail '无法设置新工作目录权限'
    deploy_chown_if_needed "$DSH_RUN_UID:$DSH_RUN_GID" "$work" || fail '无法设置新工作目录所有者'
  fi
  normalize_work_dir
  [[ "$DSH_EFFECTIVE_WORK_DIR" == "$work" ]] || fail '工作目录在创建过程中发生变化'
}

# 用实际镜像和运行身份验证挂载权限；不启动服务、不映射端口。
# 73 专用于容器内权限失败，Docker 本身故障时不尝试变更宿主权限。
probe_directory() {
  compose run --rm --no-deps -T --entrypoint /bin/bash deepseek-harness -c '
    set -eu
    target="$1"
    [[ -r "$target" && -w "$target" && -x "$target" ]] || exit 73
    umask 077
    probe="$(mktemp -d "$target/.dsh-permission.XXXXXXXX")" || exit 73
    trap "rm -rf -- \"\$probe\"" EXIT
    printf "%s" dsh > "$probe/check" || exit 73
    [[ "$(cat "$probe/check")" == dsh ]] || exit 73
    rm -- "$probe/check" && rmdir -- "$probe" || exit 73
    trap - EXIT
  ' -- "$1"
}

grant_workspace_access() {
  local work="$DSH_EFFECTIVE_WORK_DIR" owner
  # macOS 文件共享权限由 Docker Desktop 和当前登录用户管理。
  deploy_is_macos && fail '工作目录不可写，请检查 macOS 文件共享及当前用户权限'
  owner="$(directory_identity "$work")" || fail '无法读取工作目录所有者'
  if [[ "${owner%:*}" == "$DSH_RUN_UID" ]]; then
    chmod u+rwx "$work" || fail '无法授予工作目录所有者读写权限'
  else
    command -v setfacl >/dev/null 2>&1 || fail '现有目录需要 ACL 授权，请先安装 acl 工具或为运行用户授权'
    setfacl -m "u:$DSH_RUN_UID:rwx" -- "$work" || fail '无法为容器用户授权工作目录，文件系统可能不支持 ACL'
  fi
}

verify_directory_permissions() {
  local status
  probe_directory /data || fail '容器无法读写认证数据目录，请核对挂载和运行身份'
  if probe_directory /workspace; then return 0; else status=$?; fi
  [[ "$status" -eq 73 ]] || fail '工作目录容器检查未能执行，未修改宿主权限'
  grant_workspace_access
  probe_directory /workspace || fail '自动授权后工作目录仍无法读写，请核对文件系统及 Docker 挂载权限'
}
compose() { docker compose -p deepseek-harness -f "$HERE/docker-compose.yaml" "$@"; }
