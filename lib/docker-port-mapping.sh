#!/usr/bin/env bash
# 将用户输入的逗号分隔端口范围转换为额外 Compose 配置；不执行配置内容。
deploy_port_mapping_error() { printf '端口映射配置错误：%s\n' "$*" >&2; return 1; }

deploy_render_port_mapping() (
    local service="$1" bind="$2" ranges="$3" maximum="$4" reserved="$5" output="$6"
    local a b c d octet token start end port count=0 seen='|' temporary
    local -a entries
    entries=()
    [[ "$service" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || { deploy_port_mapping_error '服务名称无效'; return 1; }
    [[ "$bind" =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || { deploy_port_mapping_error '绑定地址必须为 IPv4'; return 1; }
    IFS=. read -r a b c d <<< "$bind"
    for octet in "$a" "$b" "$c" "$d"; do
        [[ "$octet" =~ ^(0|[1-9][0-9]{0,2})$ ]] && (( 10#$octet <= 255 )) || { deploy_port_mapping_error '绑定地址无效'; return 1; }
    done
    [[ "$maximum" =~ ^[1-9][0-9]{0,2}$ ]] && (( maximum <= 100 )) || { deploy_port_mapping_error '数量限制无效'; return 1; }
    [[ -n "$ranges" ]] || return 0
    [[ "$ranges" =~ ^[1-9][0-9]{0,4}(-[1-9][0-9]{0,4})?(,[1-9][0-9]{0,4}(-[1-9][0-9]{0,4})?)*$ && ${#ranges} -le 1200 ]] || { deploy_port_mapping_error '请使用 3000,8000-8010 格式'; return 1; }
    IFS=, read -r -a entries <<< "$ranges"
    for token in "${entries[@]}"; do
        start="${token%-*}"; end="${token##*-}"
        (( start <= end && end <= 65535 && count + end - start + 1 <= maximum )) || { deploy_port_mapping_error '范围倒置、超出端口上限或数量限制'; return 1; }
        for ((port=start; port<=end; port++)); do
            [[ "$seen" != *"|$port|"* && ",$reserved," != *",$port,"* ]] || { deploy_port_mapping_error "端口 $port 重复或与应用保留端口冲突"; return 1; }
            seen="$seen$port|"
        done
        count=$((count + end - start + 1))
    done
    [[ -d "$(dirname -- "$output")" && ! -L "$(dirname -- "$output")" && ! -L "$output" ]] || { deploy_port_mapping_error '覆盖文件路径不安全'; return 1; }
    [[ ! -e "$output" || -f "$output" ]] || { deploy_port_mapping_error '覆盖文件不是普通文件'; return 1; }
    temporary="$(mktemp "${output}.tmp.XXXXXXXX")" || return 1
    trap 'rm -f -- "$temporary"' EXIT
    {
        printf 'services:\n  %s:\n    ports:\n' "$service"
        for token in "${entries[@]}"; do
            printf '      - "%s:%s:%s/tcp"\n' "$bind" "$token" "$token"
        done
    } > "$temporary" && chmod 0600 "$temporary" && mv -f -- "$temporary" "$output"
)

# 只读取应用源提供的固定声明文件；不 source、不 eval，也不接受用户覆盖声明。
# 普通配置值已由 deploy_load_app_config 加载，最终 Compose 路径仅来自应用私有目录。
deploy_prepare_port_mapping() {
    local app_dir="$1" definition="$1/deploy/docker-port-mapping.env"
    local line key value seen='|' service='' config_key='' bind_key='' reserved='' reserved_keys='' port
    local -a keys
    DEPLOY_PORT_MAPPING_OVERRIDE=""
    DEPLOY_PORT_MAPPING_SERVICE=""
    [[ ! -L "$definition" ]] || { deploy_port_mapping_error '能力声明不能是符号链接'; return 1; }
    [[ -e "$definition" ]] || return 0
    [[ -f "$definition" ]] || { deploy_port_mapping_error '能力声明必须为普通文件'; return 1; }
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="${line%$'\r'}"
        case "$line" in ''|\#*) continue ;; esac
        [[ "$line" == *=* ]] || { deploy_port_mapping_error '能力声明格式无效'; return 1; }
        key="${line%%=*}"; value="${line#*=}"
        [[ "$seen" != *"|$key|"* ]] || { deploy_port_mapping_error '能力声明键重复'; return 1; }
        case "$key" in
            PORT_MAPPING_SERVICE) service="$value" ;;
            PORT_MAPPING_CONFIG_KEY) config_key="$value" ;;
            PORT_MAPPING_BIND_ADDRESS_KEY) bind_key="$value" ;;
            PORT_MAPPING_RESERVED_PORTS) reserved="$value" ;;
            PORT_MAPPING_RESERVED_KEYS) reserved_keys="$value" ;;
            *) deploy_port_mapping_error '能力声明含未知键'; return 1 ;;
        esac
        seen="$seen$key|"
    done < "$definition"
    for key in PORT_MAPPING_SERVICE PORT_MAPPING_CONFIG_KEY PORT_MAPPING_BIND_ADDRESS_KEY PORT_MAPPING_RESERVED_PORTS PORT_MAPPING_RESERVED_KEYS; do
        [[ "$seen" == *"|$key|"* ]] || { deploy_port_mapping_error '能力声明缺少必需键'; return 1; }
    done
    [[ "$service" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ && "$config_key" =~ ^[A-Z][A-Z0-9_]*$ && "$bind_key" =~ ^[A-Z][A-Z0-9_]*$ ]] || { deploy_port_mapping_error '能力服务或配置键无效'; return 1; }
    [[ -z "$reserved" || "$reserved" =~ ^[1-9][0-9]{0,4}(,[1-9][0-9]{0,4})*$ ]] || { deploy_port_mapping_error '保留端口声明无效'; return 1; }
    [[ -z "$reserved_keys" || "$reserved_keys" =~ ^[A-Z][A-Z0-9_]*(,[A-Z][A-Z0-9_]*)*$ ]] || { deploy_port_mapping_error '保留端口键声明无效'; return 1; }
    # 如果更新后的模板已移除能力字段，不使用上一个包留下的声明或旧用户值。
    [[ -f "$app_dir/deploy/config.env.example" && ! -L "$app_dir/deploy/config.env.example" ]] || { deploy_port_mapping_error '应用默认配置模板缺失'; return 1; }
    grep -q "^$config_key=" "$app_dir/deploy/config.env.example" || return 0
    DEPLOY_PORT_MAPPING_SERVICE="$service"
    [[ -n "${!config_key:-}" ]] || return 0
    if [[ -n "$reserved_keys" ]]; then
        IFS=, read -r -a keys <<< "$reserved_keys"
        for key in "${keys[@]}"; do
            port="${!key:-}"
            [[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && (( port <= 65535 )) || { deploy_port_mapping_error "保留端口 $key 无效"; return 1; }
            reserved="${reserved:+$reserved,}$port"
        done
    fi
    deploy_render_port_mapping "$service" "${!bind_key:-}" "${!config_key}" 100 "$reserved" "$app_dir/config/docker-compose.easy.yaml" || return 1
    DEPLOY_PORT_MAPPING_OVERRIDE="$app_dir/config/docker-compose.easy.yaml"
}

# 所有生命周期命令使用一致的 Compose 文件顺序，空配置时不读取旧覆盖文件。
deploy_compose_with_ports() {
    local project="$1" base="$2" override="$3"
    shift 3
    if [[ -n "$override" ]]; then
        docker compose -p "$project" -f "$base" -f "$override" "$@"
    else
        docker compose -p "$project" -f "$base" "$@"
    fi
}

# 未启用时保留原 Compose 命令；启用时附加固定覆盖文件。
deploy_compose_optional_ports() {
    local base="$1" override="$2"
    shift 2
    if [[ -z "$override" ]]; then
        docker compose "$@"
        return
    fi
    local -a args
    local found=0
    args=()
    while (( $# )); do
        if [[ "$1" == -f && "${2:-}" == "$base" ]]; then
            args+=(-f "$base" -f "$override")
            found=1
            shift 2
        else
            args+=("$1")
            shift
        fi
    done
    if (( found )); then
        docker compose "${args[@]}"
    else
        docker compose -f "$base" -f "$override" "${args[@]}"
    fi
}

# 返回当前运行容器使用的镜像引用。即使标签已被别的更新覆盖，也拒绝隐式换镜像。
# 验证项目、服务、部署路径、固定 Compose 文件及实际镜像 ID；不拉取、不构建。
deploy_existing_service_image() {
    local app_dir="$1" project="$2" service="$3" container="$4"
    local expected="$1/deploy/docker-compose.yaml" actual id ref current
    actual="$(docker inspect -f '{{ index .Config.Labels "com.docker.compose.project" }}|{{ index .Config.Labels "com.docker.compose.service" }}|{{ index .Config.Labels "com.docker.compose.project.working_dir" }}|{{ index .Config.Labels "com.docker.compose.project.config_files" }}' "$container")" || return 1
    [[ "$actual" == "$project|$service|$app_dir/deploy|$expected" ||
       "$actual" == "$project|$service|$app_dir/deploy|$expected,$app_dir/config/docker-compose.easy.yaml" ]] || { deploy_port_mapping_error '容器归属不匹配'; return 1; }
    id="$(docker inspect -f '{{.Image}}' "$container")" || return 1
    ref="$(docker inspect -f '{{.Config.Image}}' "$container")" || return 1
    [[ "$id" =~ ^sha256:[0-9a-f]{64}$ && "$ref" =~ ^[a-zA-Z0-9][a-zA-Z0-9._:/@+-]*$ ]] || { deploy_port_mapping_error '已安装镜像标识无效'; return 1; }
    current="$(docker image inspect -f '{{.Id}}' "$ref")" || return 1
    [[ "$id" == "$current" ]] || { deploy_port_mapping_error '本地镜像标签已变化，请先完成正常更新'; return 1; }
    printf '%s\n' "$ref"
}
