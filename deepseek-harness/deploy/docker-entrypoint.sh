#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
mkdir -p "$HOME" || { echo 'DSH 数据目录初始化失败' >&2; exit 1; }
export DSH_INTERNAL_IP
DSH_INTERNAL_IP="$(node -e 'console.log(Object.values(require("os").networkInterfaces()).flat().find(x=>x.family==="IPv4"&&!x.internal)?.address||"")')"
[[ -n "$DSH_INTERNAL_IP" && -n "${DSH_PUBLIC_AUTHORITY:-}" ]] || { echo 'DSH 网络配置无效' >&2; exit 1; }
# 上游日志可能包含初始化令牌、launch token 或模型凭据，不持久化、不转发到 Docker 日志。
dsh_pid='' gateway_pid=''
cleanup() {
  [[ -z "$gateway_pid" ]] || kill "$gateway_pid" 2>/dev/null || true
  [[ -z "$dsh_pid" ]] || kill "$dsh_pid" 2>/dev/null || true
  wait || true
}
trap cleanup EXIT
trap 'exit 143' TERM INT
plugin="$DSH_HOME/profiles/web/node_modules/dsh-webui-auth/package.json"
installed="$(node -e 'try { console.log(require(process.argv[1]).version) } catch {}' "$plugin")"
# 构建时解析滚动标签为确切版本；重启不会自动漂移或重复安装。
auth_version="$(cat /opt/dsh/auth-version)"
[[ "$auth_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || { echo '认证插件版本无效' >&2; exit 1; }
if [[ "$installed" != "$auth_version" ]]; then
  dsh plugin --profile web add "dsh-webui-auth@$auth_version" >/dev/null 2>&1 || { echo '认证插件安装失败，请检查网络、版本与数据目录权限' >&2; exit 1; }
fi
cd /workspace
# 多个实际访问 IP 均加入 DSH 原生 Host/Origin 信任栅栏，保留浏览器实际 authority。
IFS=, read -r -a authorities <<< "${DSH_TRUSTED_AUTHORITIES:-$DSH_PUBLIC_AUTHORITY}"
dsh_args=(web --no-open --host "$DSH_INTERNAL_IP" --port 3081 --public-url "http://$DSH_PUBLIC_AUTHORITY/")
for authority in "${authorities[@]}"; do
  [[ -n "$authority" ]] || { echo 'DSH 受信任访问地址无效' >&2; exit 1; }
  dsh_args+=(--trusted-host "$authority")
done
dsh "${dsh_args[@]}" >/dev/null 2>&1 &
dsh_pid=$!
node /opt/dsh/auth-gateway.mjs &
gateway_pid=$!
# 任一进程退出均停止容器；Compose 负责重启。
wait -n "$dsh_pid" "$gateway_pid" || true
echo 'DSH 服务进程异常退出' >&2
exit 1
