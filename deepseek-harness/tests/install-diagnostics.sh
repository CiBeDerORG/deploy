#!/usr/bin/env bash
set -Eeuo pipefail
repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
cp "$repo/deepseek-harness/deploy/install.sh" "$tmp/install.sh"
cat > "$tmp/common.sh" <<'STUB'
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DSH_PUBLIC_AUTHORITY=127.0.0.1:3080
fail() { printf 'DSH 错误：%s\n' "$*" >&2; exit 1; }
check() { [[ "$FAIL_STAGE" != "$1" ]]; }
prepare_runtime() { check runtime; }
check_owner() { check owner; }
prepare_directories() { check dirs; }
verify_directory_permissions() { check permissions; }
resolve_dsh_versions() {
  check versions || return 1
  [[ "$DSH_VERSION" != latest ]] || DSH_VERSION=0.3.0-rc.2
  [[ "$DSH_AUTH_VERSION" != latest ]] || DSH_AUTH_VERSION=0.4.0
}
compose() {
  if [[ "$1" == build ]]; then
    [[ "$*" == 'build --pull deepseek-harness' ]] || return 1
    [[ "$DSH_VERSION" != latest && "$DSH_AUTH_VERSION" != latest ]] || return 1
  fi
  check "$1"
}
docker() { return 1; }
STUB
cat > "$tmp/get-install-result.sh" <<'STUB'
#!/usr/bin/env bash
[[ "$FAIL_STAGE" != result ]] || exit 1
printf 'secret-value-must-not-appear\n'
STUB
for versions in latest:latest latest:0.3.7 0.2.2-rc.1:latest 0.2.2-rc.1:0.3.7; do
export DSH_VERSION="${versions%:*}" DSH_AUTH_VERSION="${versions#*:}"
for item in 'runtime:加载运行配置' 'owner:核验现有容器' 'dirs:准备工作目录' 'versions:解析 DSH 与认证插件版本' 'config:校验 Docker Compose' 'build:构建 Docker 镜像' 'permissions:检查容器数据' 'up:启动容器' 'result:读取认证初始化结果'; do
  if output="$(FAIL_STAGE="${item%%:*}" bash "$tmp/install.sh" 2>&1)"; then
    echo '错误：失败脚本被当作成功' >&2; exit 1
  fi
  [[ "$output" == *"DSH 安装失败：${item#*:}"* ]] || { printf '%s\n' "$output" >&2; exit 1; }
  [[ "$output" != *secret-value-must-not-appear* ]]
done
output="$(FAIL_STAGE=none bash "$tmp/install.sh" 2>&1)"
[[ "$output" != *'DSH 安装失败'* && "$output" != *secret-value-must-not-appear* ]]
done
echo '固定版本与 latest 安装阶段安全诊断及构建缓存策略回归通过'
