ARG DSH_BASE_IMAGE=node:24-bookworm-slim
FROM ${DSH_BASE_IMAGE}
ARG DSH_VERSION
ARG DSH_AUTH_VERSION
ARG DSH_APT_MIRROR=deb.debian.org
# 仅修改镜像内部 Debian 软件源，保留发行版、签名验证与原安装流程。
RUN case "$DSH_APT_MIRROR" in \
      deb.debian.org) : ;; \
      mirrors.cloud.tencent.com) sed -i '/^URIs:/s|deb\.debian\.org|mirrors.cloud.tencent.com|g' /etc/apt/sources.list.d/debian.sources ;; \
      *) echo 'DSH APT 软件源无效' >&2; exit 1 ;; \
    esac
ARG DSH_NPM_REGISTRY=https://registry.npmjs.org/
# 在访问网络前拒绝非受支持的 npm 源。
RUN case "$DSH_NPM_REGISTRY" in \
      https://registry.npmjs.org/|https://mirrors.tencent.com/npm/|https://registry.npmmirror.com/) : ;; \
      *) echo 'DSH npm 软件源无效' >&2; exit 1 ;; \
    esac
ENV npm_config_registry=$DSH_NPM_REGISTRY
RUN test -n "$DSH_VERSION" && test -n "$DSH_AUTH_VERSION" \
    && apt-get update && apt-get install -y --no-install-recommends ca-certificates git python3 tini \
    && rm -rf /var/lib/apt/lists/* \
    && npm install --global "@deepseek-ai/dsh@$DSH_VERSION" pnpm@10.11.0 \
    && npm cache clean --force
ENV DSH_AUTH_VERSION=$DSH_AUTH_VERSION DSH_HOME=/data HOME=/data/home
COPY docker-entrypoint.sh auth-gateway.mjs read-setup-token.mjs install-result.mjs /opt/dsh/
RUN chmod 0755 /opt/dsh/docker-entrypoint.sh
# 为动态数字 UID/GID 提供账户记录，避免 git 等工具无法查找当前用户。
ARG DSH_RUN_UID=1000
ARG DSH_RUN_GID=1000
RUN test "$DSH_RUN_UID" -gt 0 && test "$DSH_RUN_GID" -gt 0 \
    && (getent group "$DSH_RUN_GID" >/dev/null || groupadd --gid "$DSH_RUN_GID" dsh-runtime) \
    && (getent passwd "$DSH_RUN_UID" >/dev/null || useradd --no-create-home --home-dir /data/home --uid "$DSH_RUN_UID" --gid "$DSH_RUN_GID" --shell /bin/bash dsh-runtime)
WORKDIR /workspace
USER ${DSH_RUN_UID}:${DSH_RUN_GID}
EXPOSE 3080
ENTRYPOINT ["/usr/bin/tini","--","/opt/dsh/docker-entrypoint.sh"]
