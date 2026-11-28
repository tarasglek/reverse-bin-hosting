#!/usr/bin/env sh
set -eu

# Usage: update-runtime-versions.sh            pin every runtime to its latest release
#        update-runtime-versions.sh --check DIR  fail unless DIR's binaries match the pins
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT="$ROOT/packaging/runtime-versions.env"

if [ "${1:-}" = --check ]; then
  . "$OUT"
  BIN_DIR=$2
  fail=0

  need_file() {
    name=$1
    if [ ! -x "$BIN_DIR/$name" ]; then
      echo "missing executable: $BIN_DIR/$name" >&2
      fail=1
      return 1
    fi
  }

  check_eq() {
    name=$1
    got=$2
    want=$3
    if [ "$got" != "$want" ]; then
      echo "$name version mismatch: got $got, want $want" >&2
      fail=1
    fi
  }

  for name in uv landrun reverse-bin-detector deno sops age age-keygen goaccess; do
    need_file "$name" || true
  done

  if [ "$fail" -eq 0 ]; then
    uv_ver=$("$BIN_DIR/uv" --version | awk '{print $2}')
    landrun_ver="v$("$BIN_DIR/landrun" --version | awk '{print $3}')"
    detector_ver="v$("$BIN_DIR/reverse-bin-detector" --version | awk '{print $1}')"
    deno_ver=$("$BIN_DIR/deno" --version | awk 'NR==1 {print $2}')
    sops_ver=$("$BIN_DIR/sops" --version 2>/dev/null | awk 'NR==1 {print $2}')
    age_ver=$("$BIN_DIR/age" --version | awk '{print $1}')
    age_keygen_ver=$("$BIN_DIR/age-keygen" --version | awk '{print $1}')
    goaccess_ver="v$("$BIN_DIR/goaccess" --version | awk 'NR==1 {gsub(/\.$/, "", $3); print $3}')"

    check_eq uv "$uv_ver" "${UV_VERSION#v}"
    check_eq landrun "$landrun_ver" "$LANDRUN_VERSION"
    check_eq reverse-bin-detector "$detector_ver" "$REVERSE_BIN_DETECTOR_VERSION"
    check_eq deno "v$deno_ver" "$DENO_VERSION"
    check_eq sops "v$sops_ver" "$SOPS_VERSION"
    check_eq age "$age_ver" "$AGE_VERSION"
    check_eq age-keygen "$age_keygen_ver" "$AGE_VERSION"
    check_eq goaccess "$goaccess_ver" "$GOACCESS_VERSION"
  fi

  if [ "$fail" -ne 0 ]; then
    echo "runtime version check failed for $BIN_DIR" >&2
    exit 1
  fi

  echo "runtime versions match packaging/runtime-versions.env"
  exit 0
fi

TMP=$(mktemp "${TMPDIR:-/tmp}/runtime-versions.XXXXXX")
cleanup() { rm -f "$TMP"; }
trap cleanup EXIT INT TERM

latest_github_release() {
  repo=$1
  curl -fsSL ${GITHUB_TOKEN:+-H "Authorization: Bearer $GITHUB_TOKEN"} "https://api.github.com/repos/$repo/releases/latest" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])'
}

latest_github_tag() {
  repo=$1
  curl -fsSL ${GITHUB_TOKEN:+-H "Authorization: Bearer $GITHUB_TOKEN"} "https://api.github.com/repos/$repo/tags" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["name"])'
}

caddy_plugin_version=$(latest_github_release tarasglek/caddy-reverse-bin)
uv_version=$(latest_github_release astral-sh/uv)
landrun_version=$(latest_github_release zouuup/landrun)
detector_version=$(latest_github_release tarasglek/reverse-bin-detector)
deno_version=$(latest_github_release denoland/deno)
sops_version=$(latest_github_release getsops/sops)
age_version=$(latest_github_release FiloSottile/age)
goaccess_version=$(latest_github_tag allinurl/goaccess)

cat > "$TMP" <<EOF
CADDY_REVERSE_BIN_PLUGIN=github.com/tarasglek/caddy-reverse-bin@${caddy_plugin_version}
REVERSE_BIN_DETECTOR_VERSION=${detector_version}
UV_VERSION=${uv_version#v}
LANDRUN_VERSION=${landrun_version}
DENO_VERSION=${deno_version}
SOPS_VERSION=${sops_version}
AGE_VERSION=${age_version}
GOACCESS_VERSION=${goaccess_version}
EOF

mv "$TMP" "$OUT"
trap - EXIT INT TERM

echo "updated $OUT"
cat "$OUT"
