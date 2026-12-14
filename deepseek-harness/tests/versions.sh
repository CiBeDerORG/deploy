#!/usr/bin/env bash
set -Eeuo pipefail
repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$repo/deepseek-harness/deploy/common.sh"
diff -u <(grep -E '^DSH_(BASE_IMAGE|LOCAL_IMAGE|VERSION|AUTH_VERSION)=' "$repo/lib/versions.env") <(grep -vE '^(#|$)' "$HERE/versions.env")
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
original="$HERE/versions.env"
# 模拟旧共享读取器及配置覆盖：应用版本只能来自当前包。
mkdir -p "$tmp/deploy/lib" "$tmp/app/deploy"
printf '%s\n' 'deploy_load_versions() { return 0; }' > "$tmp/deploy/lib/versions.sh"
SOFTWARE_ROOT="$tmp"
HERE="$tmp/app/deploy"
cp "$original" "$HERE/versions.env"
export DSH_BASE_IMAGE=stale DSH_VERSION=old
load_dsh_versions
[[ "$DSH_BASE_IMAGE" == "$(sed -n 's/^DSH_BASE_IMAGE=//p' "$original")" ]]
[[ "$DSH_VERSION" == "$(sed -n 's/^DSH_VERSION=//p' "$original")" ]]
for bad in 'DSH_VERSION=duplicate' 'UNEXPECTED_FIELD=value' 'DSH_VERSION=$(touch /tmp/dsh-version-test)'; do
  cp "$original" "$HERE/versions.env"
  printf '%s\n' "$bad" >> "$HERE/versions.env"
  if (load_dsh_versions) >/dev/null 2>&1; then echo '非法版本字段被接受' >&2; exit 1; fi
done
grep -v '^DSH_BASE_IMAGE=' "$original" > "$HERE/versions.env"
if (load_dsh_versions) >/dev/null 2>&1; then echo '缺失版本字段被接受' >&2; exit 1; fi
echo 'DSH 应用包版本快照与中央版本清单一致，旧共享版本库兼容测试通过'

# latest 每次查询，固定版本不访问网络；异常结果不能静默回退旧版本。
calls="$tmp/npm-calls"
docker() {
  printf '%s\n' "$*" >> "$calls"
  [[ "$1 $2 $3 $4 $5 $6 $7 $8" == 'run --rm --pull missing --entrypoint npm node:24-bookworm-slim view' ]] || return 1
  case "$9" in
    @deepseek-ai/dsh@latest) printf '%s\n' 0.3.0-rc.2 ;;
    dsh-webui-auth@latest) printf '%s\n' 0.4.0 ;;
    *) return 1 ;;
  esac
}
DSH_BASE_IMAGE=node:24-bookworm-slim
for versions in latest:latest latest:0.3.7 0.2.2-rc.1:latest 0.2.2-rc.1:0.3.7; do
  : > "$calls"
  DSH_VERSION="${versions%:*}" DSH_AUTH_VERSION="${versions#*:}"
  expected_dsh="$DSH_VERSION" expected_auth="$DSH_AUTH_VERSION" count=0
  if [[ "$expected_dsh" == latest ]]; then expected_dsh=0.3.0-rc.2; count=$((count+1)); fi
  if [[ "$expected_auth" == latest ]]; then expected_auth=0.4.0; count=$((count+1)); fi
  resolve_dsh_versions
  [[ "$DSH_VERSION" == "$expected_dsh" && "$DSH_AUTH_VERSION" == "$expected_auth" ]]
  [[ "$(wc -l < "$calls")" -eq "$count" ]]
done
docker() { printf '%s\n' 0.4.0 0.5.0; }
if (DSH_VERSION=latest; DSH_AUTH_VERSION=latest; resolve_dsh_versions) >/dev/null 2>&1; then
  echo '多版本解析结果被错误接受' >&2; exit 1
fi
docker() { return 1; }
if (DSH_VERSION=latest; DSH_AUTH_VERSION=latest; resolve_dsh_versions) >/dev/null 2>&1; then
  echo 'npm 查询失败被错误接受' >&2; exit 1
fi
# 防止基础依赖重新引用应用参数，或重新在构建内部解析滚动版本。
dockerfile="$repo/deepseek-harness/deploy/Dockerfile"
apt_line="$(grep -n '^RUN apt-get' "$dockerfile" | cut -d: -f1)"
dsh_arg="$(grep -n '^ARG DSH_VERSION$' "$dockerfile" | cut -d: -f1)"
dsh_install="$(grep -n 'npm install --global' "$dockerfile" | cut -d: -f1)"
auth_arg="$(grep -n '^ARG DSH_AUTH_VERSION$' "$dockerfile" | cut -d: -f1)"
[[ "$apt_line" -lt "$dsh_arg" && "$dsh_arg" -lt "$dsh_install" && "$dsh_install" -lt "$auth_arg" ]]
! grep -q 'npm view' "$dockerfile"
echo '滚动版本解析和 Docker 缓存分层回归通过'
