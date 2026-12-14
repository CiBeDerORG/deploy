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
