#!/usr/bin/env sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
. "$ROOT/packaging/runtime-versions.env"

OS=linux
ARCH=$(uname -m)
case "$ARCH" in
  x86_64|amd64) GOARCH=amd64; GNU_ARCH=x86_64 ;;
  aarch64|arm64) GOARCH=arm64; GNU_ARCH=aarch64 ;;
  *) echo "unsupported architecture: $ARCH" >&2; exit 1 ;;
esac

CACHE_DIR=${RUNTIME_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/reverse-bin-hosting/runtimes}
BUILD_DIR="$ROOT/build"
TMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/reverse-bin-runtimes.XXXXXX")
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT INT TERM

mkdir -p "$BUILD_DIR" "$CACHE_DIR"

# fetch URL OUT downloads URL to OUT unless OUT exists. A GitHub release
# asset must match the sha256 digest GitHub records for it, so a corrupted
# or swapped download fails the build. Other URLs (source archives) have no
# recorded digest.
fetch() {
  url=$1
  out=$2
  if [ -s "$out" ]; then
    echo "cache hit $out" >&2
    return 0
  fi
  mkdir -p "$(dirname -- "$out")"
  tmp="$out.tmp.$$"
  echo "fetch $url" >&2
  curl -fsSL "$url" -o "$tmp"
  case $url in
    https://github.com/*/releases/download/*)
      digest=$(release_digest "$url") || { rm -f "$tmp"; return 1; }
      echo "$digest  $tmp" | sha256sum -c --quiet - || {
        rm -f "$tmp"
        echo "error: $url does not match GitHub's sha256 $digest" >&2
        return 1
      }
      ;;
  esac
  mv "$tmp" "$out"
}

# release_digest URL prints the sha256 GitHub records for a release asset URL.
release_digest() {
  path=${1#https://github.com/}
  repo=${path%%/releases/download/*}
  rest=${path#*/releases/download/}
  curl -fsSL ${GITHUB_TOKEN:+-H "Authorization: Bearer $GITHUB_TOKEN"} \
    "https://api.github.com/repos/$repo/releases/tags/${rest%/*}" |
    python3 -c '
import json, sys
name = sys.argv[1]
for asset in json.load(sys.stdin)["assets"]:
    if asset["name"] == name and (asset.get("digest") or "").startswith("sha256:"):
        print(asset["digest"][len("sha256:"):])
        sys.exit(0)
sys.exit(f"error: no sha256 digest for release asset {name}")
' "${rest##*/}"
}


install_cached() {
  src=$1
  name=$2
  install -m 0755 "$src" "$BUILD_DIR/$name"
}

# uv
UV_TAG="${UV_VERSION#v}"
UV_KEY="uv/${UV_TAG}/${OS}-${GOARCH}"
UV_BIN="$CACHE_DIR/$UV_KEY/uv"
if [ ! -x "$UV_BIN" ]; then
  UV_TAR="$CACHE_DIR/$UV_KEY/uv.tar.gz"
  fetch "https://github.com/astral-sh/uv/releases/download/${UV_TAG}/uv-${GNU_ARCH}-unknown-linux-gnu.tar.gz" "$UV_TAR"
  rm -rf "$TMP_DIR/uv"
  mkdir -p "$TMP_DIR/uv"
  tar -xzf "$UV_TAR" -C "$TMP_DIR/uv"
  install -m 0755 "$TMP_DIR/uv/uv-${GNU_ARCH}-unknown-linux-gnu/uv" "$UV_BIN"
fi
install_cached "$UV_BIN" uv

# landrun: upstream release binary.
# Own cache dir: older caches hold source builds under landrun/.
LANDRUN_BIN="$CACHE_DIR/landrun-release/${LANDRUN_VERSION}/${OS}-${GOARCH}/landrun"
if [ ! -x "$LANDRUN_BIN" ]; then
  fetch "https://github.com/zouuup/landrun/releases/download/${LANDRUN_VERSION}/landrun-${OS}-${GOARCH}" "$LANDRUN_BIN"
  chmod 0755 "$LANDRUN_BIN"
fi
install_cached "$LANDRUN_BIN" landrun

# reverse-bin-detector: the published release binary, or with
# DETECTOR_SRC=DIR a build of a local checkout (validation builds).
DETECTOR_KEY="reverse-bin-detector/${REVERSE_BIN_DETECTOR_VERSION}/${OS}-${GOARCH}"
DETECTOR_BIN="$CACHE_DIR/$DETECTOR_KEY/reverse-bin-detector"
if [ -n "${DETECTOR_SRC:-}" ]; then
  DETECTOR_BIN="$TMP_DIR/reverse-bin-detector"
  (cd "$DETECTOR_SRC" && CGO_ENABLED=0 go build -ldflags "-X main.version=${REVERSE_BIN_DETECTOR_VERSION#v}" -o "$DETECTOR_BIN" .)
elif [ ! -x "$DETECTOR_BIN" ]; then
  DETECTOR_ASSET="reverse-bin-detector_${OS}_${GOARCH}"
  DETECTOR_DIR="$CACHE_DIR/$DETECTOR_KEY"
  mkdir -p "$DETECTOR_DIR"
  fetch "https://github.com/tarasglek/reverse-bin-detector/releases/download/${REVERSE_BIN_DETECTOR_VERSION}/${DETECTOR_ASSET}" "$DETECTOR_DIR/$DETECTOR_ASSET"
  install -m 0755 "$DETECTOR_DIR/$DETECTOR_ASSET" "$DETECTOR_BIN"
fi
install_cached "$DETECTOR_BIN" reverse-bin-detector

# deno
DENO_KEY="deno/${DENO_VERSION}/${OS}-${GOARCH}"
DENO_BIN="$CACHE_DIR/$DENO_KEY/deno"
if [ ! -x "$DENO_BIN" ]; then
  DENO_ZIP="$CACHE_DIR/$DENO_KEY/deno.zip"
  fetch "https://github.com/denoland/deno/releases/download/${DENO_VERSION}/deno-${GNU_ARCH}-unknown-linux-gnu.zip" "$DENO_ZIP"
  rm -rf "$TMP_DIR/deno"
  mkdir -p "$TMP_DIR/deno"
  ( cd "$TMP_DIR/deno" && unzip -q "$DENO_ZIP" deno )
  install -m 0755 "$TMP_DIR/deno/deno" "$DENO_BIN"
fi
install_cached "$DENO_BIN" deno

# sops
SOPS_KEY="sops/${SOPS_VERSION}/${OS}-${GOARCH}"
SOPS_BIN="$CACHE_DIR/$SOPS_KEY/sops"
if [ ! -x "$SOPS_BIN" ]; then
  fetch "https://github.com/getsops/sops/releases/download/${SOPS_VERSION}/sops-${SOPS_VERSION}.linux.${GOARCH}" "$SOPS_BIN"
  chmod 0755 "$SOPS_BIN"
fi
install_cached "$SOPS_BIN" sops

# age and age-keygen
AGE_KEY="age/${AGE_VERSION}/${OS}-${GOARCH}"
AGE_BIN="$CACHE_DIR/$AGE_KEY/age"
AGE_KEYGEN_BIN="$CACHE_DIR/$AGE_KEY/age-keygen"
if [ ! -x "$AGE_BIN" ] || [ ! -x "$AGE_KEYGEN_BIN" ]; then
  AGE_TAR="$CACHE_DIR/$AGE_KEY/age.tar.gz"
  fetch "https://github.com/FiloSottile/age/releases/download/${AGE_VERSION}/age-${AGE_VERSION}-linux-${GOARCH}.tar.gz" "$AGE_TAR"
  rm -rf "$TMP_DIR/age"
  mkdir -p "$TMP_DIR/age"
  tar -xzf "$AGE_TAR" -C "$TMP_DIR/age"
  install -m 0755 "$TMP_DIR/age/age/age" "$AGE_BIN"
  install -m 0755 "$TMP_DIR/age/age/age-keygen" "$AGE_KEYGEN_BIN"
fi
install_cached "$AGE_BIN" age
install_cached "$AGE_KEYGEN_BIN" age-keygen

# goaccess: build pinned source locally. Keep features minimal for HTML/WebSocket use.
GOACCESS_KEY="goaccess/${GOACCESS_VERSION}/${OS}-${GOARCH}"
GOACCESS_BIN="$CACHE_DIR/$GOACCESS_KEY/goaccess"
if [ ! -x "$GOACCESS_BIN" ]; then
  GOACCESS_DIR="$CACHE_DIR/$GOACCESS_KEY"
  GOACCESS_TAR="$GOACCESS_DIR/goaccess.tar.gz"
  mkdir -p "$GOACCESS_DIR"
  fetch "https://github.com/allinurl/goaccess/archive/refs/tags/${GOACCESS_VERSION}.tar.gz" "$GOACCESS_TAR"
  rm -rf "$TMP_DIR/goaccess"
  mkdir -p "$TMP_DIR/goaccess"
  tar -xzf "$GOACCESS_TAR" -C "$TMP_DIR/goaccess" --strip-components=1
  (
    cd "$TMP_DIR/goaccess"
    autoreconf -fiv
    ./configure --prefix=/usr --disable-debug --disable-utf8 --without-openssl --without-zlib --disable-geoip
    make -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf 1)"
  )
  install -m 0755 "$TMP_DIR/goaccess/goaccess" "$GOACCESS_BIN"
fi
install_cached "$GOACCESS_BIN" goaccess

"$ROOT/scripts/update-runtime-versions.sh" --check "$BUILD_DIR"
