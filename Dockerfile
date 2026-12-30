# Lightweight nginx + sing-box (VLESS+WS) container for PaaS / Docker deployments.
# Single-stage Debian bookworm build based on official nginx:stable-bookworm
# (zero apt/dpkg operations to avoid PaaS builder apt source injection or
# dpkg conffile prompt failures, with explicit UID/GID 1000 non-root runtime).

FROM nginx:stable-bookworm

ARG SINGBOX_VERSION=1.14.12
ARG TARGETARCH

ENV PORT=8080 \
    LOG_LEVEL=warn \
    GOMEMLIMIT=384MiB \
    GOGC=50 \
    GOMAXPROCS=1

RUN set -eux; \
    arch="${TARGETARCH:-}"; \
    if [ -z "$arch" ]; then \
      case "$(uname -m)" in \
        x86_64) arch="amd64" ;; \
        aarch64|arm64) arch="arm64" ;; \
        *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
      esac; \
    fi; \
    case "$arch" in \
      amd64|arm64) ;; \
      *) echo "Unsupported TARGETARCH: $arch" >&2; exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 --retry-delay 2 -o /tmp/sing-box.tar.gz \
      "https://github.com/SagerNet/sing-box/releases/download/v${SINGBOX_VERSION}/sing-box-${SINGBOX_VERSION}-linux-${arch}.tar.gz"; \
    tar -xzf /tmp/sing-box.tar.gz -C /tmp; \
    install -m 0755 "/tmp/sing-box-${SINGBOX_VERSION}-linux-${arch}/sing-box" /usr/local/bin/sing-box; \
    /usr/local/bin/sing-box version; \
    nginx -v; \
    # Clean temporary files and potential symlink loop hazards (/var/spool/mail)
    # Keep /var/log/nginx/{access,error}.log symlinks to /dev/std{out,err}
    rm -rf /tmp/* /var/spool/mail /etc/nginx/conf.d/*; \
    # Ensure explicit UID/GID 1000 (CNB / Kaniko / non-root PaaS compatible)
    if ! getent group 1000 >/dev/null; then groupadd -g 1000 app; fi; \
    if ! id -u 1000 >/dev/null 2>&1; then useradd -u 1000 -g 1000 -m -s /bin/bash app; fi; \
    mkdir -p /home/app /etc/sing-box /etc/nginx/templates /var/www/html /tmp/nginx /var/cache/nginx; \
    chown -R 1000:1000 /home/app /etc/sing-box /etc/nginx/templates /var/www/html /tmp/nginx /var/cache/nginx; \
    chown -h 1000:1000 /var/log/nginx

COPY --chown=1000:1000 config.json /etc/sing-box/config.json.template
COPY --chown=1000:1000 nginx.conf.template /etc/nginx/templates/nginx.conf.template
COPY --chown=1000:1000 index.html /var/www/html/index.html
COPY --chown=1000:1000 entrypoint.sh /entrypoint.sh

RUN chmod 0755 /entrypoint.sh

USER 1000:1000
WORKDIR /home/app

# Build-time config validation as non-root UID 1000 with dummy values (never kept in final layer)
RUN set -eux; \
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
    rm -rf /tmp/sb-check.json /tmp/nginx-check.conf /tmp/nginx/*

EXPOSE 8080

STOPSIGNAL SIGTERM

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
  CMD ["/bin/bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/${PORT:-8080} && printf 'GET /healthz HTTP/1.0\\r\\nHost: localhost\\r\\n\\r\\n' >&3 && head -n 1 <&3 | grep -q '200' && exec 4<>/dev/tcp/127.0.0.1/10000"]

ENTRYPOINT ["/entrypoint.sh"]
CMD []
