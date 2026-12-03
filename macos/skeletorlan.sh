#!/bin/bash
# One run of the skeletorlan LaunchDaemon (wireguard.nix), scheduled by launchd
# every minute: keep the ULA-only tunnel to the house up on a roaming laptop,
# independent of the WireGuard GUI app and of any commercial VPN.
#
# wg-quick ignores the unit in the config's filename on Darwin, so the kernel
# picks the utun number; this run finds the tunnel by the server key it carries.
# The interface outlives the run because the daemon sets AbandonProcessGroup.
#
# No `DNS =`: /etc/resolver/lan is installed separately, so only .lan lookups
# go to mon and global DNS stays with the other VPN.
#
# wg-quick resolves the endpoint hostname every time it applies the config, so
# a moved house address needs no refresh of its own: the stale-handshake
# restart below re-resolves it as a side effect.

set -o errexit -o nounset -o pipefail

readonly state_dir='/var/run/skeletorlan'
# The basename is ignored when bringing up; the kernel picks the unit.
readonly up_conf="$state_dir/tunnel.conf"
readonly server_public_key='p/K5jCfbZEITmKIsmhPkacL8EQIPsmd/4GiKBGHR8EU='
readonly endpoint_host='vpn.drasa.eu'
readonly endpoint_port=51820
readonly address='fd42:6d6f:6e00:1::2/64'
readonly allowed_ips='fd42:6d6f:6e00::/64, fd42:6d6f:6e00:1::/64'
readonly keepalive=25
readonly mtu=1420

# The checkout the daemon reads ciphertext from: the same path as
# pull_nix_config in macos/configuration.nix.
readonly repo_root='/Users/kon/repos/nixos_configs'
# kage's age key: sops' default on macOS is under Application Support, not
# /var/lib/sops-nix/key.txt as on the Linux hosts. root can read kon's 0600 file.
readonly age_key_file='/Users/kon/Library/Application Support/sops/age/keys.txt'

# WireGuard rekeys a session 120 s in, so a healthy tunnel's last handshake is
# never older than that; 180 s leaves room for one missed rekey and still
# notices a wedged tunnel within a couple of runs.
readonly stale_seconds=180

log() {
	printf '%s %s\n' "$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" >&2
}

sops_extract() {
	local file=$1 path=$2
	SOPS_AGE_KEY_FILE=$age_key_file sops --decrypt --extract "$path" "$file"
}

render_config() {
	local path=$1 priv psk
	priv=$(sops_extract "$repo_root/secrets/kage.json" '["skeletor_lan_vpn_kage_privkey"]')
	psk=$(sops_extract "$repo_root/secrets/shared.json" '["skeletor_vpn_psk"]')
	mkdir -p "$state_dir"
	(
		umask 077
		cat >"$path" <<EOF
[Interface]
PrivateKey = $priv
Address = $address
MTU = $mtu

[Peer]
PublicKey = $server_public_key
PresharedKey = $psk
Endpoint = $endpoint_host:$endpoint_port
AllowedIPs = $allowed_ips
PersistentKeepalive = $keepalive
EOF
	)
}

# The unit is not ours to choose, but another WireGuard implementation could
# still be present; only an interface carrying our server is ours.
is_ours() {
	wg show "$1" peers 2>/dev/null | grep -qxF -- "$server_public_key"
}

find_ours() {
	local names name
	names=$(wg show interfaces 2>/dev/null) || return 1
	for name in $names; do
		if is_ours "$name"; then
			printf '%s' "$name"
			return 0
		fi
	done
	return 1
}

bring_up() {
	render_config "$up_conf"
	log 'up (kernel picks the utun)'
	wg-quick up "$up_conf"
}

stop() {
	local name=$1
	render_config "$state_dir/$name.conf"
	wg-quick down "$state_dir/$name.conf" >/dev/null 2>&1 || true
	if wg show "$name" >/dev/null 2>&1; then
		# wg-quick down left it behind. The interface lives in the
		# abandoned wireguard-go, so ending that process removes it.
		pkill -f '^wireguard-go utun$' || true
	fi
	log "down $name"
}

now=$(/bin/date +%s)
ours=$(find_ours) || true
if [[ -z $ours ]]; then
	log 'no tunnel up; bringing one up'
	bring_up
	exit 0
fi

handshake=$(wg show "$ours" latest-handshakes 2>/dev/null |
	awk -v key="$server_public_key" '$1 == key { print $2; exit }') || handshake=

# Never handshaked counts as now: the up config's mtime is when the tunnel came
# up, so an unreachable endpoint does not cause a restart every minute.
since=${handshake:-0}
if ((since == 0)); then
	since=$(/usr/bin/stat -f %m "$up_conf" 2>/dev/null || printf '%s' "$now")
fi

if ((now - since > stale_seconds)); then
	log "no handshake on $ours for $((now - since))s; restarting"
	stop "$ours"
	bring_up
fi
