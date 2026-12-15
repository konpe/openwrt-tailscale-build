#!/bin/sh
# Bootstrap installer: run once on the OpenWrt router from a checkout or
# extracted copy of this repository. Review before running.
#
# What it does:
#   - checks prerequisites (external mount, curl, usign, CA bundle)
#   - backs up the current init script and UCI config
#   - installs the custom init script, updater and public key
#   - adds UCI update settings, cron entry and sysupgrade keep-list
#   - pins the apk tailscale package version so apk upgrade cannot
#     overwrite the external binary through the symlinks
#   - points /usr/sbin/tailscale{,d} at the external binary and runs
#     the first update (--force) to download and start it
# On failure it restores the original init script and symlinks.
set -eu

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BASE=/mnt/external/tailscale
BACKUP_DIR="$BASE/backup-$(date +%Y%m%d-%H%M%S)"
SUCCESS=0
INIT_CHANGED=0
SYMLINKS_CHANGED=0

restore_on_failure() {
	# Only undo what was actually changed. In particular, removing
	# /usr/sbin/tailscaled before the symlinks were replaced would
	# whiteout the ROM-baked apk binary in the overlay.
	if [ "$SUCCESS" != 1 ] && { [ "$INIT_CHANGED" = 1 ] || [ "$SYMLINKS_CHANGED" = 1 ]; }; then
		echo "install failed; restoring original init script and symlinks" >&2
		if [ "$INIT_CHANGED" = 1 ] && [ -f "$BACKUP_DIR/tailscale.init" ]; then
			cp "$BACKUP_DIR/tailscale.init" /etc/init.d/tailscale
		fi
		if [ "$SYMLINKS_CHANGED" = 1 ]; then
			rm -f /usr/sbin/tailscaled
			ln -sf tailscaled /usr/sbin/tailscale
		fi
		/etc/init.d/tailscale restart || true
	fi
}
trap restore_on_failure EXIT

# --- prerequisites ---------------------------------------------------------
mount | grep -q ' on /mnt/external ' || {
	echo "/mnt/external is not mounted" >&2; exit 1; }
command -v curl >/dev/null || { echo "curl is required" >&2; exit 1; }
command -v usign >/dev/null || { echo "usign is required" >&2; exit 1; }
if ! curl -fsSI -m 15 https://github.com >/dev/null 2>&1; then
	echo "HTTPS check failed; installing ca-bundle"
	apk add ca-bundle
	curl -fsSI -m 15 https://github.com >/dev/null
fi
[ -f "$REPO_DIR/keys/update.pub" ] || {
	echo "keys/update.pub not found in $REPO_DIR" >&2; exit 1; }
grep -q '^untrusted comment:' "$REPO_DIR/keys/update.pub" || {
	echo "keys/update.pub is still the placeholder; generate a key first" >&2; exit 1; }

# --- backup ------------------------------------------------------------------
mkdir -p "$BACKUP_DIR" "$BASE/versions" "$BASE/update-state"
cp /etc/init.d/tailscale "$BACKUP_DIR/tailscale.init" 2>/dev/null || true
cp /etc/config/tailscale "$BACKUP_DIR/tailscale.config" 2>/dev/null || true
echo "backup: $BACKUP_DIR"

# --- install files -------------------------------------------------------------
INIT_CHANGED=1
cp "$REPO_DIR/router/tailscale.init" /etc/init.d/tailscale
chmod 755 /etc/init.d/tailscale
cp "$REPO_DIR/router/tailscale-update" /usr/sbin/tailscale-update
chmod 755 /usr/sbin/tailscale-update
mkdir -p /etc/tailscale/update-keys
cp "$REPO_DIR/keys/update.pub" /etc/tailscale/update-keys/update.pub

# --- UCI update settings (only if not already present) -------------------------
if ! uci -q get tailscale.update >/dev/null; then
	uci set tailscale.update=update
	uci set tailscale.update.repo='konpe/openwrt-tailscale-build'
	uci set tailscale.update.target='arm64'
	uci set tailscale.update.auto='1'
	uci set tailscale.update.soak_days='3'
	uci commit tailscale
fi

# --- sysupgrade keep-list --------------------------------------------------------
while read -r line; do
	case "$line" in ''|'#'*) continue ;; esac
	grep -qx "$line" /etc/sysupgrade.conf 2>/dev/null || echo "$line" >> /etc/sysupgrade.conf
done < "$REPO_DIR/router/sysupgrade.conf.add"

# --- cron (daily 04:17) ------------------------------------------------------------
CRON_LINE='17 4 * * * /usr/sbin/tailscale-update'
touch /etc/crontabs/root
grep -qxF "$CRON_LINE" /etc/crontabs/root || echo "$CRON_LINE" >> /etc/crontabs/root
/etc/init.d/cron enable
/etc/init.d/cron restart

# --- pin apk package so apk upgrade cannot clobber the symlinks -------------------
PKG_VERSION="$(apk list -I tailscale 2>/dev/null | sed -n 's/^tailscale-\([^ ]*\).*/\1/p' | head -1)"
if [ -n "$PKG_VERSION" ]; then
	echo "pinning apk package tailscale=$PKG_VERSION"
	apk add "tailscale=$PKG_VERSION"
fi

# --- symlinks + first download ------------------------------------------------------
SYMLINKS_CHANGED=1
ln -sf "$BASE/current/tailscale.combined" /usr/sbin/tailscaled
ln -sf "$BASE/current/tailscale.combined" /usr/sbin/tailscale
/etc/init.d/tailscale enable

/usr/sbin/tailscale-update --force

SUCCESS=1
echo
echo "installed. verify with:"
echo "  tailscale version"
echo "  tailscale status"
echo "  /usr/sbin/tailscale-update --check"
