#!/bin/bash
# Runtime entrypoint & lightweight process supervisor for nginx + sing-box.
# Secrets (UUID, optional WS_PATH) are injected strictly via environment variables.

set -euo pipefail

log() {
    printf '%s [entrypoint] %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" >&2
}

# 1. Validate required UUID (never log its value)
UUID_VAL="${UUID:-}"
if [ -z "$UUID_VAL" ]; then
    log "ERROR: UUID environment variable is required."
    exit 1
fi
if ! printf '%s' "$UUID_VAL" | grep -Eq '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'; then
    log "ERROR: UUID format is invalid (expected standard 36-char UUID)."
    exit 1
fi

# 2. Resolve WebSocket path:
#    - Prefer explicit WS_PATH env var (recommended)
#    - If omitted, derive a deterministic non-guessable path from UUID so it is
#      neither publicly guessable nor changed across cold starts / restarts.
WS_PATH_SOURCE="custom"
if [ -n "${WS_PATH:-}" ]; then
    WS_PATH_VAL="$WS_PATH"
    case "$WS_PATH_VAL" in
        /*) ;;
        *) WS_PATH_VAL="/$WS_PATH_VAL" ;;
    esac
else
    WS_PATH_SOURCE="derived"
    HASH="$(printf 'ws-path:%s' "$UUID_VAL" | sha256sum | awk '{print substr($1,1,16)}')"
    WS_PATH_VAL="/s-${HASH}"
fi

# Validate WS_PATH characters (safe for nginx & JSON without escaping tricks)
if ! printf '%s' "$WS_PATH_VAL" | grep -Eq '^/[A-Za-z0-9._~/-]{1,128}$' || [ "$WS_PATH_VAL" = "/" ] || [ "$WS_PATH_VAL" = "/healthz" ]; then
    log "ERROR: WS_PATH must be a valid URL path (alphanumeric, . _ ~ - /), not '/' or '/healthz'."
    exit 1
fi

# 3. Validate PORT & LOG_LEVEL
PORT_VAL="${PORT:-8080}"
if ! printf '%s' "$PORT_VAL" | grep -Eq '^[0-9]+$' || [ "$PORT_VAL" -lt 1 ] || [ "$PORT_VAL" -gt 65535 ]; then
    log "ERROR: PORT must be an integer between 1 and 65535."
    exit 1
fi

LOG_LEVEL_VAL="${LOG_LEVEL:-warn}"
case "$LOG_LEVEL_VAL" in
    trace|debug|info|warn|error|fatal|panic) ;;
    *)
        log "WARN: Unknown LOG_LEVEL '$LOG_LEVEL_VAL', falling back to 'warn'."
        LOG_LEVEL_VAL="warn"
        ;;
esac

# 4. Render runtime configs into /tmp (non-root writable, mode 600 for sing-box)
mkdir -p /tmp/nginx/body /tmp/nginx/proxy /tmp/nginx/fastcgi /tmp/nginx/uwsgi /tmp/nginx/scgi

SB_CFG="/tmp/sing-box-config.json"
NGINX_CFG="/tmp/nginx.conf"

umask 077
sed -e "s|__UUID__|${UUID_VAL}|g" \
    -e "s|__WS_PATH__|${WS_PATH_VAL}|g" \
    -e "s|__LOG_LEVEL__|${LOG_LEVEL_VAL}|g" \
    /etc/sing-box/config.json.template > "$SB_CFG"

umask 022
sed -e "s|__PORT__|${PORT_VAL}|g" \
    -e "s|__WS_PATH__|${WS_PATH_VAL}|g" \
    /etc/nginx/templates/nginx.conf.template > "$NGINX_CFG"

# 5. Validate configs before launching
/usr/local/bin/sing-box check -c "$SB_CFG"
nginx -t -c "$NGINX_CFG" >/dev/null 2>&1 || { nginx -t -c "$NGINX_CFG"; exit 1; }

SB_VER="$(/usr/local/bin/sing-box version | head -n 1)"
log "Starting node (${SB_VER}, port=${PORT_VAL}, log_level=${LOG_LEVEL_VAL}, uid=$(id -u))"
if [ "$WS_PATH_SOURCE" = "derived" ]; then
    log "WS_PATH not set; using deterministic UUID-derived path: ${WS_PATH_VAL}"
else
    log "WS_PATH configured via environment variable (len=${#WS_PATH_VAL})."
fi

# 6. Process supervision & graceful shutdown
SB_PID=""
NGINX_PID=""
STOPPING=0

start_singbox() {
    /usr/local/bin/sing-box run -c "$SB_CFG" &
    SB_PID=$!
}

wait_singbox_ready() {
    local i=0
    while [ "$i" -lt 50 ]; do
        if ! kill -0 "$SB_PID" 2>/dev/null; then
            return 1
        fi
        if (exec 3<>/dev/tcp/127.0.0.1/10000) 2>/dev/null; then
            return 0
        fi
        sleep 0.1
        i=$((i + 1))
    done
    return 1
}

shutdown() {
    STOPPING=1
    log "Received termination signal, shutting down gracefully..."
    [ -n "$NGINX_PID" ] && kill -TERM "$NGINX_PID" 2>/dev/null || true
    [ -n "$SB_PID" ] && kill -TERM "$SB_PID" 2>/dev/null || true
    wait "$NGINX_PID" 2>/dev/null || true
    wait "$SB_PID" 2>/dev/null || true
    rm -f "$SB_CFG" "$NGINX_CFG" /tmp/nginx/nginx.pid
    exit 0
}

trap shutdown TERM INT QUIT

# Start sing-box first and wait until listening before opening nginx (clean cold start)
start_singbox
if ! wait_singbox_ready; then
    log "ERROR: sing-box failed to listen on 127.0.0.1:10000 within 5s."
    kill -TERM "$SB_PID" 2>/dev/null || true
    exit 1
fi
log "sing-box ready on 127.0.0.1:10000 (pid=${SB_PID})"

nginx -c "$NGINX_CFG" -g 'daemon off;' &
NGINX_PID=$!
log "nginx ready on 0.0.0.0:${PORT_VAL} (pid=${NGINX_PID})"

# Supervise both processes:
# - If nginx dies -> exit container so PaaS restarts cleanly
# - If sing-box dies -> restart with backoff; abort if crash-looping (>=5 in 60s)
CRASH_COUNT=0
WINDOW_START="$(date +%s)"

while [ "$STOPPING" -eq 0 ]; do
    if ! kill -0 "$NGINX_PID" 2>/dev/null; then
        wait "$NGINX_PID" || true
        log "ERROR: nginx exited unexpectedly; stopping container."
        kill -TERM "$SB_PID" 2>/dev/null || true
        wait "$SB_PID" 2>/dev/null || true
        exit 1
    fi

    if ! kill -0 "$SB_PID" 2>/dev/null; then
        wait "$SB_PID" || true
        NOW="$(date +%s)"
        if [ $((NOW - WINDOW_START)) -gt 60 ]; then
            CRASH_COUNT=0
            WINDOW_START="$NOW"
        fi
        CRASH_COUNT=$((CRASH_COUNT + 1))
        if [ "$CRASH_COUNT" -ge 5 ]; then
            log "ERROR: sing-box crashed ${CRASH_COUNT} times within 60s; aborting container."
            kill -TERM "$NGINX_PID" 2>/dev/null || true
            wait "$NGINX_PID" 2>/dev/null || true
            exit 1
        fi
        BACKOFF=$((CRASH_COUNT <= 2 ? CRASH_COUNT : 5))
        log "WARN: sing-box exited (crash #${CRASH_COUNT}), restarting in ${BACKOFF}s..."
        sleep "$BACKOFF"
        [ "$STOPPING" -eq 1 ] && break
        start_singbox
        if wait_singbox_ready; then
            log "sing-box restarted on 127.0.0.1:10000 (pid=${SB_PID})"
        else
            log "WARN: sing-box restart did not become ready within 5s."
        fi
    fi

    sleep 1
done
