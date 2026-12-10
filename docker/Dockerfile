# ═══════════════════════════════════════════════════════════════════════════════
# BASE STAGE - Alpine + gost (HTTP & SOCKS proxy on one port)
# ═══════════════════════════════════════════════════════════════════════════════
# Build settings and mirrors come from .env (see .env.example); empty mirrors = Docker Hub and the Alpine CDN
ARG DOCKER_REGISTRY=
ARG ALPINE_VERSION=3.25
FROM ${DOCKER_REGISTRY:+${DOCKER_REGISTRY}/}alpine:${ALPINE_VERSION:-3.25} AS base

ARG ALPINE_APK_MIRROR=
ENV TERM=xterm-256color

# ── Mirror setup (only when ALPINE_APK_MIRROR is set, else keep the default repos) ──
RUN if [ -n "$ALPINE_APK_MIRROR" ]; then \
      v="v$(cut -d. -f1,2 /etc/alpine-release)"; \
      printf '%s/%s/main\n%s/%s/community\n' "$ALPINE_APK_MIRROR" "$v" "$ALPINE_APK_MIRROR" "$v" > /etc/apk/repositories; \
    fi

# ── Install shared base requirements ─────────────────────────────────────────
RUN apk add --no-cache \
      bash \
      ca-certificates-bundle \
      curl \
      gost \
      iproute2-minimal \
      iptables \
      tzdata

RUN rm -rf /var/cache/apk/* /tmp/*

# ═══════════════════════════════════════════════════════════════════════════════
# VPN STAGE - OpenVPN Bootstrap
# ═══════════════════════════════════════════════════════════════════════════════
FROM base AS ovpn

RUN apk add --no-cache openvpn
RUN rm -rf /var/cache/apk/* /tmp/*

COPY scripts/lib/common.sh /usr/local/lib/vpn-socks/common.sh
COPY scripts/tunnel-up.sh scripts/openvpn-entrypoint.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/openvpn-entrypoint.sh /usr/local/bin/tunnel-up.sh

CMD ["/usr/local/bin/openvpn-entrypoint.sh"]

# ═══════════════════════════════════════════════════════════════════════════════
# OPENCONNECT STAGE - OpenConnect Bootstrap
# ═══════════════════════════════════════════════════════════════════════════════
FROM base AS openconnect

RUN apk add --no-cache openconnect vpnc
RUN rm -rf /var/cache/apk/* /tmp/*

COPY scripts/lib/common.sh /usr/local/lib/vpn-socks/common.sh
COPY scripts/tunnel-up.sh scripts/openconnect-hook.sh scripts/openconnect-entrypoint.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/openconnect-entrypoint.sh /usr/local/bin/tunnel-up.sh /usr/local/bin/openconnect-hook.sh

CMD ["/usr/local/bin/openconnect-entrypoint.sh"]
