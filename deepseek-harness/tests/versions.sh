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

# 使用真实 Dockerfile 的镜像源选择指令验证官方源、腾讯云源及非法输入。
source_file="$tmp/debian.sources"
original_sources="$tmp/original.sources"
cat > "$original_sources" <<'EOF'
Types: deb
URIs: http://deb.debian.org/debian
Suites: bookworm bookworm-updates
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: http://deb.debian.org/debian-security
Suites: bookworm-security
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
mirror_command="$(sed -n '/^RUN case "\$DSH_APT_MIRROR"/,/^    esac$/p' "$repo/deepseek-harness/deploy/Dockerfile" | sed '1s/^RUN //')"
[[ -n "$mirror_command" ]]
# 仅在测试副本中替换文件路径，不触碰宿主 APT 配置。
mirror_command="${mirror_command//\/etc\/apt\/sources.list.d\/debian.sources/\"\$1\"}"
cp "$original_sources" "$source_file"
DSH_APT_MIRROR=deb.debian.org bash -c "$mirror_command" -- "$source_file"
cmp "$original_sources" "$source_file"
DSH_APT_MIRROR=mirrors.cloud.tencent.com bash -c "$mirror_command" -- "$source_file"
sed 's|deb\.debian\.org|mirrors.cloud.tencent.com|g' "$original_sources" > "$tmp/expected.sources"
cmp "$tmp/expected.sources" "$source_file"
if DSH_APT_MIRROR=invalid.example bash -c "$mirror_command" -- "$source_file" >/dev/null 2>&1; then
  echo '非法 APT 镜像源被接受' >&2; exit 1
fi
cmp "$tmp/expected.sources" "$source_file"
echo 'APT 镜像源选择、Debian 安全更新源及签名配置回归通过'

# 验证 Dockerfile 实际 npm 源选择命令及构建、运行传递关系。
dockerfile="$repo/deepseek-harness/deploy/Dockerfile"
npm_command="$(sed -n '/^RUN case "\$DSH_NPM_REGISTRY"/,/^    esac$/p' "$dockerfile" | sed '1s/^RUN //')"
[[ -n "$npm_command" ]]
for registry in https://registry.npmjs.org/ https://mirrors.tencent.com/npm/ https://registry.npmmirror.com/; do
  DSH_NPM_REGISTRY="$registry" bash -c "$npm_command"
done
for registry in http://registry.npmjs.org/ https://invalid.example/ 'https://registry.npmjs.org/; echo bad'; do
  if DSH_NPM_REGISTRY="$registry" bash -c "$npm_command" >/dev/null 2>&1; then
    echo '非法 npm 源被接受' >&2; exit 1
  fi
done
grep -Fx 'ENV npm_config_registry=$DSH_NPM_REGISTRY' "$dockerfile" >/dev/null
grep -F 'DSH_NPM_REGISTRY: "${DSH_NPM_REGISTRY:-https://registry.npmjs.org/}"' "$repo/deepseek-harness/deploy/docker-compose.yaml" >/dev/null
grep -F -- '--registry="${npm_config_registry:-https://registry.npmjs.org/}"' "$repo/deepseek-harness/deploy/docker-entrypoint.sh" >/dev/null
echo 'npm 源选择、非法输入及认证插件源传递回归通过'
