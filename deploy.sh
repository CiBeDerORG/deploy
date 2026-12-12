#!/usr/bin/env bash

# macOS 使用独立的非 root Docker Desktop 入口；Linux 默认软件根目录为 /opt/software。
if [ "$(uname -s)" = "Darwin" ]; then
    macos_entry="$(cd "$(dirname "$0")" && pwd)/macos/deploy.sh"
    [ -f "$macos_entry" ] || { echo "缺少 macOS 部署入口：$macos_entry" >&2; exit 1; }
    exec /bin/bash "$macos_entry" "$@"
fi

if [ -z "${BASH_VERSION:-}" ]; then
    exec bash "$0" "$@"
fi

set -Eeuo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REQUESTED_SOFTWARE_ROOT="${SOFTWARE_ROOT:-}"
DEFAULT_SOFTWARE_ROOT="/opt/software"
LEGACY_LINUX_SOFTWARE_ROOT="/software"
FNOS_SOFTWARE_ROOT="/vol3/1000/software"

SOFTWARE_ROOT=""
GLOBAL_ENV_DIR=""
GLOBAL_ENV=""
GLOBAL_SECRETS=""
LEGACY_GLOBAL_ENV=""
GLOBAL_ENV_EXAMPLE="$ROOT_DIR/.env.example"
GLOBAL_SECRETS_EXAMPLE="$ROOT_DIR/.secrets.example"
GLOBAL_ENV_CREATED=0
GLOBAL_SECRETS_CREATED=0
GLOBAL_ENV_UPDATED=0

DEPRECATED_ENV_KEYS=(
    PORTAINER_HTTP_CONTAINER_PORT
    OPENCODE_VERSION
    FRPS_IMAGE
    PORTAINER_IMAGE
    FRPS_VHOST_HTTP_PORT
    FRPS_VHOST_HTTPS_PORT
    FRPS_HTTP_PUBLIC_PORT
    FRPS_HTTPS_PUBLIC_PORT
    EASYTIER_WEB_USERNAME
    EASYTIER_MODE
    EASYTIER_PEERS
    EASYTIER_NETWORK_NAME
    EASYTIER_NETWORK_SECRET
    GITHUB_RUNNER_VERSION
    GITHUB_RUNNER_WORKDIR
    EASYHOSTAGENT_RELEASE
    EASYNETTOPO_IMAGE
    OPENHANDS_IMAGE
    EASYTIER_IMAGE
    EASYTIER_EXECUTOR_IMAGE
    WEBTOP_IMAGE
    QODER2API_HUB_IMAGE
    MIHOMO_IMAGE
    FLATNAS_IMAGE
    SUB2API_IMAGE
    SUB2API_POSTGRES_IMAGE
    SUB2API_REDIS_IMAGE
    OPENCODE_BASE_IMAGE
    OPENCODE_LOCAL_IMAGE
    OPENCODE_CLI_VERSION
    MIHOMO_NODE_VERSION
    MIHOMO_METACUBEXD_VERSION
    MIHOMO_KERNEL_VERSION
)

SENSITIVE_ENV_KEYS=(
    OPENCODE_SERVER_PASSWORD
    FRPS_DASHBOARD_USER
    FRPS_DASHBOARD_PASSWORD
    PORTAINER_ADMIN_PASSWORD
    GITHUB_RUNNER_TOKEN
)

set_software_root() {
    SOFTWARE_ROOT="$1"
    GLOBAL_ENV_DIR="$SOFTWARE_ROOT/deploy"
    GLOBAL_ENV="$GLOBAL_ENV_DIR/.env"
    GLOBAL_SECRETS="$GLOBAL_ENV_DIR/.secrets"
    LEGACY_GLOBAL_ENV="$SOFTWARE_ROOT/.env"
}

read_env_software_root() {
    local file="$1"
    local line value

    [[ -r "$file" ]] || return 0
    # 旧版把每个业务的整份 .env 追加到了文件末尾。定位时只读全局部分，
    # 否则追加的过期根目录会在 ensure_global_env 有机会修复前中止启动。
    line="$(DEPLOY_MERGE_ROOT="$SOFTWARE_ROOT" awk '
        BEGIN { prefix="# migrated from " ENVIRON["DEPLOY_MERGE_ROOT"] "/" }
        index($0,prefix)==1 && substr($0,length(prefix)+1) ~ /^[^/]+\/deploy\/\.env\r?$/ { exit }
        /^[[:space:]]*SOFTWARE_ROOT[[:space:]]*=/ { root=$0 }
        END { print root }
    ' "$file" 2>/dev/null)" || return 1
    [ -n "$line" ] || return 0

    value="${line#*=}"
    value="$(printf '%s' "$value" | tr -d '\r')"

    case "$value" in
        \"*\") value="${value:1:${#value}-2}" ;;
        \'*\') value="${value:1:${#value}-2}" ;;
    esac

    printf '%s\n' "$value"
}

initialize_paths() {
    local configured_root=""

    if [ -n "$REQUESTED_SOFTWARE_ROOT" ]; then
        set_software_root "$REQUESTED_SOFTWARE_ROOT"
    elif [ -f "$DEFAULT_SOFTWARE_ROOT/deploy/.env" ]; then
        set_software_root "$DEFAULT_SOFTWARE_ROOT"
    elif [ -d "/vol3/1000" ] && [ -f "$FNOS_SOFTWARE_ROOT/deploy/.env" ]; then
        set_software_root "$FNOS_SOFTWARE_ROOT"
    elif [ -f "$LEGACY_LINUX_SOFTWARE_ROOT/deploy/.env" ]; then
        # 兼容旧版 Linux 默认目录；保留已有配置和数据，不自动迁移。
        set_software_root "$LEGACY_LINUX_SOFTWARE_ROOT"
    elif [ -d "/vol3/1000" ]; then
        set_software_root "$FNOS_SOFTWARE_ROOT"
    else
        set_software_root "$DEFAULT_SOFTWARE_ROOT"
    fi

    if [ -f "$GLOBAL_ENV" ]; then
        configured_root="$(read_env_software_root "$GLOBAL_ENV")" || return 1
        if [ -n "$configured_root" ] && [ "$configured_root" != "$SOFTWARE_ROOT" ]; then
            echo "配置错误：$GLOBAL_ENV 中 SOFTWARE_ROOT=$configured_root，但 .env 当前位于 $SOFTWARE_ROOT/deploy/.env。" >&2
            echo "请先迁移整个软件根目录，确保 .env 位于 <SOFTWARE_ROOT>/deploy/.env。" >&2
            exit 1
        fi
    fi
}

usage() {
    cat <<'EOF_USAGE'
用法：
  bash deploy.sh                       交互选择业务
  bash deploy.sh list                  列出可安装业务
  bash deploy.sh <业务类型>            同步到 <SOFTWARE_ROOT>/<业务类型> 并执行安装
  bash deploy.sh <业务类型> install    同上
  bash deploy.sh <业务类型> update     同步最新文件后执行 update.sh
  bash deploy.sh <业务类型> sync       仅同步文件，不启动/更新容器
  sudo bash deploy.sh <业务类型> uninstall  卸载支持此操作的业务（默认保留数据）
  sudo bash deploy.sh easyhostagent force-update  强制在线重新下载并校验指定 Release，保留配对与凭据
  sudo bash deploy.sh easyhostagent pairing  本机生成并打印最新一次性配对信息（不安装、不更新）
  sudo bash deploy.sh mihomo host       原生 systemd 安装完整 Web/Agent/内核（不使用 Docker）
  sudo bash deploy.sh mihomo host-update 更新原生安装（不影响 Docker）
  sudo bash deploy.sh fnos-desktop      宿主机安装 XFCE4 / TigerVNC / noVNC（不使用 Docker）
  sudo bash deploy.sh fnos-desktop update  更新桌面服务（不升级整个系统）
  sudo bash deploy.sh fnos-desktop status|start|stop|restart|logs|uninstall  管理宿主机桌面
  bash deploy.sh env                    初始化/检查 <SOFTWARE_ROOT>/deploy/.env 和 .secrets
  sudo bash deploy.sh proxy connect <容器名>     动态接入 Mihomo 内部代理网络
  sudo bash deploy.sh proxy disconnect <容器名>  断开该代理网络（不改变其他网络）
  sudo bash deploy.sh proxy status [容器名]      查看代理网络接入状态

示例：
  bash deploy.sh opencode
  bash deploy.sh frps update
  bash deploy.sh easytier sync
  sudo bash deploy.sh proxy connect sub2api
  sudo bash deploy.sh proxy disconnect sub2api
  sudo bash deploy.sh mihomo host

说明：
  deploy 仓库可以 clone/pull 到任意目录。
  实际安装根目录由统一 .env 中的 SOFTWARE_ROOT 指定。
  Ubuntu / 普通 Linux 首次部署默认 /opt/software；fnOS 首次部署默认 /vol3/1000/software。
  已有 /software/deploy/.env 的 Linux 主机继续使用旧根目录，不自动迁移。
  所有业务统一读取 <SOFTWARE_ROOT>/deploy/.env 和 .secrets；普通配置与敏感配置分离。
  同步时会保留目标目录中的运行数据和 deploy/.secrets。
EOF_USAGE
}

run_root() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    elif command -v sudo >/dev/null 2>&1; then
        sudo -- "$@"
    else
        echo "需要 root 权限写入 $SOFTWARE_ROOT，请使用 sudo 或安装 sudo。" >&2
        exit 1
    fi
}

migrate_global_env_path() {
    if [ ! -f "$GLOBAL_ENV" ] && [ -f "$LEGACY_GLOBAL_ENV" ]; then
        echo "发现旧全局配置：$LEGACY_GLOBAL_ENV"
        echo "迁移到新位置：$GLOBAL_ENV"
        run_root mv "$LEGACY_GLOBAL_ENV" "$GLOBAL_ENV" || return 1
        run_root chown root:root "$GLOBAL_ENV" || return 1
        run_root chmod 0600 "$GLOBAL_ENV" || return 1
        GLOBAL_ENV_UPDATED=1
        return 0
    fi

    if [ -f "$GLOBAL_ENV" ] && [ -f "$LEGACY_GLOBAL_ENV" ]; then
        echo "提示：检测到旧全局配置 $LEGACY_GLOBAL_ENV，但当前仅使用 $GLOBAL_ENV。" >&2
    fi
}

migrate_legacy_envs() {
    local result
    result="$(run_root bash -s -- "$GLOBAL_ENV" "$GLOBAL_ENV_EXAMPLE" "$SOFTWARE_ROOT" "${DEPRECATED_ENV_KEYS[*]}" <<'MERGE_ENV'
set -eu
target=$1 template=$2 root=$3 deprecated=$4
files=("$template")
if [[ -f "$target" ]]; then
    mode=repair
    files+=("$target")
else
    mode=create
    shopt -s nullglob
    for file in "$root"/*/deploy/.env; do [[ ! -f "$file" ]] || files+=("$file"); done
fi
umask 077
staged=$(mktemp "$target.tmp.XXXXXXXX")
trap 'rm -f -- "$staged"' EXIT
DEPLOY_MERGE_ROOT="$root" awk -v mode="$mode" -v deprecated="$deprecated" '
    function fail(key) {
        print "配置迁移失败：变量 " key " 的定义不明确，请核对旧配置（值不打印）" > "/dev/stderr"
        failed=1; exit 1
    }
    function literal(value,    first) {
        first=substr(value,1,1)
        if ((first=="\"" || first==sprintf("%c",39)) && length(value)>=2 && substr(value,length(value))==first)
            value=substr(value,2,length(value)-2)
        return "v" value
    }
    BEGIN {
        root=ENVIRON["DEPLOY_MERGE_ROOT"]
        prefix="# migrated from " root "/"
        split(deprecated,removed," "); for (i in removed) obsolete[removed[i]]=1
    }
    {
        line=$0; sub(/\r$/, "", line)
        istemplate=(FILENAME==ARGV[1])
        if (!istemplate && mode=="repair" && index(line,prefix)==1 &&
            substr(line,length(prefix)+1) ~ /^[^/]+\/deploy\/\.env$/) {
            section=line
            lines[++n]="# 已导入旧配置：" substr(line,length("# migrated from ")+1)
            next
        }
        imported=(!istemplate && (mode=="create" || section!=""))
        source=(mode=="create" ? FILENAME : section)
        trimmed=line; sub(/^[ \t]+/,"",trimmed)
        if (trimmed=="" || substr(trimmed,1,1)=="#") {
            if (!istemplate || mode=="create") lines[++n]=$0
            next
        }
        at=index(trimmed,"="); key=substr(trimmed,1,at-1); sub(/[ \t]+$/,"",key)
        if (!at || key !~ /^[A-Za-z_][A-Za-z0-9_]*$/) fail("（格式错误）")
        # 业务旧文件不可改变统一 .env 自身的定位；首次创建时由模板写入选定目录。
        if (key in obsolete || (imported && key=="SOFTWARE_ROOT")) next
        value=substr(trimmed,at+1)
        if (istemplate && key=="SOFTWARE_ROOT") { line=key "=" root; value=root }
        if (istemplate) defaults[key]=literal(value)
        if (istemplate && mode=="repair") next
        if (seen[source SUBSEP key]++) fail(key)
        if (imported) {
            if (key in inherited) { if (inherited[key] != literal(value)) fail(key); next }
            if (mode=="repair" && key in base && base[key]!=defaults[key] && base[key]!=literal(value)) fail(key)
            inherited[key]=literal(value)
        } else base[key]=literal(value)
        if (!(key in position)) position[key]=++n
        lines[position[key]]=line
    }
    END { if (!failed) for (i=1;i<=n;i++) print lines[i] }
' "${files[@]}" > "$staged"
mv -fT -- "$staged" "$target"
printf '%s\n' "$mode"
MERGE_ENV
)" || return 1
    case "$result" in
        create) GLOBAL_ENV_CREATED=1; echo "已创建普通配置：$GLOBAL_ENV" ;;
        repair) GLOBAL_ENV_UPDATED=1; echo "已整理旧版迁移生成的普通配置：$GLOBAL_ENV" ;;
    esac
}

remove_deprecated_env_keys() {
    local key
    for key in "${DEPRECATED_ENV_KEYS[@]}"; do
        if run_root grep -Eq "^[[:space:]]*${key}[[:space:]]*=" "$GLOBAL_ENV"; then
            run_root sed -i "/^[[:space:]]*${key}[[:space:]]*=/d" "$GLOBAL_ENV"
            GLOBAL_ENV_UPDATED=1
        fi
        if [ -f "$GLOBAL_SECRETS" ] && run_root grep -Eq "^[[:space:]]*${key}[[:space:]]*=" "$GLOBAL_SECRETS"; then
            run_root sed -i "/^[[:space:]]*${key}[[:space:]]*=/d" "$GLOBAL_SECRETS"
            GLOBAL_ENV_UPDATED=1
        fi
    done
}

sync_template_keys() {
    local template="$1" target="$2" label="$3" line key trimmed keys
    local -A existing=() template_seen=()
    local -a pending=() pending_keys=()
    [ -f "$template" ] || return 0
    # Read only names, never source/print values. Match the key whitespace that
    # the service config readers accept, and reject ambiguity before any append.
    if ! keys="$(run_root awk -v label="$label" '
        {
            line=$0
            sub(/\r$/, "", line)
            sub(/^[[:space:]]*/, "", line)
            if (line == "" || line ~ /^#/) next
            equals=index(line, "=")
            if (!equals) next
            key=substr(line, 1, equals-1)
            sub(/[[:space:]]*$/, "", key)
            if (key !~ /^[A-Za-z_][A-Za-z0-9_]*$/) next
            if (seen[key]++) {
                printf "配置错误：%s 中变量 %s 重复定义；未同步模板（值不打印）\n", label, key > "/dev/stderr"
                invalid=1
                exit 1
            }
        }
        END { if (!invalid) for (key in seen) print key }
    ' "$target")"; then
        return 1
    fi
    while IFS= read -r key; do
        [ -z "$key" ] || existing[$key]=1
    done <<< "$keys"
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        trimmed="${line#"${line%%[![:space:]]*}"}"
        case "$trimmed" in ''|'#'*) continue ;; esac
        [[ "$trimmed" == *=* ]] || continue
        key="${trimmed%%=*}"
        key="${key%"${key##*[![:space:]]}"}"
        [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
        if [[ ${template_seen[$key]+defined} ]]; then
            echo "配置错误：$label 模板中变量 $key 重复定义；未同步模板（值不打印）" >&2
            return 1
        fi
        template_seen[$key]=1
        if [[ ! ${existing[$key]+defined} ]]; then
            [ "$key" != "SOFTWARE_ROOT" ] || line="SOFTWARE_ROOT=$SOFTWARE_ROOT"
            pending+=("$line")
            pending_keys+=("$key")
        fi
    done < "$template"
    if (( ${#pending[@]} )); then
        run_root sh -c 'target=$1; shift; printf "\n%s\n" "$@" >> "$target"' sh "$target" "${pending[@]}" || return 1
        for key in "${pending_keys[@]}"; do echo "已补充 $label 配置项：$key"; done
        GLOBAL_ENV_UPDATED=1
    fi
}

set_config_line() {
    local file="$1" key="$2" line="$3"
    run_root sh -c 'sed -i "/^$2=/d" "$1"; printf "%s\n" "$3" >> "$1"' sh "$file" "$key" "$line"
}

migrate_easytier_default_ports() {
    local key old_value new_value line value
    while IFS='|' read -r key old_value new_value; do
        line="$(run_root grep -E "^$key=" "$GLOBAL_ENV" 2>/dev/null | tail -n 1 || true)"
        [ -n "$line" ] || continue
        value="${line#*=}"
        if [ "$value" = "$old_value" ]; then
            set_config_line "$GLOBAL_ENV" "$key" "$key=$new_value"
            echo "已迁移 EasyTier 默认端口：$key $old_value -> $new_value"
            GLOBAL_ENV_UPDATED=1
        fi
    done <<'EOF_EASYTIER_PORTS'
EASYTIER_PORT|11010|7005
EASYTIER_RPC_PORT|15888|7006
EASYTIER_WEB_PORT|11211|7007
EASYTIER_CONFIG_PORT|22020|7008
EOF_EASYTIER_PORTS

    line="$(run_root grep -E '^EASYTIER_WEB_API_HOST=' "$GLOBAL_ENV" 2>/dev/null | tail -n 1 || true)"
    if [ -n "$line" ]; then
        value="${line#*=}"
        case "$value" in
            *:11211)
                value="${value%:11211}:7007"
                set_config_line "$GLOBAL_ENV" EASYTIER_WEB_API_HOST "EASYTIER_WEB_API_HOST=$value"
                echo "已迁移 EasyTier Web 地址端口：11211 -> 7007"
                GLOBAL_ENV_UPDATED=1
                ;;
        esac
    fi

    line="$(run_root grep -E '^EASYTIER_CONFIG_SERVER=' "$GLOBAL_ENV" 2>/dev/null | tail -n 1 || true)"
    if [ -n "$line" ]; then
        value="${line#*=}"
        case "$value" in
            *:22020/*)
                value="$(printf '%s' "$value" | sed 's/:22020\//:7008\//')"
                set_config_line "$GLOBAL_ENV" EASYTIER_CONFIG_SERVER "EASYTIER_CONFIG_SERVER=$value"
                echo "已迁移 EasyTier Config Server 地址端口：22020 -> 7008"
                GLOBAL_ENV_UPDATED=1
                ;;
        esac
    fi
}

migrate_flatnas_default_port() {
    local line value
    line="$(run_root grep -E '^FLATNAS_HTTP_PORT=' "$GLOBAL_ENV" 2>/dev/null | tail -n 1 || true)"
    [ -n "$line" ] || return 0
    value="${line#*=}"
    if [ "$value" = "23000" ]; then
        run_root sed -i '/^FLATNAS_HTTP_PORT=23000$/d' "$GLOBAL_ENV"
        if run_root grep -q '^EASYTIER_CONFIG_PORT=' "$GLOBAL_ENV"; then
            run_root sed -i '/^EASYTIER_CONFIG_PORT=/a FLATNAS_HTTP_PORT=7009' "$GLOBAL_ENV"
        else
            run_root sh -c 'printf "\nFLATNAS_HTTP_PORT=7009\n" >> "$1"' sh "$GLOBAL_ENV"
        fi
        echo "已迁移 FlatNas 旧默认端口：23000 -> 7009（如已部署，请执行 flatnas update）"
        GLOBAL_ENV_UPDATED=1
    fi
}

migrate_sensitive_env_keys() {
    local result
    result="$(run_root bash -s -- "$GLOBAL_ENV" "$GLOBAL_SECRETS" "$GLOBAL_SECRETS_EXAMPLE" "${SENSITIVE_ENV_KEYS[*]}" <<'MOVE_SECRETS'
set -eu
source_file=$1 target=$2 baseline=$2 template=$3 keys=$4 fresh=0
if [[ ! -f "$target" ]]; then baseline=$template; fresh=1; fi
umask 077
staged_source=$(mktemp "$source_file.tmp.XXXXXXXX")
staged_secret=""
trap 'rm -f -- "$staged_source" "${staged_secret:-}"' EXIT
staged_secret=$(mktemp "$target.tmp.XXXXXXXX")
# 同时校验两个输入。秘密只在文件间传递，值从不进入命令行或日志。
if ! migrated=$(DEPLOY_ENV_STAGE="$staged_source" DEPLOY_SECRET_STAGE="$staged_secret" awk -v keys="$keys" -v fresh="$fresh" '
    function blank(v) { return v=="" || v=="\"\"" || v==sprintf("%c%c",39,39) }
    BEGIN {
        plain=ENVIRON["DEPLOY_ENV_STAGE"]; secret=ENVIRON["DEPLOY_SECRET_STAGE"]
        split(keys,names," "); for (i in names) sensitive[names[i]]=1
    }
    {
        src=(FILENAME==ARGV[1]); line=$0; sub(/\r$/, "", line); sub(/^[ \t]+/,"",line)
        at=index(line,"="); key=substr(line,1,at-1); sub(/[ \t]+$/,"",key)
        if (at && key ~ /^[A-Za-z_][A-Za-z0-9_]*$/ && seen[FILENAME SUBSEP key]++) {
            print "配置错误：变量 " key " 重复定义（值不打印）" > "/dev/stderr"; failed=1; exit 1
        }
        if (!at || !(key in sensitive)) { print $0 > (src ? plain : secret); next }
        value=substr(line,at+1)
        if (src) { imported[key]=$0; hasvalue[key]=!blank(value); order[++n]=key; next }
        # 模板的默认值可以由旧用户值覆盖，已有 .secrets 的非空值则始终优先。
        present[key]=1
        if (key in imported && (fresh || (hasvalue[key] && blank(value)))) print imported[key] > secret
        else print $0 > secret
    }
    END {
        if (failed) exit 1
        for (i=1;i<=n;i++) { key=order[i]; if (!(key in present)) print imported[key] > secret }
        if (n) print "migrated"
    }
' "$source_file" "$baseline"); then exit 1; fi
if [[ $fresh == 1 || -n $migrated ]]; then
    mv -fT -- "$staged_secret" "$target"
fi
if [[ -n $migrated ]]; then
    # 即使第二次 rename 失败，来源仍在；重试会保留已经落地的非空目标值。
    mv -fT -- "$staged_source" "$source_file"
    echo migrated
fi
MOVE_SECRETS
)" || return 1
    if [[ -n "$result" ]]; then
        GLOBAL_ENV_UPDATED=1
        echo "已将普通配置中的敏感项迁入 .secrets"
    fi
}

ensure_global_env() {
    run_root mkdir -p "$SOFTWARE_ROOT" "$GLOBAL_ENV_DIR" || return 1
    migrate_global_env_path || return 1

    # 只有首次创建及历史拼接文件需要合并；已有统一配置旁的旧文件只是备份。
    if [[ ! -f "$GLOBAL_ENV" ]] || run_root grep -Fq -- "# migrated from $SOFTWARE_ROOT/" "$GLOBAL_ENV"; then
        migrate_legacy_envs || return 1
    else
        [[ $? == 1 ]] || return 1
    fi

    if [ ! -f "$GLOBAL_SECRETS" ]; then
        [ -f "$GLOBAL_SECRETS_EXAMPLE" ] || { echo "敏感配置模板不存在：$GLOBAL_SECRETS_EXAMPLE" >&2; return 1; }
        GLOBAL_SECRETS_CREATED=1
    fi

    # Remove old IMAGE/RELEASE keys before the duplicate-key scan.
    remove_deprecated_env_keys || return 1
    sync_template_keys "$GLOBAL_ENV_EXAMPLE" "$GLOBAL_ENV" ".env" || return $?
    migrate_sensitive_env_keys || return 1
    sync_template_keys "$GLOBAL_SECRETS_EXAMPLE" "$GLOBAL_SECRETS" ".secrets" || return $?
    migrate_easytier_default_ports || return 1
    migrate_flatnas_default_port || return 1
    run_root chown root:root "$GLOBAL_ENV" "$GLOBAL_SECRETS" || return 1
    run_root chmod 0600 "$GLOBAL_ENV" "$GLOBAL_SECRETS" || return 1
    sync_shared_libraries || return $?

    if [ "$GLOBAL_ENV_CREATED" -eq 1 ] || [ "$GLOBAL_SECRETS_CREATED" -eq 1 ]; then
        echo "请检查并填写："
        echo "  普通配置: $GLOBAL_ENV"
        echo "  敏感配置: $GLOBAL_SECRETS"
    fi
}

discover_tasks() {
    local installer task
    for installer in "$ROOT_DIR"/*/deploy/install.sh; do
        [ -f "$installer" ] || continue
        task="$(basename "$(dirname "$(dirname "$installer")")")"
        printf '%s\n' "$task"
    done | sort
}

load_tasks() {
    mapfile -t TASKS < <(discover_tasks)
    if [ "${#TASKS[@]}" -eq 0 ]; then
        echo "没有发现可安装业务：期望目录结构为 <业务类型>/deploy/install.sh" >&2
        exit 1
    fi
}

list_tasks() {
    local i
    load_tasks
    printf '\n%-5s %s\n' '编号' '业务类型'
    for i in "${!TASKS[@]}"; do
        printf '%-5s %s\n' "$((i + 1))" "${TASKS[$i]}"
    done
}

resolve_task() {
    local choice="$1" i
    load_tasks

    if [[ "$choice" =~ ^[0-9]+$ ]]; then
        if [ "$choice" -ge 1 ] && [ "$choice" -le "${#TASKS[@]}" ]; then
            printf '%s\n' "${TASKS[$((choice - 1))]}"
            return 0
        fi
    fi

    for i in "${TASKS[@]}"; do
        if [ "$choice" = "$i" ]; then
            printf '%s\n' "$i"
            return 0
        fi
    done

    echo "未知业务类型：$choice" >&2
    return 1
}

sync_shared_libraries() (
    local target_dir="$GLOBAL_ENV_DIR/lib" module source_file target_file stage i
    local -a modules=(image-sources.sh release-sources.sh source-migration.sh app-config.sh docker-port-mapping.sh platform.sh versions.sh versions.env)
    local -a published=()
    local -A changes=()
    # 整套输入和目标先检查完，再写运行目录。
    for module in "${modules[@]}"; do
        source_file="$ROOT_DIR/lib/$module"
        target_file="$target_dir/$module"
        if [[ ! -f "$source_file" || -L "$source_file" ]]; then
            echo "共享文件缺失或是符号链接：$source_file，请完整更新 deploy 仓库。" >&2
            return 1
        fi
        if [[ -L "$target_file" || ( -e "$target_file" && ! -f "$target_file" ) ]]; then
            echo "共享文件目标必须是普通文件：$target_file" >&2
            return 1
        fi
    done
    run_root mkdir -p -- "$target_dir" || return $?
    stage="$(run_root mktemp -d "$target_dir/.shared-library.XXXXXXXX")" || return $?
    finish_shared_sync() {
        local status=$? restored=1
        if (( status != 0 )); then
            for ((i=${#published[@]}-1; i>=0; i--)); do
                module="${published[i]}"
                target_file="$target_dir/$module"
                case "${changes[$module]}" in
                    create) run_root rm -f -- "$target_file" || restored=0 ;;
                    replace) run_root mv -fT -- "$stage/old-$module" "$target_file" || restored=0 ;;
                    metadata)
                        run_root chown --reference="$stage/old-$module" -- "$target_file" || restored=0
                        run_root chmod --reference="$stage/old-$module" -- "$target_file" || restored=0
                        ;;
                esac
            done
        fi
        if (( restored )); then
            run_root rm -rf -- "$stage" || exit 1
        else
            echo "恢复共享库失败，备份保留在 $stage" >&2
        fi
        exit "$status"
    }
    trap finish_shared_sync EXIT
    for module in "${modules[@]}"; do
        source_file="$ROOT_DIR/lib/$module"
        target_file="$target_dir/$module"
        if [[ -f "$target_file" ]]; then
            if [[ "$(run_root stat -c %u:%g:%a -- "$target_file")" == 0:0:644 ]] &&
                run_root cmp -s -- "$source_file" "$target_file"; then
                continue
            fi
            run_root cp -a -- "$target_file" "$stage/old-$module" || return $?
            # 仓库与安装目录重合时，保留原文件，只修正所有者和权限。
            if [[ "$source_file" -ef "$target_file" ]]; then
                changes[$module]=metadata
                continue
            fi
            changes[$module]=replace
        else
            changes[$module]=create
        fi
        run_root install -o root -g root -m 0644 -- "$source_file" "$stage/new-$module" || return $?
    done

    for module in "${modules[@]}"; do
        [[ ${changes[$module]+changed} ]] || continue
        target_file="$target_dir/$module"
        if [[ ${changes[$module]} == metadata ]]; then
            published+=("$module")
            run_root chown root:root -- "$target_file" && run_root chmod 0644 -- "$target_file" || return $?
        else
            run_root mv -fT -- "$stage/new-$module" "$target_file" || return $?
            published+=("$module")
        fi
    done
)
sync_task() {
    local task="$1"
    local source_dir="$ROOT_DIR/$task"
    local target_dir="$SOFTWARE_ROOT/$task"
    local -a sync_excludes=(
        --exclude='./deploy/.env'
        --exclude='./deploy/.secrets'
        --exclude='./config'
        --exclude='./data'
        --exclude='./state'
        --exclude='./workspace'
        --exclude='./backup'
    )
    [ "$task" != mihomo ] || sync_excludes+=(--exclude='./runtime')
    [ "$task" != easynettopo ] || sync_excludes+=(--exclude='./ssh')

    [ -d "$source_dir" ] || {
        echo "源目录不存在：$source_dir" >&2
        return 1
    }

    if ! command -v tar >/dev/null 2>&1; then
        echo "缺少 tar，无法同步部署文件。" >&2
        return 1
    fi

    # 先在私有目录完整解包。发布时只替换归档中的文件，保留运行目录和挂载点。
    (
        local work stage='' entry relative dest backup i sync_lock script mode
        local -a published=() backups=() added_dirs=()
        local -A previous_modes=()
        work="$(mktemp -d "/tmp/deploy-${task}.XXXXXXXX")" || exit $?
        # 只为本次会写入或移除的文件留备份，运行中的数据目录不参与复制。
        remember_file() {
            local relative="$1" dest="$target_dir/$1" backup="$stage/old/${#published[@]}/$1"
            if run_root test -e "$dest" || run_root test -L "$dest"; then
                if ! run_root test -f "$dest" && ! run_root test -L "$dest"; then
                    echo "无法替换已有的非普通部署文件：$dest" >&2
                    return 1
                fi
                run_root mkdir -p -- "${backup%/*}" || return $?
                run_root cp -a --reflink=auto -- "$dest" "$backup" || return $?
            else
                backup=''
            fi
            published+=("$relative")
            backups+=("$backup")
        }
        finish_sync() {
            local status=$? restored=1
            if (( status != 0 )); then
                for script in "${!previous_modes[@]}"; do
                    mode="${previous_modes[$script]}"
                    if [[ "$(run_root stat -Lc %a -- "$script")" != "$mode" ]]; then
                        run_root chmod "$mode" -- "$script" || restored=0
                    fi
                done
                for ((i=${#published[@]}-1; i>=0; i--)); do
                    relative="${published[i]}"
                    dest="$target_dir/$relative"
                    backup="${backups[i]}"
                    if [[ -n "$backup" ]]; then
                        run_root mv -fT -- "$backup" "$dest" || restored=0
                    else
                        run_root rm -f -- "$dest" || restored=0
                    fi
                done
                for ((i=${#added_dirs[@]}-1; i>=0; i--)); do
                    run_root rmdir -- "${added_dirs[i]}" || restored=0
                done
            fi
            if (( ! restored )); then
                echo "恢复部署文件失败，已保留备份：$stage/old" >&2
            elif [[ -n "$stage" ]]; then
                run_root rm -rf -- "$stage" || exit 1
            fi
            rm -rf -- "$work" || exit 1
            exit "$status"
        }
        trap finish_sync EXIT
        tar "${sync_excludes[@]}" -C "$source_dir" -cf "$work/app.tar" . || exit $?
        run_root mkdir -p -- "$SOFTWARE_ROOT" || exit $?
        stage="$(run_root mktemp -d "$SOFTWARE_ROOT/.deploy-${task}.XXXXXXXX")" || exit $?
        run_root mkdir -- "$stage/new" "$stage/old" || exit $?
        run_root tar -C "$stage/new" -xf "$work/app.tar" || exit $?
        run_root find "$stage/new" -mindepth 1 -print0 > "$work/entries" || exit $?

        exec {sync_lock}<"$SOFTWARE_ROOT" || exit $?
        flock -x "$sync_lock" || exit $?
        if ! run_root test -d "$target_dir"; then
            run_root mkdir -- "$target_dir" || exit $?
            added_dirs+=("$target_dir")
            run_root chown --reference="$stage/new" -- "$target_dir" || exit $?
            run_root chmod --reference="$stage/new" -- "$target_dir" || exit $?
        fi
        while IFS= read -r -d '' entry; do
            relative="${entry#"$stage/new/"}"
            dest="$target_dir/$relative"
            if run_root test -d "$entry" && ! run_root test -L "$entry"; then
                if ! run_root test -L "$dest" && run_root test -d "$dest"; then continue; fi
                run_root mkdir -- "$dest" || exit $?
                added_dirs+=("$dest")
                run_root chown --reference="$entry" -- "$dest" || exit $?
                run_root chmod --reference="$entry" -- "$dest" || exit $?
                continue
            fi
            remember_file "$relative" || exit $?
            run_root mv -fT -- "$entry" "$dest" || exit $?
        done < "$work/entries"

        # 原生配置模板只补缺失文件，运行时 .env/.secrets 永远不从仓库复制。
        if [ -d "$source_dir/config" ] && [ ! -L "$source_dir/config" ]; then
            local config_source destination parent current part
            local -a config_parts
            find "$source_dir/config" -type f ! -name '.env' ! -name '.secrets' -print0 > "$work/templates" || exit $?
            while IFS= read -r -d '' config_source; do
                relative="${config_source#"$source_dir/"}"
                destination="$target_dir/$relative"
                parent="${relative%/*}"; current="$target_dir"
                IFS=/ read -r -a config_parts <<< "$parent"
                for part in "${config_parts[@]}"; do
                    current="$current/$part"
                    if run_root test -L "$current"; then
                        echo "配置目录不能经过符号链接" >&2; exit 1
                    fi
                    if ! run_root test -d "$current"; then
                        run_root mkdir -- "$current" || exit $?
                        added_dirs+=("$current")
                    fi
                done
                if ! run_root test -e "$destination" && ! run_root test -L "$destination"; then
                    remember_file "$relative" || exit $?
                    run_root cp -n -- "$config_source" "$destination" || exit $?
                fi
            done < "$work/templates"
        fi

        # Mihomo 升级仅清理旧版遗留的固定文件，保留用户配置和数据。
        if [ "$task" = mihomo ]; then
            local obsolete
            for obsolete in \
                deploy/lib.sh \
                deploy/config.example.yaml \
                deploy/profile.example.yaml \
                tests/password-config.sh \
                tests/all-in-one.sh; do
                if ! run_root test -e "$target_dir/$obsolete" && ! run_root test -L "$target_dir/$obsolete"; then continue; fi
                remember_file "$obsolete" || exit $?
                run_root rm -f -- "$target_dir/$obsolete" || exit $?
            done
        fi

        local -a launchers=("$target_dir/deploy/install.sh" "$target_dir/deploy/update.sh")
        if [ "$task" = mihomo ]; then launchers+=("$target_dir/deploy"/host-*.sh); fi
        for script in "${launchers[@]}"; do
            [ -f "$script" ] || continue
            mode="$(run_root stat -Lc %a -- "$script")" || exit $?
            previous_modes["$script"]="$mode"
            run_root chmod +x "$script" || exit $?
        done
        sync_shared_libraries || exit $?
    ) || return $?

    echo "已同步：$source_dir -> $target_dir"
}

initialize_app_config() {
    local task="$1"
    [ -f "$SOFTWARE_ROOT/$task/deploy/config.env.example" ] || return 0
    run_root bash -c 'source "$1"; deploy_load_app_config "$2" "$3"' \
        deploy-config "$SOFTWARE_ROOT/deploy/lib/app-config.sh" "$SOFTWARE_ROOT" "$task"
}

run_task() {
    local task="$1"
    local action="${2:-install}"
    local target_dir="$SOFTWARE_ROOT/$task"
    local script
    shift 2 || true

    case "$action" in
        grant)
            [ "$task" = easyhostagent ] || { echo "grant 仅支持 easyhostagent" >&2; return 1; }
            script="$ROOT_DIR/easyhostagent/deploy/grant.sh"
            [ -f "$script" ] || { echo "本机应用授权脚本不存在，请更新 deploy 仓库" >&2; return 1; }
            run_root bash "$script" "$@"
            return $?
            ;;
        pairing)
            [ "$task" = easyhostagent ] || { echo "pairing 仅支持 easyhostagent" >&2; return 1; }
            script="$ROOT_DIR/easyhostagent/deploy/pairing.sh"
            [ -f "$script" ] || { echo "本机配对脚本不存在，请更新 deploy 仓库" >&2; return 1; }
            # 一次性配对只调用已安装的原生 Agent，不能触发同步、安装或配置初始化。
            run_root bash "$script"
            return $?
            ;;
        install|up)
            script="$target_dir/deploy/install.sh"
            ;;
        update|pull)
            script="$target_dir/deploy/update.sh"
            ;;
        force-update)
            [ "$task" = easyhostagent ] || { echo "force-update 仅支持原生 easyhostagent" >&2; return 1; }
            script="$target_dir/deploy/install.sh"
            ;;
        host|host-update)
            [ "$task" = mihomo ] || { echo "host/host-update 仅支持 mihomo" >&2; return 1; }
            script="$target_dir/deploy/host-install.sh"
            ;;
        status|start|stop|restart|logs|uninstall)
            if [ "$task" = fnos-desktop ]; then
                script="$target_dir/deploy/manage.sh"
                run_root test -f "$target_dir/state/owned-units" || {
                    echo "未发现 fnos-desktop 安装记录，请先运行 sudo bash deploy.sh fnos-desktop install。" >&2
                    return 1
                }
                run_root test -f "$script" || {
                    echo "已安装的 fnos-desktop 缺少管理脚本：$script" >&2
                    return 1
                }
                run_root bash "$script" "$action"
                return $?
            fi
            [ "$action" = uninstall ] || { echo "管理操作仅支持 fnos-desktop" >&2; return 1; }
            if [ ! -f "$ROOT_DIR/$task/deploy/uninstall.sh" ]; then
                echo "$task 尚未提供标准卸载脚本，请查看其 README 中的卸载说明。" >&2
                return 1
            fi
            script="$target_dir/deploy/uninstall.sh"
            ;;
        sync)
            sync_task "$task" || return $?
            initialize_app_config "$task"
            return $?
            ;;
        *)
            echo "不支持的操作：$action" >&2
            echo "支持：install / update / sync；有 uninstall.sh 的业务支持 uninstall；mihomo 另支持 host / host-update；fnos-desktop 另支持 status/start/stop/restart/logs/uninstall；easyhostagent 另支持 pairing" >&2
            return 1
            ;;
    esac

    sync_task "$task" || return $?

    ensure_global_env || return $?
    initialize_app_config "$task" || return $?
    if [ "$GLOBAL_ENV_CREATED" -eq 1 ] || [ "$GLOBAL_SECRETS_CREATED" -eq 1 ]; then
        return 2
    fi

    if [ ! -f "$script" ]; then
        if [ "$action" = "update" ] || [ "$action" = "pull" ]; then
            echo "该业务没有 update.sh：$script" >&2
            echo "可执行：bash deploy.sh $task install" >&2
        else
            echo "安装脚本不存在：$script" >&2
        fi
        return 1
    fi

    echo "执行：$script"
    if [ "$action" = host-update ]; then
        run_root bash "$script" update
    elif [ "$action" = force-update ]; then
        run_root bash "$script" force-update
    else
        run_root bash "$script"
    fi
}

interactive() {
    local choice task action

    list_tasks
    printf '\n仓库位置：%s\n' "$ROOT_DIR"
    printf '安装根目录：%s/<业务类型>\n\n' "$SOFTWARE_ROOT"
    read -r -p '请选择业务编号或名称（0 退出）：' choice || return 0

    case "$choice" in
        0|q|quit) return 0 ;;
    esac

    task="$(resolve_task "$choice")" || return 1
    if [ "$task" = mihomo ]; then
        read -r -p '操作 install/update/sync/host/host-update（默认 Docker install）：' action || return 0
    elif [ "$task" = easyhostagent ]; then
        read -r -p '操作 install/update/force-update/sync/uninstall/pairing（本机授权请用 grant 命令）（默认 install）：' action || return 0
    elif [ "$task" = fnos-desktop ]; then
        read -r -p '操作 install/update/sync/status/start/stop/restart/logs/uninstall（默认原生 install）：' action || return 0
    elif [ -f "$ROOT_DIR/$task/deploy/uninstall.sh" ]; then
        read -r -p '操作 install/update/sync/uninstall（默认 install）：' action || return 0
    else
        read -r -p '操作 install/update/sync（默认 install）：' action || return 0
    fi
    run_task "$task" "${action:-install}"
}

main() {
    case "${1:-}" in
        -h|--help|help)
            usage
            ;;
        list)
            list_tasks
            ;;
        proxy)
            case "${2:-}" in
                connect|disconnect) [ "$#" -eq 3 ] || { usage >&2; return 1; } ;;
                status) [ "$#" -le 3 ] || { usage >&2; return 1; } ;;
                *) usage >&2; return 1 ;;
            esac
            [ -f "$ROOT_DIR/mihomo/deploy/proxy-network.sh" ] ||
                { echo "代理网络管理脚本不存在，请更新 deploy 仓库。" >&2; return 1; }
            run_root bash "$ROOT_DIR/mihomo/deploy/proxy-network.sh" "${@:2}"
            ;;
        env)
            ensure_global_env || return $?
            if [ "$GLOBAL_ENV_CREATED" -eq 1 ] || [ "$GLOBAL_SECRETS_CREATED" -eq 1 ]; then
                echo "统一配置已创建：$GLOBAL_ENV / $GLOBAL_SECRETS"
            elif [ "$GLOBAL_ENV_UPDATED" -eq 1 ]; then
                echo "统一配置已更新：$GLOBAL_ENV / $GLOBAL_SECRETS"
            else
                echo "统一配置已是最新：$GLOBAL_ENV / $GLOBAL_SECRETS"
            fi
            ;;
        '')
            interactive
            ;;
        *)
            if [ "$#" -gt 2 ] && ! { [ "${1:-}" = easyhostagent ] && [ "${2:-}" = grant ] && [ "$#" -ge 5 ]; }; then
                usage >&2
                return 1
            fi
            local task
            task="$(resolve_task "$1")" || return 1
            run_task "$task" "${2:-install}" "${@:3}"
            ;;
    esac
}

initialize_paths
main "$@"
