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
