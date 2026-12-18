#!/bin/sh
# Usage: integration-deb.sh PACKAGE.deb (as root, on a throwaway host)
# Installs the package and checks one app of each kind, the logs dashboard
# and its WebSocket, the unix socket listener, and where the test apps listen.
set -eu

PACKAGE=${1:-}
APPS=/var/lib/reverse-bin/apps
SOCK=/run/reverse-bin/http.sock

[ "$(id -u)" -eq 0 ] || { echo "error: run as root" >&2; exit 1; }
[ -f "$PACKAGE" ] || { echo "error: pass the built reverse-bin .deb" >&2; exit 1; }

failure_logs() {
    status=$?
    if [ "$status" -ne 0 ]; then
        rm -f /etc/reverse-bin/isolation
        journalctl -u reverse-bin.service --no-pager -n 200 >&2 || true
    fi
    exit "$status"
}
trap failure_logs EXIT INT TERM

apt-get install -y "$PACKAGE"

# The installed fork maps a TCP listen to a working Unix socket, unprivileged.
runuser -u reverse-bin -- sh "$(dirname -- "$0")/check-resocket-uproot.sh" /usr/lib/reverse-bin/resocket-uproot

# The package subscribes the host to its signed apt repository, and its
# unattended-upgrades origin survives a local file that clears the list.
grep -q '^URIs: https://reverse-bin-hosting.coolness.fyi/$' /etc/apt/sources.list.d/reverse-bin.sources
gpg --batch --show-keys /usr/share/keyrings/reverse-bin-archive-keyring.asc >/dev/null
printf '#clear Unattended-Upgrade::Origins-Pattern;\nUnattended-Upgrade::Origins-Pattern { "label=Debian-Security"; };\n' \
    > /etc/apt/apt.conf.d/52local-security-only
apt-config dump Unattended-Upgrade::Origins-Pattern | grep -q 'origin=reverse-bin,label=reverse-bin'
rm /etc/apt/apt.conf.d/52local-security-only

# postinst runs as root over a tree the service user owns: a symlink planted
# there must not make it chown, chmod or write elsewhere.
victim=$(mktemp -d)
rmdir "$APPS/logs/caddy-logs"
runuser -u reverse-bin -- ln -s "$victim" "$APPS/logs/caddy-logs"
apt-get install -y --reinstall "$PACKAGE"
[ "$(stat -c %U:%a "$victim")" = root:700 ] || { echo "error: postinst followed a planted symlink" >&2; exit 1; }
[ "$(stat -c %U:%G:%a /var/lib/reverse-bin/keys /var/lib/reverse-bin/keys/age.key)" = "root:reverse-bin:750
root:reverse-bin:640" ] || { echo "error: keys not root:reverse-bin 0750/0640" >&2; exit 1; }
# The service user cannot swap keys/ for its own directory.
! runuser -u reverse-bin -- mv /var/lib/reverse-bin/keys /var/lib/reverse-bin/keys.old 2>/dev/null ||
    { echo "error: service user renamed keys/" >&2; exit 1; }
# A FIFO left in keys/ by an older release must not hang postinst.
mkfifo /var/lib/reverse-bin/keys/age.pub.tmp
# The skill directory an older release left (root's, its subdirectory the
# service user's) becomes the symlink into the package.
rm "$APPS/skills"
install -d "$APPS/skills"
install -d -o reverse-bin -g reverse-bin "$APPS/skills/reverse-bin-web-apps"
runuser -u reverse-bin -- touch "$APPS/skills/reverse-bin-web-apps/SKILL.md"
timeout 120 apt-get install -y --reinstall "$PACKAGE" || { echo "error: postinst stuck on a planted FIFO" >&2; exit 1; }
[ "$(readlink "$APPS/skills")" = /usr/share/reverse-bin/skills ] || { echo "error: old skills directory not replaced" >&2; exit 1; }
mv /var/lib/reverse-bin/keys /var/lib/reverse-bin/keys.real
ln -s "$victim" /var/lib/reverse-bin/keys
! apt-get install -y --reinstall "$PACKAGE" || { echo "error: postinst accepted a symlinked keys/" >&2; exit 1; }
[ "$(stat -c %U:%G:%a "$victim")" = root:root:700 ] || { echo "error: postinst followed keys -> $victim" >&2; exit 1; }
rm /var/lib/reverse-bin/keys "$APPS/logs/caddy-logs"
mv /var/lib/reverse-bin/keys.real /var/lib/reverse-bin/keys
dpkg --configure -a
[ -d "$APPS/logs/caddy-logs" ] && [ "$(readlink "$APPS/skills")" = /usr/share/reverse-bin/skills ]

cat > /etc/default/reverse-bin <<EOF
DOMAIN_SUFFIX=example.test
REVERSE_BIN_CADDYFILE=/etc/reverse-bin/Caddyfile.http-only
REVERSE_BIN_IDLE_TIMEOUT_MS=300000
REVERSE_BIN_HEALTH_TIMEOUT_MS=15000
EOF

# app NAME FILE CONTENT [MODE]: write one file of an app, owned by the service user.
app() {
    install -d -o reverse-bin -g reverse-bin "$APPS/$1/data"
    printf '%s\n' "$3" > "$APPS/$1/$2"
    chmod "${4:-0644}" "$APPS/$1/$2"
    chown reverse-bin:reverse-bin "$APPS/$1/$2"
}
app www index.html static-ok
app www .env SECRET=static-leak # a static app never serves a dot path
app deno main.ts 'export default { fetch: () => new Response("deno-ok") };'
app explicit .env 'REVERSE_BIN_COMMAND=exec python3 -m http.server --bind "$REVERSE_BIN_HOST" "$REVERSE_BIN_PORT"'
app explicit index.html explicit-ok
app a_b index.html served-a_b # a directory a label outside [a-z0-9-] would name

echo integration-password | runuser -u reverse-bin -- "$APPS/logs/setup.sh" >/dev/null
# A rerun with empty stdin keeps that password (the dashboard checks below use it).
runuser -u reverse-bin -- "$APPS/logs/setup.sh" </dev/null >/dev/null

# An admin-owned site block, in the HTTP-only form: bound to the listener
# socket. Without bind it is not served there, and Caddy opens port 80.
[ "$(stat -c %U:%G:%a /etc/reverse-bin/sites.d)" = root:root:755 ] || { echo "error: sites.d not root:root 0755" >&2; exit 1; }
printf 'http://other.example.org {\n\tbind unix/%s|0666\n\trespond "site-ok"\n}\n' "$SOCK" > /etc/reverse-bin/sites.d/other.caddy

systemctl restart reverse-bin.service

# GET / with Host: $1 over the listener socket; curl retries while Caddy and
# the app start.
request() {
    curl --fail --silent --show-error --retry 30 --retry-delay 1 --retry-all-errors \
        --unix-socket "$SOCK" --header "Host: $1" "http://localhost${2:-/}"
}
expect() {
    body=$(request "$1" "${3:-}")
    [ "$body" = "$2" ] || { echo "error: $1 answered $body, want $2" >&2; exit 1; }
}
expect example.test static-ok
expect WWW.Example.Test static-ok
expect deno.example.test deno-ok
expect explicit.example.test explicit-ok
expect logs.example.test ok /health
code=$(curl -s -o /dev/null -w '%{http_code}' --unix-socket "$SOCK" -H 'Host: example.test' http://localhost/.env)
[ "$code" = 404 ] || { echo "error: static app served /.env with $code, want 404" >&2; exit 1; }
# uproot runs a guest command inside an app's sandbox (fake root, no privileges).
out=$(runuser -u reverse-bin -- env PATH=/usr/lib/reverse-bin:/usr/bin:/bin /usr/lib/reverse-bin/reverse-bin-detector \
    --as-app "$APPS/deno" -- sh -c 'mkdir -p data/tmp && UPROOT_TMP_DIR=$PWD/data/tmp uproot -r / -0 -- /bin/sh -c "id -u; echo guest-ok"')
[ "$out" = "0
guest-ok" ] || { echo "error: uproot in the app sandbox printed: $out" >&2; exit 1; }
expect other.example.org site-ok

# The listener is a socket any local user can connect to, not a TCP port an
# app could share, and app sandboxes cannot replace it.
[ "$(stat -c %a "$SOCK")" = 666 ] || { echo "error: $SOCK mode $(stat -c %a "$SOCK"), want 666" >&2; exit 1; }
caddy=$(systemctl show -p MainPID --value reverse-bin.service)
! ss -Hltnp | grep -q "pid=$caddy," || { echo "error: Caddy listens on TCP" >&2; exit 1; }
denied=$(runuser -u reverse-bin -- env PATH=/usr/lib/reverse-bin:/usr/bin:/bin /usr/lib/reverse-bin/reverse-bin-detector \
    --as-app "$APPS/deno" -- sh -c 'rm "$0" 2>&1; :' "$SOCK")
echo "$denied" | grep -q 'Permission denied' && [ -S "$SOCK" ] || { echo "error: an app could remove $SOCK: $denied" >&2; exit 1; }
# The proxy on the socket is trusted: the log records the visitor it forwards.
curl -fsS --unix-socket "$SOCK" -H 'Host: example.test' -H 'X-Forwarded-For: 203.0.113.7' -o /dev/null http://localhost/
sleep 1
tail -1 "$APPS/logs/caddy-logs/access.log" | grep -q '"client_ip":"203.0.113.7"' || { echo "error: access log lacks the forwarded client_ip" >&2; exit 1; }
# A label outside [a-z0-9-] is not served, though its app directory exists.
! curl -fsS --unix-socket "$SOCK" -H 'Host: a_b.example.test' -o /dev/null http://localhost/ 2>/dev/null || { echo "error: a_b served" >&2; exit 1; }

# The on-demand TLS ask endpoint allows existing apps and the apex (served by
# www), refuses anything else, and answers while a client holds a connection.
ask=/run/reverse-bin/ask-test.sock
runuser -u reverse-bin -- /usr/lib/reverse-bin/allow-domain.py "$ask" "$APPS" --allowed-suffix .example.test &
askpid=$!
for _ in $(seq 50); do [ -S "$ask" ] && break; sleep 0.1; done
python3 -c 'import socket, sys, time; s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); time.sleep(30)' "$ask" &
holder=$!
for check in deno.example.test:200 example.test:200 www.example.test:200 a_b.example.test:403 nosuch.example.test:403 other.test:403; do
    got=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 --unix-socket "$ask" "http://localhost/allow-domain?domain=${check%:*}")
    [ "$got" = "${check#*:}" ] || { echo "error: ask for ${check%:*} answered $got, want ${check#*:}" >&2; exit 1; }
done
kill "$askpid" "$holder"

# The dashboard's WebSocket upgrades through both Caddies to GoAccess, from
# its own page or a non-browser client, never from another site's page.
ws() {
    curl --silent --include --http1.1 --max-time 5 --user admin:integration-password \
        --header "Host: logs.example.test" --header 'Connection: Upgrade' --header 'Upgrade: websocket' \
        --header 'Sec-WebSocket-Version: 13' --header 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
        "$@" --unix-socket "$SOCK" "http://localhost/ws" | head -1 || true
}
ws | grep -q ' 101 ' || { echo "error: logs WebSocket did not upgrade" >&2; exit 1; }
ws --header 'Origin: https://logs.example.test' | grep -q ' 101 ' || { echo "error: own Origin refused" >&2; exit 1; }
ws --header 'Origin: https://evil.test' | grep -q ' 403 ' || { echo "error: foreign Origin allowed" >&2; exit 1; }

# The test apps listen on loopback. Not enforced: an app may choose a
# wildcard host (SECURITY-POSTURE).
uid=$(id -u reverse-bin)
open=$(ss -Hltne | awk -v u="uid:$uid" '$0 ~ u && $4 !~ /^(127\.0\.0\.1|\[::1\]):/ {print $4}')
[ -z "$open" ] || { echo "error: non-loopback listeners: $open" >&2; exit 1; }

# Isolation landrun, for hosts without unprivileged user namespaces: apps
# start under landrun alone and serve, after the restart stops the old ones.
echo landrun > /etc/reverse-bin/isolation
systemctl restart reverse-bin.service
expect deno.example.test deno-ok
expect explicit.example.test explicit-ok
! pgrep -u reverse-bin -x unshare >/dev/null || { echo "error: isolation landrun still runs unshare" >&2; exit 1; }
deno=$(pgrep -n -u reverse-bin -x deno)
rm /etc/reverse-bin/isolation
systemctl restart reverse-bin.service
! kill -0 "$deno" 2>/dev/null || { echo "error: landrun deno app $deno survived the restart" >&2; exit 1; }
expect deno.example.test deno-ok
# The bundled gvx sandbox runs; under the real unit (noexec /run,
# ProtectSystem=strict, PrivateTmp) apps serve in it, unless the host
# cannot run gVisor (unkernel: REVERSE_BIN_TEST_NO_GVX=1).
/usr/lib/reverse-bin/rungvx version | grep -q '^rungvx v' || { echo "error: rungvx does not run" >&2; exit 1; }
if [ "${REVERSE_BIN_TEST_NO_GVX:-}" != 1 ]; then
    echo gvx > /etc/reverse-bin/isolation
    systemctl restart reverse-bin.service
    expect deno.example.test deno-ok
    expect explicit.example.test explicit-ok
    pgrep -u reverse-bin -x rungvx >/dev/null || { echo "error: isolation gvx runs no rungvx" >&2; exit 1; }
    rm /etc/reverse-bin/isolation
    systemctl restart reverse-bin.service
fi

/usr/bin/reverse-bin-caddy list-modules | grep -qx http.reverse_proxy.upstreams.reverse-bin
systemctl is-active --quiet reverse-bin.service
echo "Debian package integration test passed"
trap - EXIT INT TERM
