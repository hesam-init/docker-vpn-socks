# Docker VPN SOCKS Router

A lightweight, containerized solution for running **OpenVPN** and **OpenConnect / Cisco AnyConnect** VPN clients with embedded **[gost](https://gost.run) HTTP + SOCKS5** proxies. Each VPN container runs its own gost proxy, which serves HTTP and SOCKS4/5 on a single port and sends all traffic out through the VPN tunnel interface (`tun0`), allowing applications and local network devices to route traffic through specific VPNs simply by selecting a port or dedicated LAN IP.

---

## Architecture

Each container is self-contained: one VPN client process (OpenVPN or OpenConnect) + one gost HTTP/SOCKS5 proxy. No separate proxy container or complex inter-container proxy chaining is required.

```mermaid
flowchart TD
    subgraph Clients["Clients & Applications"]
        App1["Application / Browser<br>(Port 1080)"]
        App2["Application / Browser<br>(Port 9090)"]
        LAN["LAN Devices<br>(Smart TVs, PCs)"]
    end

    subgraph DockerHost["Docker Host"]
        subgraph OVPN["OpenVPN Container (ovpn-template)"]
            Gost1["gost HTTP + SOCKS5<br>(0.0.0.0:1080)"]
            NAT1["iptables MASQUERADE"]
            TUN1["tun0 Interface"]
            Table1["Routing Table 128<br>(Reply Path Fix)"]
        end

        subgraph OC["OpenConnect Container (openconnect-template)"]
            Gost2["gost HTTP + SOCKS5<br>(0.0.0.0:1080 -> Host 9090)"]
            NAT2["iptables MASQUERADE"]
            TUN2["tun0 Interface"]
            Table2["Routing Table 128<br>(Reply Path Fix)"]
        end
    end

    subgraph Remote["Remote Endpoints"]
        RemoteOVPN["OpenVPN Server"]
        RemoteOC["OpenConnect / AnyConnect Server"]
        Internet["Internet<br>(Masked with VPN IP)"]
    end

    App1 -->|"socks5h:// or http://127.0.0.1:1080"| Gost1
    App2 -->|"socks5h:// or http://127.0.0.1:9090"| Gost2
    LAN -->|"socks5:// or http://192.168.0.120:1080 (macvlan)"| Gost1

    Gost1 --> TUN1
    TUN1 --> NAT1
    NAT1 --> RemoteOVPN
    RemoteOVPN --> Internet

    Gost2 --> TUN2
    TUN2 --> NAT2
    NAT2 --> RemoteOC
    RemoteOC --> Internet
```

### Network & Routing Flow

```text
Application Request (HTTP or SOCKS4/5)
      │
      ▼
Container gost Proxy (auto://:PROXY_PORT)
      │
      ▼
Tunnel Interface (gost ?interface=tun0)
      │
      ▼
iptables NAT MASQUERADE on tun0
      │
      ▼
Encrypted VPN Tunnel (OpenVPN or OpenConnect)
      │
      ▼
Internet (Egress with Remote VPN Gateway IP)
```

- **Policy-Based Routing (Table 128)**: Routes return traffic for incoming connections (host port-forwards and macvlan interfaces) back through their original gateway, eliminating asymmetric routing drops.
- **LAN Bypass**: RFC-1918 private subnets (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`) are routed through the local bridge/host gateway so local network resources remain directly accessible.

---

## Features

- **Multi-Protocol Support**: Seamlessly run **OpenVPN** and **OpenConnect / Cisco AnyConnect** containers.
- **HTTP + SOCKS5 on One Port**: Each container runs an embedded [gost](https://gost.run) proxy (`auto://`) that accepts HTTP and SOCKS4/5 clients on the same port, with egress bound to `tun0` so traffic can't leak if the tunnel drops.
- **Multi-VPN Concurrent Routing**: Run multiple VPN containers simultaneously on different host ports or dedicated LAN IPs.
- **Flexible Authentication**: Provide credentials via environment variables (`VPN_USER`/`VPN_PASSWORD`) or mounted credential files (`auth.txt`).
- **Untrusted Certificate Auto-Acceptance**: Automatic handling of untrusted, self-signed, or legacy OpenConnect SSL certificates (`VPN_AUTO_ACCEPT_CERT=true`).
- **Optional Proxy Authentication**: Set `PROXY_USER` and `PROXY_PASS` for authenticated access (HTTP and SOCKS5), or leave unset for open LAN proxying. Special characters are URL-encoded automatically.
- **Policy-Based Routing (Table 128)**: Dedicated routing tables solve asymmetric routing issues when port forwarding or using multi-homed interfaces.
- **RFC-1918 LAN Bypass**: Local subnets (`10/8`, `172.16/12`, `192.168/16`) automatically bypass the VPN tunnel.
- **Macvlan Support**: Assign real, dedicated LAN IPs to containers for direct access from any device on your network without host port forwarding (see [wiki/bridge.md](wiki/bridge.md)).
- **Integrated Docker Healthchecks**: Continual verification of `tun0` interface status and outbound reachability with automated failover and restart support.
- **Alpine Multi-Stage Images**: Lean Alpine images (default `ALPINE_VERSION=3.25`, ~91 MB for `ovpn`, ~112 MB for `openconnect`) with only shared runtime dependencies in `base`, protocol-specific packages installed per target stage, and no leftover apk caches; `ALPINE_VERSION` and optional registry/apk mirrors for restricted networks are set in `.env` (see `.env.example`).

---

## Prerequisites

- Docker Engine (v20.10+), Docker Compose (the v2 `docker compose` plugin, or legacy `docker-compose` 1.29 such as Debian 12's, which `make` falls back to) and Docker Buildx (optional: `make` runs plain `docker build`, which falls back to the legacy builder without it). See the host setup guides for [Arch Linux](wiki/install-arch.md) and [Debian-based distros](wiki/install-debian.md)
- Host Linux kernel with `/dev/net/tun` support (standard on most distributions)
- OpenVPN configuration files (`.ovpn`) OR OpenConnect/AnyConnect server address
- VPN credentials (username and password)

---

## Directory Structure

```text
docker-ovpn-socks/
├── .env.example                # Optional build mirrors (copy to .env, which is gitignored)
├── Makefile                    # Image builds (`make` / `make build-no-cache`) and stack control (`make up` / `make down`)
├── docker-compose.yml          # Standard multi-protocol deployment (port mapping)
├── docker/                     # Image source (build context) & additional Compose stacks
│   ├── .dockerignore           # Excludes compose/ from the Docker build context
│   ├── Dockerfile              # Multi-stage build: Alpine base + gost, ovpn & openconnect targets
│   ├── compose/                # Base service templates & test Compose stack
│   │   ├── docker-compose.base.yml     # Base service templates: ovpn-template & openconnect-template
│   │   └── docker-compose.test.yml     # Testing compose file for auth-free VPN configs
│   └── scripts/
│       ├── openvpn-entrypoint.sh     # OpenVPN entrypoint & config builder
│       ├── openconnect-entrypoint.sh # OpenConnect entrypoint & credential loader
│       ├── openconnect-hook.sh       # OpenConnect vpnc-script hook (wraps stock vpnc-script)
│       ├── tunnel-up.sh              # Tunnel hook: NAT masquerade, Table 128 routing, & gost proxy
│       └── lib/common.sh             # Shared helpers sourced by all scripts
├── configs/                    # Directory for provider configs & credentials (gitignored)
│   ├── FoxyProxy.json          # FoxyProxy backup with profiles for the local proxy ports
│   ├── ZeroOmega.json          # ZeroOmega backup synced with FoxyProxy.json
│   ├── ovpn-vpnbaz/            # Sample provider directory
│   └── ovpn-eliteping/         # Sample provider directory
├── wiki/
│   ├── README.md               # Wiki index
│   ├── install-arch.md         # Docker host setup on Arch Linux
│   ├── install-debian.md       # Docker host setup on Debian/Ubuntu
│   └── bridge.md               # Macvlan networking and host-shim guide
└── CLAUDE.md                   # Claude Code guidance: architecture & runtime quirks
```

---

## Quick Start

### 1. Clone the Repository

```bash
git clone https://github.com/hesam-init/docker-ovpn-socks.git
cd docker-ovpn-socks
```

---

### Option A: OpenVPN Setup

1. Create a config directory and copy your `.ovpn` configuration:

   ```bash
   mkdir -p configs/my-ovpn
   cp /path/to/my-vpn.ovpn configs/my-ovpn/config.ovpn
   ```

2. Create `configs/my-ovpn/auth.txt` with your username on line 1 and password on line 2:

   ```text
   your_vpn_username
   your_vpn_password
   ```

   ```bash
   chmod 600 configs/my-ovpn/auth.txt
   ```

3. Add or update the service in `docker-compose.yml`:

   ```yaml
   services:
     my-ovpn-socks:
       extends:
         file: docker/compose/docker-compose.base.yml
         service: ovpn-template
       container_name: my-ovpn-socks
       environment:
         - PROXY_PORT=1080
         - VPN_CONFIG=/etc/openvpn/config.ovpn
       ports:
         - "1080:1080"
       volumes:
         - ./configs/my-ovpn:/etc/openvpn:ro,z
   ```

---

### Option B: OpenConnect / AnyConnect Setup

#### Method 1: Credentials via Environment Variables

```yaml
services:
  my-oc-socks:
    extends:
      file: docker/compose/docker-compose.base.yml
      service: openconnect-template
    container_name: my-oc-socks
    environment:
      - PROXY_PORT=1080
      - VPN_SERVER=vpn.example.com
      - VPN_USER=your_username
      - VPN_PASSWORD=your_password
      - VPN_AUTO_ACCEPT_CERT=true
    ports:
      - "9090:1080"
```

#### Method 2: Credentials via Mounted `auth.txt` File

1. Create `configs/my-oc/auth.txt`:
   - Line 1: `your_username`
   - Line 2: `your_password`

   ```bash
   mkdir -p configs/my-oc
   chmod 600 configs/my-oc/auth.txt
   ```

2. Configure `docker-compose.yml`:

   ```yaml
   services:
     my-oc-socks:
       extends:
         file: docker/compose/docker-compose.base.yml
         service: openconnect-template
       container_name: my-oc-socks
       environment:
         - PROXY_PORT=1080
         - VPN_SERVER=vpn.example.com
         - VPN_AUTO_ACCEPT_CERT=true
       ports:
         - "9090:1080"
       volumes:
         - ./configs/my-oc/auth.txt:/etc/openconnect/auth.txt:ro,z
   ```

---

### 3. Build Base Images and Start Services

By default the images build from Docker Hub and the official Alpine repos. On a restricted network, copy the mirror settings first:

```bash
cp .env.example .env   # ALPINE_VERSION=3.25, DOCKER_REGISTRY=docker.arvancloud.ir, ALPINE_APK_MIRROR=http://mirror.arvancloud.ir/alpine
```

Empty or missing values fall back to the official sources. Write plain `KEY=value` lines without quotes, because the Makefile includes the file directly.

```bash
# Build the images (uses host networking for reliable mirror access)
make                  # plain `docker build --network host`, no buildx needed

# Start the default profile (`vpnbaz`) in the background
make up               # or `docker compose --profile vpnbaz up -d`

# Start specific provider/protocol profiles (space- or comma-separated)
make up P="vpnbaz openconnect"
make up P=eliteping   # requires configs/ovpn-eliteping/auth.txt

# List available profiles and view live container logs
make profiles
make logs
```

> [!NOTE]
> The main `docker-compose.yml` is at the repo root, so plain `docker compose` works there. The base templates and the test stack live in `docker/compose/`: plain `docker compose` needs `-p docker-ovpn-socks -f docker/compose/<file>` for those (the `make` targets add it), and their volume paths are relative to `docker/compose/`, so they start with `../../configs/`.

---

### 4. Test the Proxy

Verify that external traffic is exiting through the VPN. Every proxy port accepts both HTTP and SOCKS clients:

```bash
# Direct host connection (your real IP)
curl ifconfig.me

# Through the OpenVPN proxy (port 1080), as SOCKS5 or HTTP
curl --proxy socks5h://127.0.0.1:1080 ifconfig.me
curl --proxy http://127.0.0.1:1080 ifconfig.me

# Through the OpenConnect proxy (port 9090)
curl --proxy socks5h://127.0.0.1:9090 ifconfig.me
```

> [!NOTE]
> `docker compose build` does not work for these templates: Compose builds through bake, which rejects `build.network: host` unless `--allow=network.host` is passed, and Compose has no way to pass it. The Makefile runs plain `docker build --network host -f docker/Dockerfile --target ovpn|openconnect docker` instead.

> [!TIP]
> Always use `socks5h://` instead of `socks5://` in `curl` so that DNS resolution happens remotely inside the container rather than leaking through your local DNS resolver.

---

## Environment Variables Reference

### Common & Proxy Variables

| Variable | Default | Description |
| :--- | :--- | :--- |
| `PROXY_PORT` | `1080` | Port gost listens on for HTTP and SOCKS. Set it to an empty value (`PROXY_PORT=`) to run without a proxy. |
| `PROXY_USER` | _(empty)_ | Proxy username (requires `PROXY_PASS`). |
| `PROXY_PASS` | _(empty)_ | Proxy password (requires `PROXY_USER`). |
| `QUIET_GOST` | `true` | gost logs only errors (no per-connection log lines). Set to `false` for full gost logging when debugging. |
| `CREDENTIALS` | `true` | Set to `false` to disable credential validations (e.g. for key/cert-based VPNs or tests). |
| `TZ` | `Asia/Tehran` | Timezone inside the container. |
| `LOG_FILE` | `/logs/<hostname>.log` | Log file location for container operations. |

### OpenVPN Variables

| Variable | Default | Description |
| :--- | :--- | :--- |
| `VPN_CONFIG` | `/etc/openvpn/config.ovpn` | Path to the `.ovpn` configuration file inside the container. A bare file name (e.g. `Smart3MTN.ovpn`) is resolved relative to `/etc/openvpn`. |
| `AUTH_FILE` | `/etc/openvpn/auth.txt` | Path to the credentials file (Line 1: username, Line 2: password). |
| `VPN_PROTO` | _(empty, keep `.ovpn` setting)_ | Override the OpenVPN transport protocol (`udp`, `udp4`, `udp6`, `tcp`, `tcp4`, `tcp6`, `tcp-client`, `tcp4-client` or `tcp6-client`). Rewrites both standalone `proto`/`proto-force` lines and per-`remote` protocol tokens (`remote host port proto`), and drops `explicit-exit-notify` when switching to TCP, so one `.ovpn` file can be used for both TCP and UDP. |
| `VPN_EXTRA_ARGS` | _(empty)_ | Additional command-line flags passed directly to `openvpn` (e.g. `--verb 4`, `--port 443`, `--cipher AES-256-GCM`). For protocol switching, prefer `VPN_PROTO` because OpenVPN ignores `--proto` when a `remote` line already specifies a protocol. |

### OpenConnect / AnyConnect Variables

| Variable | Default / Fallback | Description |
| :--- | :--- | :--- |
| `VPN_SERVER` | `${OPENCONNECT_SERVER}` / `${SERVER}` | Target OpenConnect VPN server hostname or IP (required). |
| `VPN_USER` | `${VPN_USERNAME}` / `${USER}` / `${USERNAME}` | VPN username (used if auth file is not mounted). |
| `VPN_PASSWORD` | `${VPN_PASS}` / `${PASSWORD}` / `${PASS}` | VPN password (used if auth file is not mounted). |
| `VPN_AUTH_FILE` | `${AUTH_FILE}` / `/etc/openconnect/auth.txt` | Path to credentials file (Line 1: user, Line 2: pass). |
| `VPN_AUTO_ACCEPT_CERT`| `true` | Automatically confirm untrusted/self-signed SSL certificates with `"yes"`. |
| `VPN_EXTRA_ARGS` | `--no-dtls` | Additional command-line flags passed directly to `openconnect`. |
| `VPN_AUTHGROUP` | _(empty)_ | Optional authgroup dropdown selection name. |
| `VPN_OS` | _(empty, openconnect's default `linux-64`)_ | OS reported to the server (`--os`): `android`, `ios`, `linux`, `linux-64`, `win` or `mac`. Useful when the server only allows mobile clients. |

---

## Compose Files & Profiles Reference

The main `docker-compose.yml` is at the repo root; the base templates and the test stack are in `docker/compose/`. Every service is assigned to Docker Compose `profiles:` so you can run one provider, combine multiple providers without port conflicts, or start a single protocol group.

The `make` targets pick a stack with `STACK=main|test` (default `main`), select profiles with `P=...` (space- or comma-separated), and limit `up`/`restart`/`logs` to specific services with `S=...`:

```bash
make profiles                 # list profiles defined in the active stack
make up                       # starts `vpnbaz` by default (or COMPOSE_PROFILES from .env)
make up P=eliteping           # start only the eliteping OpenVPN profile (ports 1090-1093)
make up P="vpnbaz openconnect" # combine vpnbaz OpenVPN (1080-1085) + OpenConnect (9090-9091)
make up P=all                 # start all standard port-mapped provider profiles together
make up P=bridge              # start the macvlan LAN IP containers (requires docker-ovpn-vlan)
make down                     # stop and remove all containers in the stack
make down P=eliteping         # stop only the eliteping profile
make restart P=vpnbaz         # restart the vpnbaz profile (S=... limits to specific services)
make logs                     # follow logs across running profiles
make ps                       # list containers and health
make config                   # validate and print all services in the stack
```

You can also persist your preferred default profiles in `.env` (plain `COMPOSE_PROFILES=vpnbaz,openconnect` without quotes), which works with both `make up` and plain `docker compose up -d`. Passing `P=...` to `make` or `--profile ...` to `docker compose` overrides `COMPOSE_PROFILES`.

### 1. `docker-compose.yml` — Profile-Based Multi-Protocol Deployment

| Profile | Services | Host Ports | Config / Source | Notes |
| :--- | :--- | :--- | :--- | :--- |
| `vpnbaz` | `vpnbaz-socks` .. `vpnbaz6-socks` | `1080`–`1085` | `configs/ovpn-vpnbaz/*.ovpn` | Default profile for `make up`; also in `ovpn`, `all` |
| `eliteping` | `eliteping-de/nl/tr/ir-de-socks` | `1090`–`1093` | `configs/ovpn-eliteping/*.ovpn` | Requires `configs/ovpn-eliteping/auth.txt`; also in `ovpn`, `all` |
| `openconnect` / `vpnbaz-oc` | `vpnbaz-openconnect-socks`, `vpnbaz2-openconnect-socks` | `9090`–`9091` | `mcipower1.apibaz.org:110`, `shatel1.apibaz.org:110` | Uses `configs/ovpn-vpnbaz/auth.txt`; also in `all` |
| `ovpn` | All `vpnbaz` + `eliteping` OpenVPN services | `1080`–`1085`, `1090`–`1093` | `configs/ovpn-*` | Starts all OpenVPN providers |
| `all` | `vpnbaz` + `eliteping` + `openconnect` | `1080`–`1085`, `1090`–`1093`, `9090`–`9091` | All standard providers | Works on both Compose v2 and legacy v1.29 |
| `bridge` | `vpnbaz-bridge`, `eliteping-bridge`, `tci-bridge` | `1080`, `1081`, `9090` + LAN IPs | `docker-ovpn-vlan` macvlan (`192.168.0.{110,120,121}`) | Kept outside `all` due to port overlap and external network |

```bash
make up P=vpnbaz
make logs P=vpnbaz
```

### 2. `docker/compose/docker-compose.base.yml` — Service Templates
Defines the base service definitions inherited by other compose files via `extends`:
- `ovpn-template`: Image `ovpn-client:latest`, `NET_ADMIN`, `/dev/net/tun`, sysctls for IP forwarding and source valid mark, ulimits, fast-stop signal (`SIGKILL`), and automated healthchecks.
- `openconnect-template`: Image `openconnect-client:latest`, shares identical network capabilities, sysctls, and healthcheck configurations.

Build base images:
```bash
make                      # ovpn-client:latest, openconnect-client:latest via `docker build --network host` (same as `make build`)
make build-no-cache       # same, ignoring the build cache
make ARGS=...             # extra flags are passed to docker build
make clean                # remove the ovpn-client and openconnect-client images
```

### 3. `bridge` Profile (in `docker-compose.yml`) — Multi-VPN with Macvlan LAN IPs
Deploys VPN containers directly onto your physical local network using Docker's macvlan driver (`profiles: ["bridge"]`). Each container receives a dedicated LAN IP:
- `vpnbaz-bridge`: OpenVPN on LAN IP `192.168.0.120:1080`
- `eliteping-bridge`: OpenVPN on LAN IP `192.168.0.121:1080`
- `tci-bridge`: OpenConnect on LAN IP `192.168.0.110:1080` (also maps port `9090`)

> [!IMPORTANT]
> The `docker-ovpn-vlan` external network must be created before starting this profile. For complete instructions and host communication setup, see [wiki/bridge.md](wiki/bridge.md).

```bash
make up P=bridge
```

### 4. `docker/compose/docker-compose.test.yml` — Authentication-Free Testing
A lightweight test environment (`profiles: ["test", "vpnbaz", "all"]`) with `CREDENTIALS=false` for testing `.ovpn` configurations that use embedded keys/certificates or public endpoints without authentication:

```bash
make up STACK=test P=test
```

---

## Adding More VPN Connections

To add another VPN service, simply define a new block in your compose file extending the appropriate base template and add it to the desired `profiles:` list. The examples below are for the root `docker-compose.yml`; in a file under `docker/compose/`, use `file: docker-compose.base.yml` and `../../configs/...` instead:

### Adding an OpenVPN Service:

```yaml
vpn-nl-socks:
  extends:
    file: docker/compose/docker-compose.base.yml
    service: ovpn-template
  container_name: vpn-nl-socks
  profiles: ["my-vpn", "ovpn", "all"]
  environment:
    - PROXY_PORT=1080
    - VPN_CONFIG=/etc/openvpn/nl-server.ovpn
    # - VPN_PROTO=udp                    # optional: override protocol without duplicating .ovpn files
    # - VPN_EXTRA_ARGS=--verb 4          # optional: extra flags passed directly to openvpn
  ports:
    - "1086:1080"
  volumes:
    - ./configs/my-nl-vpn:/etc/openvpn:ro,z
```

### Adding an OpenConnect Service:

```yaml
vpn-cisco-socks:
  extends:
    file: docker/compose/docker-compose.base.yml
    service: openconnect-template
  container_name: vpn-cisco-socks
  profiles: ["my-vpn", "openconnect", "all"]
  environment:
    - PROXY_PORT=1080
    - VPN_SERVER=cisco.gateway.com
    - VPN_USER=myuser
    - VPN_PASSWORD=mypassword
  ports:
    - "9092:1080"
```

Start the new service:
```bash
make up P=my-vpn S="vpn-nl-socks vpn-cisco-socks"
```

---

## Usage Examples

### Command Line Tools

```bash
# curl (remote DNS resolution)
curl --proxy socks5h://127.0.0.1:1080 https://ipinfo.io

# wget
wget -e use_proxy=yes -e https_proxy=socks5h://127.0.0.1:1080 https://ipinfo.io

# Git over SOCKS5
git config --global http.proxy socks5h://127.0.0.1:1080

# Tools that only speak HTTP proxies can use the same port
export ALL_PROXY="socks5h://127.0.0.1:1080"
export http_proxy="http://127.0.0.1:1080"
export https_proxy="http://127.0.0.1:1080"
```

### Authenticated Proxy Usage

When `PROXY_USER` and `PROXY_PASS` are configured:

```bash
curl --proxy socks5h://proxyuser:secretpass@127.0.0.1:1080 https://ipinfo.io
curl --proxy http://proxyuser:secretpass@127.0.0.1:1080 https://ipinfo.io
```

### Web Browsers (Firefox)

1. Open **Settings** → **General** → **Network Settings**.
2. Select **Manual proxy configuration**.
3. Set **SOCKS Host** to `127.0.0.1` and Port to `1080` (or `9090`).
4. Select **SOCKS v5**.
5. Check **Proxy DNS when using SOCKS v5** to prevent DNS leaks.

Alternatively, set **HTTP Proxy** to the same host and port and check **Also use this proxy for HTTPS**.

### FoxyProxy & ZeroOmega Profiles

Install the browser extension:

- **FoxyProxy**: [Chrome Web Store](https://chromewebstore.google.com/detail/foxyproxy/gcknhkkoolaabfmlnjonogaaifnjlfnp)
- **ZeroOmega** (Proxy SwitchyOmega 3): [Chrome Web Store](https://chromewebstore.google.com/detail/proxy-switchyomega-3-zero/pfnededegaaopdmhkdmcofjmoldfiped)

Both [`configs/FoxyProxy.json`](configs/FoxyProxy.json) and [`configs/ZeroOmega.json`](configs/ZeroOmega.json) provide synced SOCKS5 profiles (remote DNS on) for the local proxy ports (`SNI3939` on `3939`, `V2RayA SOCKS5` on `20170`, `V2RayA Rule SOCKS5` on `20177`, `Hiddify` on `12334`, `Socks1080`–`Socks1085`, `Socks2080`, `Socks3080`, and `Socks4080`).

- **FoxyProxy**: open **Options** → **Import** and import from this URL, or download the file and import it:

  ```text
  https://raw.githubusercontent.com/hesam-init/docker-ovpn-socks/refs/heads/main/configs/FoxyProxy.json
  ```

- **ZeroOmega**: open **Options** → **Import/Export** → **Restore from file** and select the downloaded `configs/ZeroOmega.json` (or fetch it from):

  ```text
  https://raw.githubusercontent.com/hesam-init/docker-ovpn-socks/refs/heads/main/configs/ZeroOmega.json
  ```

Importing replaces your current extension settings, so export a backup first.

### Direct LAN Access (Macvlan)

From any computer, console, or phone connected to the same physical network:

```bash
# Connect directly to container's dedicated LAN IP
curl --proxy socks5://192.168.0.110:1080 https://ipinfo.io
```

---

## Healthchecks & Container Monitoring

Each container inherits automated health monitoring from `docker/compose/docker-compose.base.yml`:

```yaml
healthcheck:
  test: ["CMD", "sh", "-c", "ip link show tun0 && (curl -sf --max-time 5 https://1.1.1.1 > /dev/null || curl -sf --max-time 5 https://cloudflare.com/cdn-cgi/trace > /dev/null)"]
  interval: 30s
  timeout: 10s
  retries: 3
  start_period: 20s
```

### Monitor Container Health

```bash
# View container health status
make ps

# Detailed health check status and logs
docker inspect --format='{{json .State.Health}}' vpnbaz | jq .
```

---

## Management Commands

```bash
# View live logs for all running services
make logs

# View logs of a specific container
docker logs -f vpnbaz
docker logs -f tci-socks

# Restart a specific service
docker compose restart vpnbaz-socks

# Stop all containers
make down

# Rebuild containers after Dockerfile or script changes
make build-no-cache
make up

# Shell access into a container
docker exec -it vpnbaz bash
docker exec -it tci-socks bash
```

---

## Troubleshooting Playbook

### Diagnostic Commands

Run these commands inside the target container to inspect network state:

```bash
# 1. Verify VPN tunnel interface is up and has an IP
docker exec -it vpnbaz ip addr show tun0

# 2. Test outbound connectivity through VPN
docker exec -it vpnbaz curl -sf --max-time 5 https://1.1.1.1

# 3. Verify iptables NAT MASQUERADE rule
docker exec -it vpnbaz iptables -t nat -L -n -v

# 4. Check policy routing rules and Table 128
docker exec -it vpnbaz ip rule show
docker exec -it vpnbaz ip route show table 128

# 5. Check if the gost proxy is running
docker exec -it vpnbaz pgrep -a gost
```

---

### Common Issues & Solutions

#### 1. Proxy connects but traffic has no internet
- **Cause**: Tunnel interface `tun0` is not up, or iptables masquerading failed.
- **Solution**: Check container logs (`docker logs -f <container>`) to see if the VPN handshake succeeded. Verify NAT rules:
  ```bash
  docker exec -it <container> iptables -t nat -L POSTROUTING -n -v
  ```

#### 2. OpenConnect certificate prompt rejected
- **Cause**: The VPN server uses a self-signed, invalid, or expired certificate.
- **Solution**: Ensure `VPN_AUTO_ACCEPT_CERT=true` is set in the container environment. The entrypoint script automatically passes `"yes"` to the certificate trust prompt.

#### 3. Connections from LAN drop, reset, or hang
- **Cause**: Asymmetric routing on multi-homed or macvlan interfaces.
- **Solution**: Verify that Table 128 policy routing was created:
  ```bash
  docker exec -it <container> ip route show table 128
  docker exec -it <container> ip rule show
  ```
  Ensure the container has `sysctls: [net.ipv4.conf.all.src_valid_mark=1]` enabled in compose.

#### 4. Local network addresses routed through VPN
- **Cause**: Missing RFC-1918 bypass routes.
- **Solution**: Verify that bypass routes exist in the container routing table:
  ```bash
  docker exec -it <container> ip route show | grep -E '10\.|172\.|192\.168'
  ```

#### 5. OpenVPN `auth.txt not found` or authentication failure
- **Cause**: File missing, bad volume mount path, or incorrect newline formatting (e.g. Windows CRLF line endings).
- **Solution**: Ensure `auth.txt` has line 1 username and line 2 password with Linux LF line endings:
  ```bash
  dos2unix configs/myvpn/auth.txt
  chmod 600 configs/myvpn/auth.txt
  ```

#### 6. gost proxy not running
- **Cause**: `PROXY_PORT` was set to an empty value (which disables the proxy), or conflicting `PROXY_USER`/`PROXY_PASS` settings.
- **Solution**: Remove the empty `PROXY_PORT=` or set a port (the default is `1080`). If using authentication, ensure both `PROXY_USER` and `PROXY_PASS` are defined. gost logs to the container output, and its command line shows the listener:
  ```bash
  docker logs <container> | grep -i gost
  docker exec -it <container> pgrep -a gost
  ```
  By default (`QUIET_GOST=true`) gost logs only errors, so a quiet log is expected while it works normally. Set `QUIET_GOST=false` to see every connection.

---

## Technical Details

### Startup & Lifecycle Flow

#### OpenVPN Lifecycle:
1. **Entrypoint (`docker/scripts/openvpn-entrypoint.sh`)**:
   - Validates configuration files, paths, and credentials.
   - Captures original default route and gateway (`ORIG_GW`, `ORIG_DEV`, `ORIG_IP`) into `/tmp/proxy-env.sh`.
   - Generates `/tmp/config-runtime.ovpn` with auto-reconnect directives and registers `up /usr/local/bin/tunnel-up.sh`.
   - Launches `openvpn`.
2. **Tunnel Hook (`docker/scripts/tunnel-up.sh`)**:
   - Invoked once `tun0` is established.
   - Applies `iptables` NAT masquerade on `tun0` and enables IP forwarding.
   - Applies Policy-Based Routing (Table 128) for `$ORIG_IP` via `$ORIG_GW`.
   - Adds RFC-1918 bypass routes (`10/8`, `172.16/12`, `192.168/16`).
   - Launches gost in the background: `gost -L "auto://[user:pass@]:PORT?interface=tun0"`.

#### OpenConnect Lifecycle:
1. **Entrypoint (`docker/scripts/openconnect-entrypoint.sh`)**:
   - Validates target server and resolves credentials (from env vars or `auth.txt`).
   - Pre-captures original default gateway (`ORIG_GW`, `ORIG_DEV`, `ORIG_IP`) into `/tmp/proxy-env.sh`.
   - Launches `openconnect` with `--script=/usr/local/bin/openconnect-hook.sh`.
   - Automatically answers `"yes"` to untrusted certificate prompts when `VPN_AUTO_ACCEPT_CERT=true`.
2. **Hook (`docker/scripts/openconnect-hook.sh` -> `docker/scripts/tunnel-up.sh`)**:
   - Runs standard `vpnc-script` to configure routes and DNS.
   - On `connect` and `reconnect` events, triggers `/usr/local/bin/tunnel-up.sh` to apply NAT, Table 128 routing, and launch gost.

---

## Security & Performance

- **File Permissions**: Always set `chmod 600` on credentials files (`auth.txt`). Mount configuration directories read-only (`:ro,z`).
- **Required Capabilities**: Containers require `NET_ADMIN` capability and access to `/dev/net/tun` to configure routes and create interfaces.
- **Resource Footprint**:
  - Memory: ~45–60 MB per container.
  - CPU: Negligible at idle (< 0.1%), scales linearly with cryptographic throughput.
  - Latency: Minimal overhead (~1–3 ms internal routing overhead + remote VPN tunnel latency).

---

## Acknowledgments

- [gost](https://gost.run) - GO Simple Tunnel, HTTP/SOCKS proxy
- [OpenVPN](https://openvpn.net/) - Open-source SSL/TLS VPN solution
- [OpenConnect](https://www.infradead.org/openconnect/) - Multi-protocol VPN client for Cisco AnyConnect, Pulse, and GlobalProtect
- [Alpine Linux](https://alpinelinux.org/) - Small, security-oriented container base OS

---

## License

This project is licensed under the [MIT License](LICENSE) or project default terms.
