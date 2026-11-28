#!/bin/sh
# Usage: setup.sh [< PASSWORD], as the service user. Sets the dashboard
# password (user admin): read from stdin, else kept, else generated. It is kept in
# .logs-dashboard-password, its hash in .env; never on a command line.
set -eu
cd "$(dirname -- "$0")"
mkdir -p data/html caddy-logs
touch caddy-logs/access.log
# Until goaccess writes the dashboard: open /ws, which starts it, and reload.
[ -s data/html/index.html ] || echo '<meta http-equiv="refresh" content="3"><p>Dashboard starting.</p><script>new WebSocket(location.origin.replace("http", "ws") + "/ws")</script>' > data/html/index.html
umask 077
# Empty stdin (cron, </dev/null) keeps the current password.
if [ ! -t 0 ]; then
	tr -d '\r\n' > .password.tmp
	if [ -s .password.tmp ]; then mv .password.tmp .logs-dashboard-password; else rm .password.tmp; fi
fi
[ -s .logs-dashboard-password ] || LC_ALL=C tr -dc A-Za-z0-9 < /dev/urandom | head -c 32 > .logs-dashboard-password
hash=$(reverse-bin-caddy hash-password < .logs-dashboard-password)
{ grep -v '^LOGS_BASIC_AUTH_HASH=' .env || true; echo "LOGS_BASIC_AUTH_HASH=$hash"; } > .env.tmp
mv .env.tmp .env
echo "Dashboard user admin; password in $PWD/.logs-dashboard-password"
