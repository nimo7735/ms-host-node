# MS HOST node image: nginx (front door, port 80) + sing-box (VLESS+WS on 127.0.0.1:10000)
# Everything is baked into the image, so a container restart or redeploy
# restores the node automatically. No runtime installs.

FROM alpine:3.21 AS singbox
ARG SINGBOX_VERSION=1.14.4
RUN apk add --no-cache curl tar ca-certificates \
 && curl -fsSL -o /tmp/sb.tar.gz \
      "https://github.com/SagerNet/sing-box/releases/download/v${SINGBOX_VERSION}/sing-box-${SINGBOX_VERSION}-linux-amd64-musl.tar.gz" \
 && tar -xzf /tmp/sb.tar.gz -C /tmp \
 && install -m 0755 "/tmp/sing-box-${SINGBOX_VERSION}-linux-amd64-musl/sing-box" /sing-box \
 && /sing-box version

FROM nginx:alpine
COPY --from=singbox /sing-box /usr/local/bin/sing-box
COPY config.json /etc/sing-box/config.json
COPY default.conf /etc/nginx/conf.d/default.conf
COPY index.html /usr/share/nginx/html/index.html
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh \
 && sed 's/__UUID__/00000000-0000-4000-8000-000000000000/' /etc/sing-box/config.json > /tmp/check.json \
 && /usr/local/bin/sing-box check -c /tmp/check.json \
 && nginx -t

EXPOSE 80
ENTRYPOINT ["/entrypoint.sh"]
