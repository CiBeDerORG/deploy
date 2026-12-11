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
