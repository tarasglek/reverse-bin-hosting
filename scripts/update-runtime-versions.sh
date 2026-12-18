#!/bin/sh
# Pins every bundled runtime to its newest release, with the sha256 of each
# download (both architectures), in packaging/runtime-versions.env. A bump is
# then a reviewable diff of versions and hashes. Our own plugin and detector
# only move forward: they are released together with this package.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=$ROOT/packaging/runtime-versions.env
. "$OUT"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT INT TERM

api() { curl -fsSL ${GITHUB_TOKEN:+-H "Authorization: Bearer $GITHUB_TOKEN"} "https://api.github.com/repos/$1"; }
latest() { api "$1/releases/latest" | jq -er .tag_name; }
# newest OLD CANDIDATE: the higher version of the two
newest() { printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1; }
# sha URL: sha256 of a download, or nothing if it does not exist (yet)
sha() { curl -fsSL "$1" -o "$TMP/f" 2>/dev/null && sha256sum "$TMP/f" | cut -d' ' -f1 || true; }
# sums_sha URL: the download's sha256, only if the SHA256SUMS beside it
# lists the same; nothing otherwise, which fails the empty-pin check below.
sums_sha() {
	h=$(sha "$1")
	[ -n "$h" ] && curl -fsSL "${1%/*}/SHA256SUMS" | grep -qx "$h  ${1##*/}" && echo "$h" || true
}

# The Go that builds Caddy and the detector: its stdlib is in both.
go=$(curl -fsSL 'https://go.dev/dl/?mode=json' | jq -er '.[0].version')
caddy=$(latest caddyserver/caddy)
xcaddy=$(latest caddyserver/xcaddy)
# Caddy's own pin lags x/net security fixes; the build takes the latest.
xnet=$(curl -fsSL https://proxy.golang.org/golang.org/x/net/@latest | jq -er .Version)
plugin=$(newest "${CADDY_REVERSE_BIN_PLUGIN#*@}" "$(latest tarasglek/caddy-reverse-bin)")
detector=$(newest "$REVERSE_BIN_DETECTOR_VERSION" "$(latest tarasglek/reverse-bin-detector)")
uv=$(latest astral-sh/uv)
landrun=$(latest zouuup/landrun)
deno=$(latest denoland/deno)
sops=$(latest getsops/sops)
age=$(latest FiloSottile/age)
goaccess=$(api allinurl/goaccess/tags | jq -er '.[0].name')
uproot=$(latest wahyuzero/uproot)
gvx=$(latest tarasglek/gvx) # our fork: run passes SIGTERM to the guest

{
	echo "GOTOOLCHAIN=$go"
	echo "CADDY_VERSION=$caddy"
	echo "XCADDY_VERSION=$xcaddy"
	echo "CADDY_XNET_VERSION=$xnet"
	echo "CADDY_REVERSE_BIN_PLUGIN=github.com/tarasglek/caddy-reverse-bin@$plugin"
	echo "REVERSE_BIN_DETECTOR_VERSION=$detector"
	echo "UV_VERSION=$uv"
	echo "LANDRUN_VERSION=$landrun"
	echo "DENO_VERSION=$deno"
	echo "SOPS_VERSION=$sops"
	echo "AGE_VERSION=$age"
	echo "GOACCESS_VERSION=$goaccess"
	echo "UPROOT_VERSION=$uproot"
	# This fork has no release stream. Bump the source commit and hash together by hand.
	echo "RESOCKET_UPROOT_COMMIT=$RESOCKET_UPROOT_COMMIT"
	echo "RESOCKET_UPROOT_SHA256=$RESOCKET_UPROOT_SHA256"
	echo "GVX_VERSION=$gvx"
	echo "GOACCESS_SHA256=$(sha "https://github.com/allinurl/goaccess/archive/refs/tags/$goaccess.tar.gz")"
	for arch in amd64:x86_64 arm64:aarch64; do
		a=${arch%:*} g=${arch#*:}
		echo "REVERSE_BIN_DETECTOR_SHA256_$a=$(sha "https://github.com/tarasglek/reverse-bin-detector/releases/download/$detector/reverse-bin-detector_linux_$a")"
		echo "UV_SHA256_$a=$(sha "https://github.com/astral-sh/uv/releases/download/$uv/uv-$g-unknown-linux-gnu.tar.gz")"
		echo "LANDRUN_SHA256_$a=$(sha "https://github.com/zouuup/landrun/releases/download/$landrun/landrun-linux-$a")"
		echo "DENO_SHA256_$a=$(sha "https://github.com/denoland/deno/releases/download/$deno/deno-$g-unknown-linux-gnu.zip")"
		echo "SOPS_SHA256_$a=$(sha "https://github.com/getsops/sops/releases/download/$sops/sops-$sops.linux.$a")"
		echo "AGE_SHA256_$a=$(sha "https://github.com/FiloSottile/age/releases/download/$age/age-$age-linux-$a.tar.gz")"
		echo "UPROOT_SHA256_$a=$(sums_sha "https://github.com/wahyuzero/uproot/releases/download/$uproot/uproot-linux-$g")"
		echo "GVX_SHA256_$a=$(sums_sha "https://github.com/tarasglek/gvx/releases/download/$gvx/rungvx-$gvx-linux-$a.tar.gz")"
	done
} > "$TMP/env"
# Only our unreleased detector may lack a hash; anything else empty is a
# failed lookup or a broken URL.
if grep -E '^[A-Za-z0-9_]+=(github.com/[^@]*@)?$' "$TMP/env" | grep -v '^REVERSE_BIN_DETECTOR_SHA256_' >&2; then
	echo "error: empty pins above" >&2
	exit 1
fi
mv "$TMP/env" "$OUT"
cat "$OUT"
