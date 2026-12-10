#!/usr/bin/env bash
set -Eeuo pipefail

# shellcheck source=lib/common.sh
source /usr/local/lib/vpn-socks/common.sh

# ─── Configuration ────────────────────────────────────────────────────────────
CREDENTIALS=${CREDENTIALS:-true}
RUNTIME_CONFIG=/tmp/config-runtime.ovpn
AUTH_FILE=${AUTH_FILE:-/etc/openvpn/auth.txt}
VPN_CONFIG=${VPN_CONFIG:-/etc/openvpn/config.ovpn}
VPN_PROTO=${VPN_PROTO:-}
VPN_EXTRA_ARGS=${VPN_EXTRA_ARGS:-}

PROXY_PORT=${PROXY_PORT-1080}
PROXY_USER=${PROXY_USER:-}
PROXY_PASS=${PROXY_PASS:-}
QUIET_GOST=${QUIET_GOST:-true}

# ─── Steps ────────────────────────────────────────────────────────────────────
validate_config() {
	cd /etc/openvpn || die "VPN config directory not found"
	[[ -f $VPN_CONFIG ]] || die "$VPN_CONFIG not found"

	if [[ $CREDENTIALS == true ]]; then
		[[ -f $AUTH_FILE ]] || die "$AUTH_FILE not found"

		local -a lines
		mapfile -t lines <"$AUTH_FILE"
		local user=${lines[0]:-} pass=${lines[1]:-}
		if [[ -z ${user//$'\r'/} || -z ${pass//$'\r'/} ]]; then
			die "Invalid $AUTH_FILE: expected username on line 1 and password on line 2"
		fi
	fi

	case ${VPN_PROTO,,} in
	'') ;;
	udp | udp4 | udp6 | tcp | tcp4 | tcp6 | tcp-client | tcp4-client | tcp6-client)
		VPN_PROTO=${VPN_PROTO,,}
		;;
	*)
		die "Invalid VPN_PROTO='$VPN_PROTO' (expected udp, udp4, udp6, tcp, tcp4, tcp6, tcp-client, tcp4-client or tcp6-client)"
		;;
	esac

	validate_proxy_env
}

build_runtime_config() {
	log "Preparing OpenVPN configuration..."
	if [[ -n $VPN_PROTO ]]; then
		log "Overriding OpenVPN protocol to: $VPN_PROTO"
		{
			printf 'proto %s\n' "$VPN_PROTO"
			awk -v proto="$VPN_PROTO" '
				{
					sub(/\r$/, "")
				}
				!in_blob && /^[[:space:]]*<[a-zA-Z0-9_-]+>[[:space:]]*$/ {
					tag = tolower($0)
					gsub(/^[[:space:]]*<|>[[:space:]]*$/, "", tag)
					if (tag != "connection") {
						in_blob = tag
					}
					print
					next
				}
				in_blob {
					if (tolower($0) ~ "^[[:space:]]*</" in_blob ">[[:space:]]*$") {
						in_blob = ""
					}
					print
					next
				}
				$1 == "proto" || $1 == "proto-force" {
					next
				}
				proto ~ /^tcp/ && $1 == "explicit-exit-notify" {
					next
				}
				$1 == "remote" && NF >= 4 && tolower($4) ~ /^(udp|udp4|udp6|tcp|tcp4|tcp6|tcp-client|tcp4-client|tcp6-client)$/ {
					print $1, $2, $3
					next
				}
				{
					print
				}
			' "$VPN_CONFIG"
		} >"$RUNTIME_CONFIG"
	else
		cat "$VPN_CONFIG" >"$RUNTIME_CONFIG"
	fi
	cat >>"$RUNTIME_CONFIG" <<EOF

# Auto-reconnect directives
persist-key
persist-tun
resolv-retry infinite
ping-restart 120
connect-retry 5
connect-retry-max 10

mute-replay-warnings

script-security 2
up /usr/local/bin/tunnel-up.sh
EOF
}

start_openvpn() {
	if [[ -n $PROXY_PORT ]]; then
		log "OpenVPN + gost HTTP/SOCKS5 proxy will start on :${PROXY_PORT} once tunnel is up"
	else
		log "OpenVPN starting (no proxy configured)"
	fi

	# OpenVPN sends its build platform as IV_PLAT; it can't be overridden
	log "Connecting to OpenVPN server (reported OS: linux)..."

	local -a args=(--config "$RUNTIME_CONFIG")
	if [[ $CREDENTIALS == true ]]; then
		args+=(--auth-user-pass "$AUTH_FILE")
	fi
	if [[ -n $VPN_EXTRA_ARGS ]]; then
		log "Extra OpenVPN args: $VPN_EXTRA_ARGS"
		local -a extra
		read -ra extra <<<"$VPN_EXTRA_ARGS"
		args+=("${extra[@]}")
	fi

	exec openvpn "${args[@]}"
}

# ─── Main ─────────────────────────────────────────────────────────────────────
main() {
	validate_config
	capture_orig_route
	save_proxy_env
	build_runtime_config
	start_openvpn
}

main "$@"
