#!/bin/ash

set -e

DEFAULT_BASE="https://raw.githubusercontent.com/kqsk/podkop-sub2urltest/main"
BASE="${PODKOP_SUB2URLTEST_BASE:-$DEFAULT_BASE}"
TMP_DIR="/tmp/podkop-sub2urltest-install.$$"
# install root, empty on routers; the tests point it at a temp dir
R="${PODKOP_SUB2URLTEST_ROOT:-}"
# set by "podkop-sub2urltest self-update": no prompt, subscription settings untouched
NONINTERACTIVE="${PODKOP_SUB2URLTEST_NONINTERACTIVE:-0}"

log() {
	printf '%s\n' "$*"
}

die() {
	printf 'error: %s\n' "$*" >&2
	exit 1
}

download() {
	local url="$1"
	local out="$2"

	if command -v uclient-fetch >/dev/null 2>&1; then
		uclient-fetch -q -O "$out" "$url"
	elif command -v wget >/dev/null 2>&1; then
		wget -q -O "$out" "$url"
	elif command -v curl >/dev/null 2>&1; then
		curl -fsSL -o "$out" "$url"
	else
		die "missing downloader: install uclient-fetch, wget, or curl"
	fi

	[ -s "$out" ] || die "empty download: $url"
}

ensure_deps() {
	local missing=""

	command -v jq >/dev/null 2>&1 || missing="$missing jq"
	command -v base64 >/dev/null 2>&1 || missing="$missing coreutils-base64"
	command -v uci >/dev/null 2>&1 || missing="$missing uci"
	command -v curl >/dev/null 2>&1 || missing="$missing curl"
	command -v flock >/dev/null 2>&1 || missing="$missing flock"

	if ! command -v podkop >/dev/null 2>&1; then
		log "Podkop is not installed. Install it first (official installer), then run this again:"
		log "  wget -O /tmp/podkop-install.sh https://raw.githubusercontent.com/itdoginfo/podkop/refs/heads/main/install.sh && sh /tmp/podkop-install.sh"
		exit 1
	fi

	if [ -n "$missing" ]; then
		log "Installing missing dependencies:$missing"
		if command -v apk >/dev/null 2>&1; then
			# OpenWrt 25.x and newer
			apk update
			apk add $missing ca-bundle
		elif command -v opkg >/dev/null 2>&1; then
			opkg update
			opkg install $missing ca-bundle
		fi
	fi

	command -v jq >/dev/null 2>&1 || die "jq is missing"
	command -v base64 >/dev/null 2>&1 || die "base64 is missing"
	command -v uci >/dev/null 2>&1 || die "uci is missing"
	command -v curl >/dev/null 2>&1 || die "curl is missing"
	command -v flock >/dev/null 2>&1 || die "flock is missing"
}

prompt_subscription_url() {
	if [ -n "${SUB_URL:-}" ]; then
		return 0
	fi

	# stdin is the script itself when run as "wget -qO- ... | ash": ask on the terminal
	if ( : </dev/tty ) 2>/dev/null; then
		log ""
		log "Paste subscription URL, or press Enter to configure it later."
		printf 'Subscription URL: '
		read -r SUB_URL </dev/tty || SUB_URL=""
	fi
}

# Replace dst via rename, so a running script keeps reading the old file.
put_file() {
	local src="$1"
	local dst="$2"
	local mode="$3"

	cmp -s "$src" "$dst" && return 0
	mkdir -p "${dst%/*}"
	cp "$src" "$dst.new" && chmod "$mode" "$dst.new" && mv -f "$dst.new" "$dst" || {
		rm -f "$dst.new"
		die "cannot write $dst"
	}
	CHANGED=1
}

install_files() {
	local bin="$R/usr/bin/podkop-sub2urltest"
	local init="$R/etc/init.d/podkop-sub2urltest"
	local conf="$R/etc/config/podkop-sub2urltest"
	local js="$R/www/luci-static/resources/view/podkop-sub2urltest.js"
	local menu="$R/usr/share/luci/menu.d/luci-app-podkop-sub2urltest.json"
	local acl="$R/usr/share/rpcd/acl.d/luci-app-podkop-sub2urltest.json"

	CHANGED=0
	mkdir -p "$TMP_DIR"
	download "$BASE/files/usr/bin/podkop-sub2urltest" "$TMP_DIR/podkop-sub2urltest"
	download "$BASE/files/etc/init.d/podkop-sub2urltest" "$TMP_DIR/podkop-sub2urltest.init"
	download "$BASE/files/etc/config/podkop-sub2urltest" "$TMP_DIR/podkop-sub2urltest.config"
	download "$BASE/files/www/luci-static/resources/view/podkop-sub2urltest.js" "$TMP_DIR/podkop-sub2urltest.js"
	download "$BASE/files/usr/share/luci/menu.d/luci-app-podkop-sub2urltest.json" "$TMP_DIR/menu.json"
	download "$BASE/files/usr/share/rpcd/acl.d/luci-app-podkop-sub2urltest.json" "$TMP_DIR/acl.json"

	ash -n "$TMP_DIR/podkop-sub2urltest"
	ash -n "$TMP_DIR/podkop-sub2urltest.init"
	jq empty "$TMP_DIR/menu.json" "$TMP_DIR/acl.json"

	if [ -f "$bin" ] && ! cmp -s "$TMP_DIR/podkop-sub2urltest" "$bin"; then
		cp "$bin" "$bin.bak"
	fi

	put_file "$TMP_DIR/podkop-sub2urltest" "$bin" 0755
	[ -f "$conf" ] || put_file "$TMP_DIR/podkop-sub2urltest.config" "$conf" 0600
	put_file "$TMP_DIR/podkop-sub2urltest.init" "$init" 0755
	put_file "$TMP_DIR/podkop-sub2urltest.js" "$js" 0644
	put_file "$TMP_DIR/menu.json" "$menu" 0644
	put_file "$TMP_DIR/acl.json" "$acl" 0644

	if [ "$CHANGED" = 1 ] || [ -n "${SUB_URL:-}" ]; then
		cp "$conf" "$conf.bak"
		chmod 0600 "$conf.bak"
	fi

	if [ "$NONINTERACTIVE" != 1 ]; then
		"$init" enable
		"$init" restart
	elif [ "$CHANGED" != 1 ]; then
		return 0
	fi

	"$R/etc/init.d/rpcd" reload 2>/dev/null || "$R/etc/init.d/rpcd" restart 2>/dev/null || true
	rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache 2>/dev/null || true
}

finish_self_update() {
	local init="$R/etc/init.d/podkop-sub2urltest"

	if [ "$CHANGED" != 1 ]; then
		log "no changes"
		return 0
	fi

	if "$init" enabled; then
		"$init" restart
	fi
	log "updated"
}

configure_subscription() {
	if [ -z "${SUB_URL:-}" ]; then
		log ""
		log "Installed. Configure subscription later:"
		log "  uci set podkop-sub2urltest.main.enabled='1'"
		log "  uci set podkop-sub2urltest.main.url='https://provider.example/api/sub/TOKEN'"
		log "  uci commit podkop-sub2urltest"
		log "  podkop-sub2urltest update main"
		log "  /etc/init.d/podkop-sub2urltest restart"
		return 0
	fi

	uci set podkop-sub2urltest.main.enabled='1'
	uci set podkop-sub2urltest.main.url="$SUB_URL"
	uci set podkop-sub2urltest.main.podkop_section="${PODKOP_SECTION:-main}"
	uci set podkop-sub2urltest.main.podkop_mode="${PODKOP_MODE:-urltest}"
	uci set podkop-sub2urltest.main.restart_podkop='1'
	uci commit podkop-sub2urltest

	log "Subscription URL saved. Updating Podkop..."
	/usr/bin/podkop-sub2urltest update main
	/etc/init.d/podkop-sub2urltest restart
	log "Done. Settings: LuCI -> Службы -> Подписки Podkop"
}

case "$BASE" in
	*"YOUR_GITHUB_USER"*)
		die "set PODKOP_SUB2URLTEST_BASE to your raw GitHub URL before publishing this installer"
		;;
esac

# One function call on the last line: when piped ("wget -qO- ... | ash") the
# shell has read the whole script before anything runs, so no command can
# swallow the rest of it from stdin.
main() {
	trap 'rm -rf "$TMP_DIR"' EXIT
	ensure_deps
	if [ "$NONINTERACTIVE" = 1 ]; then
		SUB_URL=""
		install_files
		finish_self_update
	else
		prompt_subscription_url
		install_files
		configure_subscription
	fi
}

main "$@"
