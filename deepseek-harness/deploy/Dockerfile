ARG DSH_BASE_IMAGE=node:24-bookworm-slim
FROM ${DSH_BASE_IMAGE}
# 基础依赖层不引用应用版本参数，升级 DSH 或认证插件不使该层失效。
RUN apt-get -o Acquire::http::Timeout=30 -o Acquire::https::Timeout=30 -o Acquire::Retries=3 update \
    && apt-get -o Acquire::http::Timeout=30 -o Acquire::https::Timeout=30 -o Acquire::Retries=3 install -y --no-install-recommends ca-certificates git python3 tini \
    && rm -rf /var/lib/apt/lists/*
ARG DSH_VERSION
RUN test -n "$DSH_VERSION" \
    && npm install --global --fetch-retries=2 --fetch-timeout=30000 "@deepseek-ai/dsh@$DSH_VERSION" pnpm@10.11.0 \
    && npm cache clean --force
# 认证插件单独使用已解析的版本；认证插件更新不重新安装 DSH。
ARG DSH_AUTH_VERSION
RUN mkdir -p /opt/dsh \
    && printf '%s\n' "$DSH_AUTH_VERSION" | grep -Eq '^[0-9]+[.][0-9]+[.][0-9]+(-[0-9A-Za-z.-]+)?$' \
    && printf '%s\n' "$DSH_AUTH_VERSION" > /opt/dsh/auth-version \
    && chmod 0644 /opt/dsh/auth-version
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
