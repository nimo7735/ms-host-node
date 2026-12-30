# Lightweight nginx + sing-box (VLESS+WS) container for PaaS / Docker deployments.
# Single-stage Debian-slim build with explicit UID/GID 1000 for maximum compatibility
# with Cloud Native Buildpacks / Kaniko / non-root PaaS builders (e.g. Ghaymah).

FROM debian:bookworm-slim

ARG SINGBOX_VERSION=1.14.12
ARG TARGETARCH=amd64

ENV DEBIAN_FRONTEND=noninteractive \
    PORT=8080 \
    LOG_LEVEL=warn \
    GOMEMLIMIT=384MiB \
    GOGC=50 \
    GOMAXPROCS=1

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      nginx-light; \
    arch="${TARGETARCH:-amd64}"; \
    case "$arch" in \
      amd64|arm64) ;; \
      *) echo "Unsupported TARGETARCH: $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/sing-box.tar.gz \
      "https://github.com/SagerNet/sing-box/releases/download/v${SINGBOX_VERSION}/sing-box-${SINGBOX_VERSION}-linux-${arch}.tar.gz"; \
    tar -xzf /tmp/sing-box.tar.gz -C /tmp; \
    install -m 0755 "/tmp/sing-box-${SINGBOX_VERSION}-linux-${arch}/sing-box" /usr/local/bin/sing-box; \
    /usr/local/bin/sing-box version; \
    # Clean build-only tools, caches, and potential symlink loop hazards (/var/spool/mail)
    apt-get purge -y --auto-remove curl; \
    rm -rf /tmp/* /var/lib/apt/lists/* /var/cache/apt/* /usr/share/doc/* /usr/share/man/* /var/spool/mail /var/log/nginx/*; \
    # Create explicit UID/GID 1000 (CNB / non-root PaaS compatible)
    groupadd -g 1000 app; \
    useradd -u 1000 -g 1000 -m -s /bin/bash app; \
    mkdir -p /etc/sing-box /etc/nginx/templates /var/www/html /tmp/nginx; \
    chown -R 1000:1000 /etc/sing-box /etc/nginx/templates /var/www/html /tmp/nginx /var/log/nginx /var/lib/nginx

COPY --chown=1000:1000 config.json /etc/sing-box/config.json.template
COPY --chown=1000:1000 nginx.conf.template /etc/nginx/templates/nginx.conf.template
COPY --chown=1000:1000 index.html /var/www/html/index.html
COPY --chown=1000:1000 entrypoint.sh /entrypoint.sh

RUN set -eux; \
    chmod 0755 /entrypoint.sh; \
    # Build-time config validation with dummy values (never kept in final layer)
    sed -e 's|__UUID__|00000000-0000-4000-8000-000000000000|g' \
        -e 's|__WS_PATH__|/health-check-dummy|g' \
        -e 's|__LOG_LEVEL__|warn|g' \
        /etc/sing-box/config.json.template > /tmp/sb-check.json; \
    /usr/local/bin/sing-box check -c /tmp/sb-check.json; \
    sed -e 's|__PORT__|8080|g' \
        -e 's|__WS_PATH__|/health-check-dummy|g' \
        /etc/nginx/templates/nginx.conf.template > /tmp/nginx-check.conf; \
    mkdir -p /tmp/nginx/body /tmp/nginx/proxy /tmp/nginx/fastcgi /tmp/nginx/uwsgi /tmp/nginx/scgi; \
    nginx -t -c /tmp/nginx-check.conf; \
    rm -rf /tmp/sb-check.json /tmp/nginx-check.conf /tmp/nginx/* /tmp/nginx.pid; \
    chown -R 1000:1000 /tmp/nginx

USER 1000:1000
WORKDIR /home/app

EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
  CMD ["/bin/bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/${PORT:-8080} && printf 'GET /healthz HTTP/1.0\\r\\nHost: localhost\\r\\n\\r\\n' >&3 && head -n 1 <&3 | grep -q '200' && exec 4<>/dev/tcp/127.0.0.1/10000"]

ENTRYPOINT ["/entrypoint.sh"]
