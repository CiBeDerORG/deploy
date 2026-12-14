#!/usr/bin/env bash
set -Eeuo pipefail
# 固定阶段标签不含配置、命令参数、凭据或上游日志；确保每个非零退出都有安全诊断。
stage='读取安装脚本'
report_failure() {
  local rc=$?
  if (( rc != 0 )); then
    printf 'DSH 安装失败：%s（退出码 %d）\n' "$stage" "$rc" >&2
  fi
}
trap report_failure EXIT
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.sh"
stage='加载运行配置与 Docker 环境'
prepare_runtime
stage='核验现有容器归属'
check_owner
stage='准备工作目录和持久化目录'
prepare_directories
stage='校验 Docker Compose 配置'
compose config --quiet
stage='构建 Docker 镜像（检查镜像仓库、APT、npm 网络与磁盘空间）'
# npm 滚动标签必须重新解析，避免 Docker 复用旧版本安装层。
if [[ "$DSH_VERSION" == latest || "$DSH_AUTH_VERSION" == latest ]]; then
  compose build --pull --no-cache deepseek-harness
else
  compose build --pull deepseek-harness
fi
stage='检查容器数据和工作目录读写权限'
verify_directory_permissions
stage='启动容器与等待健康检查'
# 失败时关闭对外入口，保留数据与容器诊断信息；不输出上游含令牌日志。
if ! compose up -d --no-build --wait --wait-timeout 240 deepseek-harness; then
  # 只输出固定分类，不把 Docker 日志、环境变量或初始化凭据转发到任务历史。
  if docker container inspect deepseek-harness >/dev/null 2>&1; then
    if docker logs --tail 40 deepseek-harness 2>&1 | grep -Fx '认证插件安装失败，请检查网络、版本与数据目录权限' >/dev/null; then
      stage='安装认证插件（检查 npm 网络、版本及数据目录权限）'
    elif docker logs --tail 40 deepseek-harness 2>&1 | grep -Fx 'DSH 数据目录初始化失败' >/dev/null; then
      stage='初始化容器数据目录'
    elif docker logs --tail 40 deepseek-harness 2>&1 | grep -Fx 'DSH 服务进程异常退出' >/dev/null; then
      stage='DSH 服务进程异常退出'
    fi
  fi
  compose stop deepseek-harness || true
  fail 'DSH 或认证插件启动失败，已停止容器'
fi
stage='读取认证初始化结果'
if ! bash "$HERE/get-install-result.sh" >/dev/null; then
  compose stop deepseek-harness || true
  fail '认证初始化结果读取失败，已停止容器'
fi
printf 'DSH 容器已就绪： http://%s/（初始化凭据通过独立受控通道读取）\n' "$DSH_PUBLIC_AUTHORITY"
