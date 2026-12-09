ARG DSH_BASE_IMAGE=node:24-bookworm-slim
FROM ${DSH_BASE_IMAGE}
ARG DSH_VERSION
ARG DSH_AUTH_VERSION
RUN test -n "$DSH_VERSION" && test -n "$DSH_AUTH_VERSION" \
    && apt-get update && apt-get install -y --no-install-recommends ca-certificates git python3 tini \
    && rm -rf /var/lib/apt/lists/* \
    && npm install --global "@deepseek-ai/dsh@$DSH_VERSION" pnpm@10.11.0 \
    && npm cache clean --force
ENV DSH_AUTH_VERSION=$DSH_AUTH_VERSION DSH_HOME=/data HOME=/data/home
COPY docker-entrypoint.sh auth-gateway.mjs read-setup-token.mjs install-result.mjs /opt/dsh/
RUN chmod 0755 /opt/dsh/docker-entrypoint.sh
WORKDIR /workspace
USER 1000:1000
EXPOSE 3080
ENTRYPOINT ["/usr/bin/tini","--","/opt/dsh/docker-entrypoint.sh"]
