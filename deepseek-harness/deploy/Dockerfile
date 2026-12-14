ARG DSH_BASE_IMAGE=node:24-bookworm-slim
FROM ${DSH_BASE_IMAGE}
ARG DSH_VERSION
ARG DSH_AUTH_VERSION
RUN test -n "$DSH_VERSION" && test -n "$DSH_AUTH_VERSION" \
    && apt-get update && apt-get install -y --no-install-recommends ca-certificates git python3 tini \
    && rm -rf /var/lib/apt/lists/* \
    && npm install --global "@deepseek-ai/dsh@$DSH_VERSION" pnpm@10.11.0 \
    && mkdir -p /opt/dsh \
    && auth_version="$(npm view "dsh-webui-auth@$DSH_AUTH_VERSION" version)" \
    && printf '%s\n' "$auth_version" | grep -Eq '^[0-9]+[.][0-9]+[.][0-9]+(-[0-9A-Za-z.-]+)?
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
 \
    && test "$(printf '%s\n' "$auth_version" | wc -l)" -eq 1 \
    && printf '%s\n' "$auth_version" > /opt/dsh/auth-version \
    && chmod 0644 /opt/dsh/auth-version \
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
