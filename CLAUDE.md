# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Docker images that run a VPN client (OpenVPN or OpenConnect/AnyConnect) plus an embedded gost proxy (HTTP + SOCKS on one port) whose egress is bound to `tun0`. There is one VPN and one proxy per container. There is no application code, only bash scripts in `docker/scripts/`, a multi-stage Alpine `docker/Dockerfile` (the build context is `docker/`, with `docker/.dockerignore` excluding `compose`), a `Makefile`, the main `docker-compose.yml` at the root, and the other compose files in `docker/compose/`. There are no tests or linters. User docs are in `README.md`. The `wiki/` folder holds the macvlan/LAN-IP setup (`wiki/bridge.md`) and the Docker host install guides (`wiki/install-arch.md`, `wiki/install-debian.md`).

## Commands

```bash
# Build ovpn-client:latest and openconnect-client:latest via the Makefile
cp .env.example .env   # optional: build through the Iranian mirrors (empty/missing = official sources)
make                   # docker build --network host -f docker/Dockerfile --target <ovpn|openconnect> docker (no buildx/bake)
make build-no-cache    # same, with --no-cache
make clean             # docker image rm ovpn-client:latest openconnect-client:latest

# Run a stack: STACK=main|test (default main) picks docker-compose.yml or docker/compose/docker-compose.test.yml,
# P="p1 p2" (or comma-separated) selects Compose profiles (`make up`/`restart` default to `vpnbaz` unless COMPOSE_PROFILES is set in .env;
# `down`/`logs`/`ps`/`config` default to all profiles), S="svc ..." limits up/restart/logs to some services
make up / down / restart / logs / ps / config / profiles
# `docker compose build` fails: Compose always builds through bake, which rejects the templates'
# `build.network: host` without --allow=network.host, and Compose cannot pass that flag

# Validate compose files after editing. Use `config` to check changes; do not `up` containers
make config
make config P=vpnbaz
make config P=bridge
make config STACK=test

# Debugging a running container
docker exec <c> ip addr show tun0
docker exec <c> curl -sf --max-time 5 https://1.1.1.1
docker exec <c> iptables -t nat -L -n -v
docker exec <c> ip rule show; docker exec <c> ip route show table 128
docker exec <c> pgrep -a gost
curl --proxy socks5h://127.0.0.1:<port> ifconfig.me   # socks5h = remote DNS, no leak
curl --proxy http://127.0.0.1:<port> ifconfig.me      # same port also speaks HTTP
```

## Architecture (spans several files)

**Image layout**: `docker/Dockerfile` has an Alpine `base` stage (default `ALPINE_VERSION=3.25`, with `bash`, `ca-certificates-bundle`, `curl`, `gost`, `iproute2-minimal`, `iptables`, `tzdata`) and two targets: `ovpn` (adds `openvpn`) and `openconnect` (adds `openconnect` and `vpnc` for `/etc/vpnc/vpnc-script`), all installed with `apk add --no-cache` and cleaned caches. `docker/.dockerignore` excludes `compose` from the `docker/` build context. Each script under `docker/scripts/` keeps its basename in the image:

- `scripts/lib/common.sh` → `/usr/local/lib/vpn-socks/common.sh` (sourced by every script: logging, `validate_proxy_env`, `capture_orig_route`, `save_proxy_env`/`load_proxy_env`)
- `scripts/tunnel-up.sh` → `/usr/local/bin/tunnel-up.sh` (shared by both targets)
- `scripts/openvpn-entrypoint.sh` or `scripts/openconnect-entrypoint.sh` → `/usr/local/bin/` under the same name (CMD of the `ovpn` or `openconnect` target)
- `scripts/openconnect-hook.sh` → `/usr/local/bin/openconnect-hook.sh` (openconnect only)

**Compose layout**: the main `docker-compose.yml` is at the repo root; `docker-compose.base.yml` and `docker-compose.test.yml` are in `docker/compose/`. `docker-compose.base.yml` defines `ovpn-template` and `openconnect-template`. These set caps, devices, sysctls, the healthcheck, SIGKILL stop, and the `TZ`, `PROXY_PORT` (`1080`), `VPN_AUTO_ACCEPT_CERT` and `VPN_EXTRA_ARGS` defaults. Their build context is `${PWD}/docker`; the Makefile exports `PWD` as the repo root. Every real service `extends:` one of them and declares a `profiles:` list so providers (`vpnbaz`, `eliteping`, `openconnect`/`vpnbaz-oc`), protocols (`ovpn`), `all`, and `bridge` (macvlan LAN IPs) can be toggled cleanly (`vpnbaz`: `1080`–`1085`, `eliteping`: `1090`–`1093`, `openconnect`: `9090`–`9091`). An explicit `all` profile is used instead of `--profile "*"` because legacy Compose v1 (1.29) does not support wildcard profiles. The `bridge` profile services (`vpnbaz-bridge`, `eliteping-bridge`, `tci-bridge`) in `docker-compose.yml` reuse ports `1080`, `1081`, and `9090` and attach to the external `docker-ovpn-vlan` macvlan network (must be created first; see `wiki/bridge.md`), so `bridge` is kept out of `all` and started explicitly via `P=bridge`. `docker-compose.test.yml` uses `CREDENTIALS=false` (`profiles: ["test", "vpnbaz", "all"]`). The root file defines YAML anchor presets (`x-vpnbaz`, `x-eliteping`, `x-vpnbaz-openconnect`) that hold the `extends` and volume mount, so services set only `profiles`, `ports` and `VPN_CONFIG` (a bare file name, resolved against `/etc/openvpn`) or `VPN_SERVER`; a service's own `volumes:`/`ports:` replaces the anchor's list. The compose files must stay valid for legacy Compose v1 (1.29, Debian 12): no top-level `name:` and no plain-string `environment:` (use a list or map). Validate v1 with `make config COMPOSE_BIN=docker-compose` where v1 is installed. The Makefile pins the project name with `-p docker-ovpn-socks` (`COMPOSE_PROJECT`); otherwise the `test` project would be named `compose`. It runs the `docker compose` plugin when it exists, else `docker-compose` (override with `COMPOSE_BIN`). Relative paths resolve against each file's own directory: the root file uses `extends.file: docker/compose/docker-compose.base.yml` and `./configs/`, while `docker-compose.test.yml` in `docker/compose/` uses `docker-compose.base.yml` and `../../configs/`. Plain `docker compose --profile <name>` works for the root file (the project is named after the checkout directory); `docker-compose.test.yml` needs `-f docker/compose/docker-compose.test.yml`, which the Makefile adds. Images are built with the `Makefile`, not `docker compose build`.

**Runtime flow**: the entrypoint and the hook run in separate processes, so they share state through `/tmp/proxy-env.sh`.

1. The entrypoint (`openvpn-entrypoint.sh` or `openconnect-entrypoint.sh`) validates the env (config file, credentials, `PROXY_PORT` range, PROXY_USER/PASS both-or-neither). It then captures the pre-VPN default route as `ORIG_GW`, `ORIG_DEV` and `ORIG_IP`, and writes them with the proxy vars to `/tmp/proxy-env.sh`. The capture has to happen before the VPN rewrites routes.
2. For OpenVPN, it writes `/tmp/config-runtime.ovpn` (user config + optional `VPN_PROTO` rewrite of `proto`/`proto-force`/per-`remote` protocol tokens and TCP `explicit-exit-notify` cleanup + reconnect directives + `script-security 2` / `up /usr/local/bin/tunnel-up.sh`) and then `exec`s openvpn (appending any `VPN_EXTRA_ARGS` flags). For OpenConnect, it loops forever and respawns `openconnect --interface=tun0 --script=openconnect-hook.sh`. When `VPN_AUTO_ACCEPT_CERT=true` it pipes `yes\n<password>` to stdin, which answers the cert prompt and then the password prompt.
3. `openconnect-hook.sh` runs the stock `vpnc-script` and then calls `tunnel-up.sh` on `reason=connect|reconnect`.
4. `tunnel-up.sh` sources `/tmp/proxy-env.sh` and falls back to re-detecting the route. It then sets up:
   - MASQUERADE and FORWARD rules on `tun0`
   - policy routing (`from $ORIG_IP` → table 128 via the original gateway), so replies to port-forwarded or macvlan-inbound connections don't go out through the tunnel
   - RFC-1918 bypass routes via the original gateway
   - `setup_gost` (skipped if `PROXY_PORT` is empty): `gost -L "auto://[user:pass@]:PORT?interface=tun0" &`. It is backgrounded because gost has no daemon mode, and outlives the hook. Credentials are URL-encoded with `urlencode`. `QUIET_GOST` (default `true`, set in the entrypoints) prepends `-C '{"log":{"level":"error"}}'` (gost has no log-level flag; the inline config merges with `-L`). `interface=tun0` binds egress to the tunnel, so traffic can't leak through eth0 if the tunnel drops

**Invariants when editing scripts**:

- `tunnel-up.sh` runs again on every reconnect, so every step must stay idempotent. Use the `ipt_add` and `ip_rule_add` helpers, `ip route replace`, and the `pgrep -x gost` guard.
- Scripts are `#!/usr/bin/env bash` with `set -Eeuo pipefail` (except `openconnect-hook.sh`, which omits `-e` so a vpnc-script failure can't block NAT setup). Read optional env vars as `${VAR:-}` because of `-u`, and guard pipelines that may legitimately match nothing with `|| true`.
- Shared logic lives in `lib/common.sh`; put new helpers there rather than copying them between scripts. `/tmp/proxy-env.sh` is written with `printf %q`, so keep using `save_proxy_env` instead of a hand-written heredoc.

**Env var fallbacks (openconnect)**: `VPN_SERVER` falls back to `OPENCONNECT_SERVER`, then `SERVER`. `VPN_USER` and `VPN_PASSWORD` have similar alias chains. The auth file (`VPN_AUTH_FILE`, then `AUTH_FILE`, then `/etc/openconnect/auth.txt`) takes precedence over the env vars when it exists. Auth files are line 1 user, line 2 password. `CREDENTIALS=false` skips credential checks.

## Constraints

- **Build settings and mirrors come from `.env`**: `ALPINE_VERSION` (Alpine base tag, default `3.25`), `DOCKER_REGISTRY` (prefix for `alpine:${ALPINE_VERSION}`), and `ALPINE_APK_MIRROR` (Alpine mirror root; the Dockerfile appends `/v<version>/{main,community}`). The Makefile `-include`s `.env` and exports all three; `make build` passes them with `--build-arg` (the `build.args` in `docker/compose/docker-compose.base.yml` mirror them for Compose). Empty or unset mirrors mean Docker Hub and the Alpine CDN, and empty/unset `ALPINE_VERSION` falls back to `3.25`. Keep the Iranian mirrors (`docker.arvancloud.ir`, `http://mirror.arvancloud.ir/alpine`) in the committed `.env.example`; the target deployment has restricted network access.
- Containers need `cap_add: NET_ADMIN`, `/dev/net/tun`, and the sysctls `net.ipv4.ip_forward=1` and `net.ipv4.conf.all.src_valid_mark=1`. These are inherited from the base templates, so don't remove them.
- `configs/<provider>/*.ovpn` are committed. `.env`, `auth.txt` and `*.auth` files are gitignored and must stay out of git.

## Git Branching Guidelines for Agents

- **Do not create branches automatically.** Only create a new feature (or any other) branch when the user explicitly asks for one; otherwise keep working on the current branch.
