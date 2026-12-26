#!/bin/sh
# Non-interactive installer against a temp root with stubbed router commands.
set -eu

REPO="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/src" "$T/root/etc/init.d"
cp -r "$REPO/files" "$T/src/files"

stub() {
	printf '#!/bin/sh\n%s\n' "$2" > "$T/bin/$1"
	chmod +x "$T/bin/$1"
}
for c in podkop uci curl flock jq; do stub "$c" 'exit 0'; done
# bash, not dash: dash rejects the valid ash redirect "1000>&-"
stub ash 'exec bash "$@"'
# uclient-fetch -q -O OUT URL
stub uclient-fetch 'cp "${4#file://}" "$3"'
# the init script the installer calls, served as part of the "repo"
printf '#!/bin/sh\necho "$1" >> "%s"\n' "$T/init.log" > "$T/src/files/etc/init.d/podkop-sub2urltest"

run() {
	PATH="$T/bin:$PATH" PODKOP_SUB2URLTEST_ROOT="$T/root" PODKOP_SUB2URLTEST_NONINTERACTIVE=1 \
		PODKOP_SUB2URLTEST_BASE="file://$T/src" sh "$REPO/remote-install.sh" </dev/null
}
snapshot() {
	find "$T/root" -type f -exec ls -li --time-style=full-iso {} + | sort
}
fail() {
	echo "FAIL: $*" >&2
	exit 1
}
bin="$T/root/usr/bin/podkop-sub2urltest"

run >/dev/null
cmp -s "$bin" "$T/src/files/usr/bin/podkop-sub2urltest" || fail "first run did not install"

before="$(snapshot)"
: > "$T/init.log"
[ "$(run)" = "no changes" ] || fail "unchanged run reported a change"
[ "$(snapshot)" = "$before" ] || fail "unchanged run touched files"
[ ! -s "$T/init.log" ] || fail "unchanged run called the init script"

# new binary plus a broken last download: nothing may be replaced
echo "# new version" >> "$T/src/files/usr/bin/podkop-sub2urltest"
acl="$T/src/files/usr/share/rpcd/acl.d/luci-app-podkop-sub2urltest.json"
cp "$acl" "$T/acl.ok"
: > "$acl"
if run >/dev/null 2>&1; then fail "empty download accepted"; fi
[ "$(snapshot)" = "$before" ] || fail "empty download replaced files"
rm "$acl"
if run >/dev/null 2>&1; then fail "failed download accepted"; fi
[ "$(snapshot)" = "$before" ] || fail "failed download replaced files"
cp "$T/acl.ok" "$acl"
echo 'if' > "$T/src/files/etc/init.d/podkop-sub2urltest.broken"
cp "$T/src/files/etc/init.d/podkop-sub2urltest" "$T/init.ok"
cp "$T/src/files/etc/init.d/podkop-sub2urltest.broken" "$T/src/files/etc/init.d/podkop-sub2urltest"
if run >/dev/null 2>&1; then fail "syntax error accepted"; fi
[ "$(snapshot)" = "$before" ] || fail "syntax error replaced files"
cp "$T/init.ok" "$T/src/files/etc/init.d/podkop-sub2urltest"

[ "$(run)" = "updated" ] || fail "real update not reported"
cmp -s "$bin" "$T/src/files/usr/bin/podkop-sub2urltest" || fail "update not installed"
[ -f "$bin.bak" ] || fail "no backup"
[ "$(find "$T/root" -name '*.bak*' | wc -l)" -eq 2 ] || fail "expected one .bak each for binary and config"
grep -qx restart "$T/init.log" || fail "no restart after update"

echo "OK"
