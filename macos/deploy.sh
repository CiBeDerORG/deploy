#!/usr/bin/env bash
# macOS 原生工具与 Docker Desktop 部署入口，使用系统自带 Bash 3.2。
set -euo pipefail

die() { printf 'macOS 部署：%s\n' "$*" >&2; exit 1; }
[[ "$(uname -s)" == Darwin ]] || die "本入口仅支持 macOS"
[[ "$(id -u)" -ne 0 ]] || die "请用普通登录用户执行 bash deploy.sh，不要 sudo"

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

usage() {
    cat <<'HELP'
macOS 通用部署命令（请用普通用户运行，不要 sudo）：
  bash deploy.sh list
  bash deploy.sh env
  bash deploy.sh <应用> sync
  bash deploy.sh easynettopo install|update|uninstall
  bash deploy.sh portainer install|update|uninstall
  bash deploy.sh autoglm-gui install|update|uninstall
  bash deploy.sh maestro install|update|uninstall
  bash deploy.sh easyhostagent install|update|force-update|uninstall|status|identity|pairing

默认 SOFTWARE_ROOT=/opt/software，可用 SOFTWARE_ROOT=/绝对路径 覆盖。
仅已通过 macOS 适配的应用允许 install/update/uninstall。
Linux/FnOS 原安装脚本不在 macOS 上执行。
HELP
}

ensure_root_writable() {
    if [[ ! -d "$SOFTWARE_ROOT" ]]; then
        mkdir -p "$SOFTWARE_ROOT" 2>/dev/null ||
            die "无法创建 ${SOFTWARE_ROOT}。请先执行：sudo mkdir -p '$SOFTWARE_ROOT' && sudo chown \"$(id -u):$(id -g)\" '$SOFTWARE_ROOT'"
    fi
    [[ -d "$SOFTWARE_ROOT" && -w "$SOFTWARE_ROOT" ]] ||
        die "$SOFTWARE_ROOT 不可写；请把该目录授权给当前登录用户，不要使用 sudo 运行部署"
}

# 只校验 KEY=VALUE 名称和重复键，不 source 用户配置、也不输出密码。
validate_env() {
    awk '
      {
        s=$0; sub(/\r$/, "", s); sub(/^[[:space:]]*/, "", s)
        if (s == "" || s ~ /^#/) next
        n=index(s, "="); if (!n) exit 1
        k=substr(s, 1, n-1); sub(/[[:space:]]*$/, "", k)
        if (k !~ /^[A-Za-z_][A-Za-z0-9_]*$/ || seen[k]++) exit 1
      }
    ' "$1" || die "配置包含无效或重复键：$1"
}

create_env_file() {
    local source="$1" target="$2" tmp
    [[ ! -L "$target" ]] || die "不接受符号链接配置文件：$target"
    if [[ ! -e "$target" ]]; then
        tmp="$(mktemp "$target.tmp.XXXXXXXX")" || die "无法创建配置临时文件"
        if [[ "$target" == "$ENV_FILE" ]]; then
            awk -v root="$SOFTWARE_ROOT" '/^SOFTWARE_ROOT=/{print "SOFTWARE_ROOT=" root; next} {print}' "$source" > "$tmp"
        else
            cat "$source" > "$tmp"
        fi
        chmod 0600 "$tmp"
        mv "$tmp" "$target"
        echo "已创建：$target"
    fi
    [[ -f "$target" && ! -L "$target" ]] || die "配置必须是普通文件：$target"
    [[ "$(stat -f '%Lp' "$target")" == 600 ]] || die "配置文件权限必须为 0600：$target"
    [[ "$(stat -f '%u' "$target")" == "$(id -u)" ]] || die "配置必须归当前用户所有：$target"
    validate_env "$target"
    # 仅补齐缺失键，绝不覆盖用户已有配置值。
    local line key
    while IFS= read -r line || [[ -n "$line" ]]; do
        case "$line" in ''|'#'*) continue ;; esac
        [[ "$line" == *=* ]] || continue
        key="${line%%=*}"
        [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
        if ! grep -Eq "^[[:space:]]*${key}[[:space:]]*=" "$target"; then
            if [[ "$key" == SOFTWARE_ROOT ]]; then line="SOFTWARE_ROOT=$SOFTWARE_ROOT"; fi
            printf '%s\n' "$line" >> "$target"
            printf '已补充配置项：%s\n' "$key"
        fi
    done < "$source"
}

ensure_env() {
    ensure_root_writable
    [[ ! -L "$ENV_DIR" ]] || die "统一配置目录不能是符号链接"
    mkdir -p "$ENV_DIR"
    create_env_file "$ROOT_DIR/.env.example" "$ENV_FILE"
    create_env_file "$ROOT_DIR/.secrets.example" "$SECRETS_FILE"
    # env 命令本身也会同步受控版本；直接调用 macos/agent-install.sh 无需另做拷贝。
    [[ -f "$ROOT_DIR/lib/versions.env" && ! -L "$ROOT_DIR/lib/versions.env" && ! -L "$ENV_DIR/lib/versions.env" ]] ||
        die "仓库版本文件缺失或目标不安全"
    mkdir -p "$ENV_DIR/lib"
    rsync -a "$ROOT_DIR/lib/" "$ENV_DIR/lib/"
    rsync -a "$ROOT_DIR/lib/versions.env" "$ENV_DIR/lib/versions.env"
    local configured
    configured="$(awk -F= '$1 == "SOFTWARE_ROOT" {print substr($0, index($0,"=")+1)}' "$ENV_FILE")"
    configured="${configured#\"}"; configured="${configured%\"}"
    [[ "$configured" == "$SOFTWARE_ROOT" ]] ||
        die "配置中的 SOFTWARE_ROOT=$configured 与实际 $SOFTWARE_ROOT 不一致，请先人工迁移整个软件目录"
}

task_exists() {
    [[ "$1" =~ ^[a-z0-9][a-z0-9-]*$ && -f "$ROOT_DIR/$1/deploy/install.sh" ]]
}

list_tasks() {
    local installer task available
    printf '%-28s %s\n' '应用' 'macOS 支持'
    printf '%-28s %s\n' maestro 'Homebrew 原生 CLI 安装/更新/卸载'
    for installer in "$ROOT_DIR"/*/deploy/install.sh; do
        [[ -f "$installer" ]] || continue
        task="$(basename "$(dirname "$(dirname "$installer")")")"
        case "$task" in
            autoglm-gui|easynettopo|portainer) available="安装/更新/卸载/同步" ;;
            easyhostagent) available="原生 LaunchAgent 安装/更新/卸载/身份/配对" ;;
            *) available="仅同步；原生或 Docker 安装尚未适配" ;;
        esac
        printf '%-28s %s\n' "$task" "$available"
    done
}

maestro_lifecycle() {
    local action="$1" formula="mobile-dev-inc/tap/maestro" installed prefix jdk_prefix adb_bin
    case "$action" in
        install|update|uninstall) ;;
        *) die "Maestro 仅支持 install/update/uninstall" ;;
    esac
    command -v brew >/dev/null 2>&1 || die "Maestro 需要 Homebrew，请先安装 brew 并加入 PATH"
    installed="$(brew list --formula --full-name)"

    if [[ "$action" == uninstall ]]; then
        if grep -Fxq "$formula" <<< "$installed"; then
            HOMEBREW_NO_AUTOREMOVE=1 brew uninstall --formula "$formula"
        fi
        echo "Maestro 官方 Homebrew 包已卸载或未安装，保留 ADB、Java 和用户流程。"
        return
    fi

    # 使用完整配方名，避免接管其他 tap 中的同名工具。
    if grep -Fxq "$formula" <<< "$installed"; then
        if [[ "$action" == update ]]; then
            HOMEBREW_NO_INSTALL_CLEANUP=1 brew upgrade --formula "$formula"
        fi
    else
        if grep -Eq '(^|/)maestro$' <<< "$installed"; then
            die "Homebrew 已安装其他来源的同名 maestro，请先核对安装来源"
        fi
        HOMEBREW_NO_INSTALL_CLEANUP=1 brew install --formula "$formula"
    fi

    prefix="$(brew --prefix)"
    # Android SDK 已提供 adb 时沿用原安装。补装失败后可从同一入口重试。
    adb_bin="$(command -v adb)" || adb_bin="$prefix/bin/adb"
    if [[ ! -x "$adb_bin" ]]; then
        HOMEBREW_NO_INSTALL_CLEANUP=1 brew install --cask android-platform-tools
        adb_bin="$prefix/bin/adb"
    fi
    "$adb_bin" version
    jdk_prefix="$(brew --prefix openjdk)"
    JAVA_HOME="$jdk_prefix/libexec/openjdk.jdk/Contents/Home" "$prefix/bin/maestro" --version
    printf 'Maestro 已就绪。当前终端可运行：export JAVA_HOME=%q\n' "$jdk_prefix/libexec/openjdk.jdk/Contents/Home"
}

sync_task() {
    local task="$1" src dst
    src="$ROOT_DIR/$task"
    dst="$SOFTWARE_ROOT/$task"
    task_exists "$task" || die "不存在应用：$task"
    ensure_env
    [[ ! -L "$dst" ]] || die "拒绝覆盖符号链接应用目录：$dst"
    mkdir -p "$dst" "$ENV_DIR/lib"
    command -v rsync >/dev/null 2>&1 || die "需要系统 rsync"
    # 不清空目标目录，不覆盖业务数据、凭据或用户配置。
    rsync -a \
        --exclude '/.git/' \
        --exclude '/data/' --exclude '/state/' --exclude '/workspace/' \
        --exclude '/backup/' --exclude '/ssh/' --exclude '/config/' \
        --exclude '/deploy/.env' --exclude '/deploy/.secrets' \
        "$src/" "$dst/"
    rsync -a "$ROOT_DIR/lib/" "$ENV_DIR/lib/"
    [[ -f "$ROOT_DIR/lib/versions.env" && ! -L "$ROOT_DIR/lib/versions.env" && ! -L "$ENV_DIR/lib/versions.env" ]] ||
        die "仓库版本文件缺失或目标不是普通文件"
    rsync -a "$ROOT_DIR/lib/versions.env" "$ENV_DIR/lib/versions.env"
    [[ -f "$ENV_DIR/lib/versions.sh" ]] || die "版本读取模块未同步"

    echo "已同步应用代码：${dst}（保留运行数据及配置）"
}

action="${2:-install}"
if [[ "${1:-}" == maestro ]]; then
    [[ "$#" -le 2 ]] || die "参数过多"
    maestro_lifecycle "$action"
    exit
fi

umask 077
SOFTWARE_ROOT="${SOFTWARE_ROOT:-/opt/software}"
[[ "$SOFTWARE_ROOT" =~ ^/[A-Za-z0-9._/-]+$ ]] || die "SOFTWARE_ROOT 必须是无空格的安全绝对路径"
case "$SOFTWARE_ROOT" in */../*|*/./*|*//*|*/..|*/.) die "SOFTWARE_ROOT 包含非规范化路径" ;; esac
[[ "$SOFTWARE_ROOT" != / ]] || die "不能将软件根目录设为 /"
[[ ! -L "$SOFTWARE_ROOT" ]] || die "SOFTWARE_ROOT 不能是符号链接"
ENV_DIR="$SOFTWARE_ROOT/deploy"
ENV_FILE="$ENV_DIR/.env"
SECRETS_FILE="$ENV_DIR/.secrets"

case "${1:-}" in
    ''|-h|--help|help) usage ;;
    list)
        [[ "$#" -eq 1 ]] || die "list 不接受额外参数"
        list_tasks ;;
    env)
        [[ "$#" -eq 1 ]] || die "env 不接受额外参数"
        ensure_env ;;
    *)
        [[ "$#" -le 2 ]] || die "参数过多"
        task="$1"
        task_exists "$task" || die "未知应用：$task"
        if [[ "$task" == easyhostagent ]]; then
            case "$action" in
                install|update|force-update|uninstall)
                    ensure_env
                    command -v lockf >/dev/null 2>&1 || die "系统缺少 lockf，无法安全执行 Agent 更新"
                    [[ ! -L "$ENV_DIR/state" ]] || die "deploy/state 目录不能是符号链接"
                    mkdir -p "$ENV_DIR/state"
                    agent_lock="$ENV_DIR/state/easyhostagent.macos-update.lock"
                    agent_log="$ENV_DIR/state/easyhostagent-macos-lifecycle.log"
                    [[ ! -L "$agent_lock" && ! -L "$agent_log" ]] || die "Agent 更新锁或生命周期日志不能是符号链接"
                    touch "$agent_log"
                    chmod 0600 "$agent_log"
                    # 锁覆盖代码同步、二进制替换和 launchd 重启，避免多个 deploy 入口交错执行。
                    if lockf -k -t 0 "$agent_lock" /bin/bash -c '
                        set -euo pipefail
                        root="$1"
                        software_root="$2"
                        action="$3"
                        if [[ "$action" != uninstall ]]; then
                            /bin/bash "$root/deploy.sh" easyhostagent sync
                        fi
                        EASYHOSTAGENT_UPDATE_LOCK_HELD=1 /bin/bash "$root/macos/agent-install.sh" "$action" "$software_root"
                    ' easyhostagent-update "$ROOT_DIR" "$SOFTWARE_ROOT" "$action"; then
                        :
                    else
                        lock_status=$?
                        printf "[%s] [pid=%s] [stage=获取更新锁] ERROR：Agent 更新锁被占用或 lockf 失败，exit=%s，action=%s\n" \
                            "$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')" "$" "$lock_status" "$action" | tee -a "$agent_log" >&2
                        die "EasyHostAgent 正在安装/更新/卸载，或更新锁不可用；详细日志：$agent_log"
                    fi
                    exit ;;
                status|pairing|identity)
                    ensure_env
                    exec /bin/bash "$ROOT_DIR/macos/agent-install.sh" "$action" "$SOFTWARE_ROOT" ;;
                sync) sync_task "$task"; exit ;;
                *) die "EasyHostAgent macOS 仅支持 install/update/force-update/uninstall/status/pairing/identity/sync" ;;
            esac
        fi
        case "$action" in
            sync)
                sync_task "$task"
                if [[ "$task" == autoglm-gui ]]; then
                    /bin/bash -c 'source "$1"; deploy_load_app_config "$2" autoglm-gui' \
                        deploy-config "$ENV_DIR/lib/app-config.sh" "$SOFTWARE_ROOT"
                fi ;;
            install|update|uninstall)
                case "$task" in
                    autoglm-gui|easynettopo|portainer) ;;
                    *) die "$task 暂未适配 macOS 安装，请勿直接运行它的 Linux/systemd 安装脚本（可使用 sync）" ;;
                esac
                ensure_env
                if [[ "$action" != uninstall ]]; then sync_task "$task"; fi
                command -v docker >/dev/null 2>&1 || die "未找到 Docker CLI，请先启动 Docker Desktop"
                docker info >/dev/null 2>&1 || die "Docker Desktop Engine 不可用，请先启动 Docker Desktop"
                docker compose version >/dev/null 2>&1 || die "需要 Docker Compose v2"
                command -v lockf >/dev/null 2>&1 || die "系统缺少 lockf，无法安全执行并发部署"
                mkdir -p "$ENV_DIR/state"
                # macOS 自带 lockf：锁文件保留，确保并发部署不会互相覆盖。
                if [[ "$task" == autoglm-gui ]]; then
                    lockf -k -t 0 "$ENV_DIR/state/$task.macos.lock" /bin/bash \
                        "$SOFTWARE_ROOT/$task/deploy/$action.sh"
                    exit
                fi
                lockf -k -t 0 "$ENV_DIR/state/$task.macos.lock" /bin/bash \
                    "$ROOT_DIR/macos/compose-install.sh" "$task" "$action" "$SOFTWARE_ROOT" ;;
            *) die "不支持操作：$action" ;;
        esac ;;
esac
