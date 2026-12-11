#!/usr/bin/env bash
set -Eeuo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../lib" && pwd)/docker-port-mapping.sh"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
output="$work/extra.yaml"
deploy_render_port_mapping app 127.0.0.1 '3000,8000-8010' 100 '3080,7024' "$output"
grep -Fx '      - "127.0.0.1:3000:3000/tcp"' "$output"
grep -Fx '      - "127.0.0.1:8000-8010:8000-8010/tcp"' "$output"
cp "$output" "$work/before"
for value in '0' '65536' '4000-3999' '3000-3100' '3000-3010,3005' '7024' '3080' '3000,' '3000,,3001' '01' '$(touch evil)' '3000:4000'; do
    if deploy_render_port_mapping app 127.0.0.1 "$value" 100 '3080,7024' "$output" 2>/dev/null; then
        printf '错误接受：%s\n' "$value" >&2; exit 1
    fi
    cmp "$output" "$work/before"
done
deploy_render_port_mapping app 127.0.0.1 '' 100 '3080,7024' "$output"
cmp "$output" "$work/before"
deploy_render_port_mapping app 0.0.0.0 '18000-18099' 100 '3080,7024' "$output"
grep -Fx '      - "0.0.0.0:18000-18099:18000-18099/tcp"' "$output"
ln -s "$output" "$work/link"
if deploy_render_port_mapping app 127.0.0.1 3000 100 '' "$work/link" 2>/dev/null; then exit 1; fi
if deploy_render_port_mapping app 256.0.0.1 3000 100 '' "$output" 2>/dev/null; then exit 1; fi
docker() { printf '%s\n' "$*"; }
[[ "$(deploy_compose_with_ports app base.yaml '' up -d)" == 'compose -p app -f base.yaml up -d' ]]
[[ "$(deploy_compose_with_ports app base.yaml extra.yaml up -d)" == 'compose -p app -f base.yaml -f extra.yaml up -d' ]]
printf '端口映射公共模块测试通过\n'

# 任意未注册应用只依靠源声明和通用配置值生成覆盖文件。
appdir="$work/other-app"
mkdir -p "$appdir/deploy" "$appdir/config"
cat > "$appdir/deploy/docker-port-mapping.env" <<'DEFINITION'
PORT_MAPPING_SERVICE=other-api
PORT_MAPPING_CONFIG_KEY=OTHER_EXTRA_PORTS
PORT_MAPPING_BIND_ADDRESS_KEY=OTHER_BIND
PORT_MAPPING_RESERVED_PORTS=8080
PORT_MAPPING_RESERVED_KEYS=OTHER_WEB_PORT
DEFINITION
printf 'OTHER_EXTRA_PORTS=""\n' > "$appdir/deploy/config.env.example"
OTHER_EXTRA_PORTS='20000-20002,20004'
OTHER_BIND=127.0.0.1 OTHER_WEB_PORT=9090
deploy_prepare_port_mapping "$appdir"
[[ "$DEPLOY_PORT_MAPPING_OVERRIDE" == "$appdir/config/docker-compose.easy.yaml" ]]
grep -Fx '  other-api:' "$DEPLOY_PORT_MAPPING_OVERRIDE"
grep -Fx '      - "127.0.0.1:20000-20002:20000-20002/tcp"' "$DEPLOY_PORT_MAPPING_OVERRIDE"
OTHER_EXTRA_PORTS=9090
if deploy_prepare_port_mapping "$appdir" 2>/dev/null; then exit 1; fi
OTHER_EXTRA_PORTS=''
deploy_prepare_port_mapping "$appdir"
[[ -z "$DEPLOY_PORT_MAPPING_OVERRIDE" ]]
OTHER_EXTRA_PORTS=20000
: > "$appdir/deploy/config.env.example"
deploy_prepare_port_mapping "$appdir"
[[ -z "$DEPLOY_PORT_MAPPING_OVERRIDE" ]]
printf '源声明驱动能力回归通过\n'

[[ "$(deploy_compose_optional_ports base.yaml '' --env-file config.env up -d)" == 'compose --env-file config.env up -d' ]]
[[ "$(deploy_compose_optional_ports base.yaml extra.yaml --env-file config.env up -d)" == 'compose -f base.yaml -f extra.yaml --env-file config.env up -d' ]]
[[ "$(deploy_compose_optional_ports base.yaml extra.yaml --project-directory /app -f base.yaml up -d)" == 'compose --project-directory /app -f base.yaml -f extra.yaml up -d' ]]

# 本地镜像引用必须仍指向已安装容器的 ID，不能因为镜像源或 tag 变化而换版本。
image_id="sha256:$(printf '%064d' 1)"
# 用固定标签单独验证公共镜像选择器。
docker() {
    case "$*" in
        'inspect -f '*'.Config.Labels'*)
            printf '%s\n' '/unused' | sed 's@/unused@demo|api|/app/deploy|/app/deploy/docker-compose.yaml@' ;;
        'inspect -f {{.Image}} owned') printf '%s\n' "$image_id" ;;
        'inspect -f {{.Config.Image}} owned') printf '%s\n' 'example/image:installed' ;;
        'image inspect -f {{.Id}} example/image:installed') printf '%s\n' "$current_id" ;;
        *) return 1 ;;
    esac
}
current_id="$image_id"
[[ "$(deploy_existing_service_image /app demo api owned)" == example/image:installed ]]
current_id="sha256:$(printf '%064d' 2)"
if deploy_existing_service_image /app demo api owned 2>/dev/null; then exit 1; fi
