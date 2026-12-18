#!/bin/sh
# Downloads the runtimes pinned in packaging/runtime-versions.env into build/,
# each checked against its pinned sha256 every time, cache hit or not.
# DETECTOR_SRC=DIR builds the detector from a local checkout instead.
# Targets DEB_HOST_ARCH (dpkg-buildpackage -a cross-builds), else this host.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$ROOT/packaging/runtime-versions.env"
case ${DEB_HOST_ARCH:-$(uname -m)} in
x86_64 | amd64) A=amd64 G=x86_64 ;;
aarch64 | arm64) A=arm64 G=aarch64 ;;
*) echo "unsupported architecture: ${DEB_HOST_ARCH:-$(uname -m)}" >&2; exit 1 ;;
esac
# A cross build: goaccess's configure needs the target triplet.
host=
if [ -n "${DEB_HOST_GNU_TYPE:-}" ] && [ "$DEB_HOST_GNU_TYPE" != "${DEB_BUILD_GNU_TYPE:-}" ]; then
	host=--host=$DEB_HOST_GNU_TYPE
fi
CACHE=${RUNTIME_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/reverse-bin-hosting/runtimes}
B=$ROOT/build
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT INT TERM
mkdir -p "$B" "$CACHE"

# pin NAME: the sha256 pinned for NAME on this architecture (or for all).
pin() { eval "printf %s \"\${${1}_SHA256_$A:-\${${1}_SHA256:-}}\""; }

# get URL SHA256: sets f to a verified copy of URL, cached by its hash.
get() {
	[ -n "$2" ] || { echo "error: no sha256 pinned for $1" >&2; exit 1; }
	f=$CACHE/$2
	if [ ! -f "$f" ]; then
		echo "fetch $1" >&2
		t=$(mktemp "$CACHE/.fetch.XXXXXX")
		curl -fsSL "$1" -o "$t" || { rm -f "$t"; exit 1; }
		mv "$t" "$f"
	fi
	echo "$2  $f" | sha256sum -c --quiet - || { rm -f "$f"; echo "error: $1 does not match its pinned sha256" >&2; exit 1; }
}

gh=https://github.com
get "$gh/astral-sh/uv/releases/download/$UV_VERSION/uv-$G-unknown-linux-gnu.tar.gz" "$(pin UV)"
tar -xzf "$f" -O "uv-$G-unknown-linux-gnu/uv" > "$B/uv"
get "$gh/zouuup/landrun/releases/download/$LANDRUN_VERSION/landrun-linux-$A" "$(pin LANDRUN)"
cp "$f" "$B/landrun"
get "$gh/denoland/deno/releases/download/$DENO_VERSION/deno-$G-unknown-linux-gnu.zip" "$(pin DENO)"
unzip -qo "$f" deno -d "$B"
get "$gh/getsops/sops/releases/download/$SOPS_VERSION/sops-$SOPS_VERSION.linux.$A" "$(pin SOPS)"
cp "$f" "$B/sops"
get "$gh/FiloSottile/age/releases/download/$AGE_VERSION/age-$AGE_VERSION-linux-$A.tar.gz" "$(pin AGE)"
tar -xzf "$f" -O age/age-keygen > "$B/age-keygen"
get "$gh/wahyuzero/uproot/releases/download/$UPROOT_VERSION/uproot-linux-$G" "$(pin UPROOT)"
cp "$f" "$B/uproot"

# resocket-uproot: build the pinned fork (same GitHub owner as the plugin).
owner=${CADDY_REVERSE_BIN_PLUGIN#github.com/}
get "https://codeload.github.com/${owner%%/*}/uproot/tar.gz/$RESOCKET_UPROOT_COMMIT" "$RESOCKET_UPROOT_SHA256"
mkdir "$TMP/resocket-uproot"
tar -xzf "$f" -C "$TMP/resocket-uproot" --strip-components=1
# arm64 must inline atomics: this freestanding binary has no compiler runtime.
cc=clang
[ "$A" != arm64 ] || cc='clang -mno-outline-atomics'
make -C "$TMP/resocket-uproot" ARCH="$G" CC="$cc" LD=lld
install -m 0755 "$TMP/resocket-uproot/uproot" "$B/resocket-uproot"
install -m 0644 "$TMP/resocket-uproot/LICENSE" "$B/resocket-uproot.LICENSE"

# Our fork: rungvx run passes SIGTERM to the guest (gfire-sigs/gvx kills it).
get "$gh/tarasglek/gvx/releases/download/$GVX_VERSION/rungvx-$GVX_VERSION-linux-$A.tar.gz" "$(pin GVX)"
tar -xzf "$f" -O "rungvx-$GVX_VERSION-linux-$A/rungvx" > "$B/rungvx"
if [ -n "${DETECTOR_SRC:-}" ]; then
	(cd "$DETECTOR_SRC" && CGO_ENABLED=0 GOOS=linux GOARCH=$A go build -ldflags "-X main.version=${REVERSE_BIN_DETECTOR_VERSION#v}" -o "$B/reverse-bin-detector" .)
else
	get "$gh/tarasglek/reverse-bin-detector/releases/download/$REVERSE_BIN_DETECTOR_VERSION/reverse-bin-detector_linux_$A" "$(pin REVERSE_BIN_DETECTOR)"
	cp "$f" "$B/reverse-bin-detector"
fi

# goaccess: built from its verified source archive; the build is cached
# under the archive's hash. Minimal features for HTML/WebSocket use.
get "$gh/allinurl/goaccess/archive/refs/tags/$GOACCESS_VERSION.tar.gz" "$GOACCESS_SHA256"
if [ ! -x "$CACHE/goaccess-$GOACCESS_SHA256-$A" ]; then
	tar -xzf "$f" -C "$TMP" --strip-components=1
	(cd "$TMP" && autoreconf -fi && ./configure $host --prefix=/usr --disable-debug --disable-utf8 \
		--without-openssl --without-zlib --disable-geoip &&
		# A cross build runs bin2c here, so it is built for this host.
		{ [ -z "$host" ] || make bin2c CC=cc CFLAGS=-O2 LDFLAGS= LIBS=; } && make -j"$(nproc)")
	cp "$TMP/goaccess" "$CACHE/goaccess-$GOACCESS_SHA256-$A"
fi
cp "$CACHE/goaccess-$GOACCESS_SHA256-$A" "$B/goaccess"
chmod 0755 "$B"/uv "$B"/landrun "$B"/deno "$B"/sops "$B"/age-keygen "$B"/reverse-bin-detector "$B"/goaccess "$B"/uproot "$B"/rungvx
