---
name: reverse-bin-web-apps
description: Use when writing, deploying or debugging web apps under reverse-bin-hosting, including mounted or symlinked app directories.
---
# Reverse-bin web apps
Check for mounts and symlinks before editing. Changes in `APP_ROOT/NAME` are live.
`/var/lib/reverse-bin/apps/NAME` serves `https://NAME.DOMAIN_SUFFIX` by default.
The first request starts the sandboxed app. It stops after 5 idle minutes.

| First match wins | App | What runs |
|---|---|---|
| `REVERSE_BIN_COMMAND` | Explicit | `sh -c "$REVERSE_BIN_COMMAND"`, e.g. `./launch.sh` |
| `main.ts` | Deno | `deno serve --watch --allow-all main.ts` restarts on edits |
| `index.html` | Static | Caddy serves the whole app directory |
| `dist/index.html` | Static | Caddy serves only `dist/` |

For Deno, use `export default { fetch }`, Hono for routing and [`@tarasglek/locker`](https://jsr.io/@tarasglek/locker) for auth.
Prefer `dist/index.html` without a root `index.html`.
Static paths with a segment starting with `.` return 404, except under `/.well-known/`.
All other files are public. Keep secrets, data and tools outside the served directory.
Static apps get a managed Unix socket but no network or writable `data/`.
## Configure the app
Use `.env` or `secrets.enc.json`, never both. The app gets every key.
Unknown `REVERSE_BIN_*` keys block startup.
Deno uses the Unix socket `data/run/reverse-bin.sock`. Set `REVERSE_BIN_HOST` or `REVERSE_BIN_PORT` to switch to TCP.
Do not set `DENO_SERVE_ADDRESS`. The detector sets it for Deno sockets and rejects overrides.
Explicit apps listen on `$REVERSE_BIN_HOST:$REVERSE_BIN_PORT` by default.
For either kind, prefer `SOCKET_PATH=data/app.sock` when supported. Omit both TCP settings.
Use a relative path inside the app directory, with no braces. The detector creates the parent directory.

| Key | Use | Default |
|---|---|---|
| `REVERSE_BIN_HOST`, `REVERSE_BIN_PORT` | TCP: loopback or wildcard IP (e.g. `0.0.0.0`) and port | `127.0.0.1`, free port |
| `REVERSE_BIN_BIND_TCP` | Extra fixed ports or ranges, e.g. `9229,32000-32768` | None |
| `REVERSE_BIN_HEALTH_METHOD` | Readiness check method | `HEAD` |
| `REVERSE_BIN_HEALTH_PATH` | Request path; set to empty to check only the connection | `/` |
| `REVERSE_BIN_HEALTH_STATUS` | Required code (`200`) or class (`2xx`) | Any response |
| `REVERSE_BIN_PUBLIC_HOST` | Override the public host | `NAME.DOMAIN_SUFFIX` |

By default, answer `HEAD /` within 15 seconds. Set `REVERSE_BIN_HEALTH_STATUS=2xx` if startup returns 503.
Use `https://$REVERSE_BIN_PUBLIC_HOST` for CSRF origins, OAuth redirects and absolute links.
Use `${REVERSE_BIN_PUBLIC_HOST%%:*}` for the host without the port.
Run in the foreground. Exiting stops the app.
Exit within 10 seconds of SIGTERM or be killed. `deno serve --watch` ignores SIGTERM and takes all 10 seconds.
## Sandbox
Reverse-bin requires Linux 7.3+ (Landlock ABI 11).
Apps can connect to Unix sockets only in their own directory and the resolver's directory.
Bind your TCP port or port `0` for a free port. Other ports need `REVERSE_BIN_BIND_TCP` or fail with `EACCES`.
Source is read-only. For non-static apps, `$HOME` defaults to writable `data/` and `TMPDIR=data`.
Keep databases, caches, toolchains, virtual environments and sockets there.
Set tool-specific paths in `.env` for tools that ignore `HOME`.
The detector rejects these in app config. Set them in the launch command: `LD_*`, `GCONV_PATH`, `GETCONF_DIR`, `GLIBC_TUNABLES`, `LOCPATH`, `MALLOC_TRACE`, `NIS_PATH`, `NLSPATH`.
The detector accepts `TMPDIR`, `TZDIR`, resolver options and malloc tunables.
## uproot
`/usr/lib/reverse-bin/uproot` is on the app's `PATH`.
Use it like PRoot to run a distro rootfs (such as Alpine with Postgres) without root.
Keep the rootfs read-only in the app directory. Put writable state and sockets under `data/`.
The sandbox provides isolation. Fake root does not.
## Secrets
Start with a local `.sops.yaml` containing the server key from `APP_ROOT/.sops.yaml`.
Add your GitHub SSH keys first so you can decrypt `secrets.enc.json`.
```sh
uvx github-to-sops --github-users "$(gh api user --jq .login)" import-keys --inplace-edit .sops.yaml
# Check that .sops.yaml lists both the server key and your keys before continuing.
sops encrypt --input-type dotenv --output-type json --filename-override secrets.enc.json .env > secrets.enc.json && rm .env
```
## Nested Caddy
For files plus routes, run Caddy as an explicit app:
```caddy
{
	admin off
	auto_https off
}
http://:{$REVERSE_BIN_PORT} {
	bind {$REVERSE_BIN_HOST}
	root * data/www
	file_server
}
```
Keep the IP out of the site address: the proxy forwards the public `Host`, so `http://127.0.0.1:…` answers an empty 200.
With `SOCKET_PATH`, use `http:// {` and `bind unix/{$SOCKET_PATH}`.
## Deploy
Use one Git repo per app. Ask the operator to add the app's SSH key.
```sh
ssh -i app.pem reverse-bin@HOST 'git init -q -b main && git config receive.denyCurrentBranch updateInstead'
GIT_SSH_COMMAND='ssh -i app.pem' git push reverse-bin@HOST:. main  # updates the live checkout
ssh -i app.pem reverse-bin@HOST 'deno task migrate'  # runs in the app sandbox
```
## Debug
Test the public URL, not localhost: `curl -i https://NAME.DOMAIN_SUFFIX/`.
Check starts, readiness failures and app output: `sudo journalctl -u reverse-bin --since '5 min ago'`.
Check requests in `APP_ROOT/logs/caddy-logs/access.log`.
Never paste the full detector output. The plan contains decrypted secrets in `envs`.
Show only the target: `reverse-bin-detector APP_ROOT/NAME | jq .reverse_proxy_to`.
Run a check in the app's sandbox and environment (`--as-app-dev` makes source writable):
```sh
sudo -u reverse-bin env PATH=/usr/lib/reverse-bin:/usr/bin:/bin SOPS_AGE_KEY_FILE=/var/lib/reverse-bin/keys/age.key /usr/lib/reverse-bin/reverse-bin-detector --as-app APP_ROOT/NAME -- deno check main.ts
```
WebSockets: `curl -i --http1.1 -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' https://NAME.DOMAIN_SUFFIX/ws` answers `101`.
