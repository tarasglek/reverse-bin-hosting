---
name: reverse-bin-web-apps
description: Use when writing, deploying or debugging a web app that runs under reverse-bin-hosting (an app directory under /var/lib/reverse-bin/apps, or a mount or symlink of one).
---

# Reverse-bin web apps

An app is a directory `APP_ROOT/NAME` (normally `/var/lib/reverse-bin/apps/NAME`), served at `https://NAME.DOMAIN_SUFFIX`. reverse-bin starts it on the first request, in a sandbox, and stops it after 5 minutes without requests. Before treating a directory as ordinary source, check whether it is, or is mounted from, an app directory: edits there are live.

## Kinds

| Kind | Detected by | Runs |
|---|---|---|
| explicit | `REVERSE_BIN_COMMAND` in `.env` | `sh -c "$REVERSE_BIN_COMMAND"` |
| deno | `main.ts` | `deno serve --watch` on `$REVERSE_BIN_HOST:$REVERSE_BIN_PORT`: edits restart it |
| static | `index.html`, or `dist/index.html` (serves only `dist/`) | Caddy's file server |

Defaults that work best: a Deno app with an `export default { fetch }` entry point, Hono for routing, [`@tarasglek/locker`](https://jsr.io/@tarasglek/locker) for auth, secrets in `secrets.enc.json`, its own git repository deployed with `git push`.

## Contract

- Listen on `$REVERSE_BIN_HOST:$REVERSE_BIN_PORT` (given by reverse-bin), or, with `SOCKET_PATH=data/app.sock` set, on that unix socket. Run in the foreground; exit means "stop me"; stop on SIGTERM within 10s, or be killed. `deno serve --watch` ignores SIGTERM, so a deno app always takes those 10s.
- Ready means a `HEAD /` request gets any HTTP response within 15s. Change it with the keys below; an app that answers 503 while warming up should set `REVERSE_BIN_HEALTH_STATUS=2xx`.
- The app is served as `https://$REVERSE_BIN_PUBLIC_HOST`. Use that for CSRF origins, OAuth redirects and absolute links, never a hard-coded domain; `${REVERSE_BIN_PUBLIC_HOST%%:*}` where a bare host name is needed.
- Source is read-only to the running app. `data/` is writable and is `$HOME`; `TMPDIR=data`. Keep databases, caches, toolchains, virtualenvs and sockets there. A tool that ignores `HOME` needs its own variable in `.env`.
- Static apps get no network and no writable `data/`.
- Busy with background work and idle? At idle expiry reverse-bin asks the app `GET /.reverse-bin/idle`; answer `409` to stay up another idle period, anything else to be stopped, so answer 409 only while work is in progress. The public gets 404 for `/.reverse-bin/*` and never reaches the app there.
- Sandbox rules an app may hit: it binds its own port and any port the kernel picks (`bind` to port 0); other fixed ports, such as an inspector's 9229, fail with `EACCES` unless listed in `REVERSE_BIN_BIND_TCP`; from Linux 7.1 it connects only to unix sockets under its own directory; `REVERSE_BIN_HOST` must be loopback or `0.0.0.0`; the variables glibc distrusts (`LD_*`, `GCONV_PATH`, `GETCONF_DIR`, `GLIBC_TUNABLES`, `LOCPATH`, `MALLOC_TRACE`, `NIS_PATH`, `NLSPATH`) are refused in `.env` (set them in the launch command); `TMPDIR`, `TZDIR`, resolver options and malloc tunables are fine. Prefer `SOCKET_PATH` when the server supports it.

## Configuration: `.env` or `secrets.enc.json`

Every key reaches the app. These configure reverse-bin; any other `REVERSE_BIN_*` key fails the start:

| Key | Meaning | Default |
|---|---|---|
| `REVERSE_BIN_COMMAND` | Shell command to run, e.g. `./launch.sh` | detected kind |
| `REVERSE_BIN_HOST`, `REVERSE_BIN_PORT` | Fix the TCP address instead of a free loopback port | — |
| `SOCKET_PATH` | Relative path of a unix socket to listen on | TCP |
| `REVERSE_BIN_HEALTH_PATH` | Readiness request path; empty: ready once it accepts a connection | `/` |
| `REVERSE_BIN_HEALTH_METHOD` | Its method | `HEAD` |
| `REVERSE_BIN_HEALTH_STATUS` | Required status, `200` or `2xx` | any |
| `REVERSE_BIN_PUBLIC_HOST` | Override the public host | `NAME.DOMAIN_SUFFIX` |
| `REVERSE_BIN_BIND_TCP` | Fixed TCP ports or ranges the app may also bind, e.g. `9229,32000-32768` | — |

Secrets: encrypt the dotenv file to the server key (seeded in `APP_ROOT/.sops.yaml`) plus your own, then delete the plaintext; an app has `.env` or `secrets.enc.json`, never both.

```sh
sops --encrypt --input-type dotenv --output-type json --filename-override secrets.enc.json .env > secrets.enc.json && rm .env
uvx github-to-sops --github-users "$(gh api user --jq .login)" import-keys --inplace-edit .sops.yaml   # add your GitHub SSH keys
```

## Nested Caddy

For static files plus routes, an explicit app can run Caddy itself:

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

Use `http://:{$REVERSE_BIN_PORT}` with `bind`, not `http://{$REVERSE_BIN_HOST}:{$REVERSE_BIN_PORT}`: the latter matches only `Host: 127.0.0.1:…`, and the outer proxy forwards the public host, so every request gets an empty 200.

## Deploy

With a per-app SSH key (the operator adds it):

```sh
ssh -i app.pem reverse-bin@HOST 'git init -q -b main && git config receive.denyCurrentBranch updateInstead'
git push reverse-bin@HOST:. main     # updates the live checkout; deno --watch reloads
ssh -i app.pem reverse-bin@HOST 'deno task migrate'   # one command in the app's sandbox
```

## Debug

Test through the public URL; a failure there is the bug, not a reason to switch to localhost.

1. `curl -i https://NAME.DOMAIN_SUFFIX/`
2. `sudo journalctl -u reverse-bin --since '5 min ago'` shows starts, readiness failures and app output; `APP_ROOT/logs/caddy-logs/access.log` the requests.
3. Reproduce in the app's exact sandbox and environment:
   ```sh
   sudo -u reverse-bin env PATH=/usr/lib/reverse-bin:/usr/bin:/bin SOPS_AGE_KEY_FILE=/var/lib/reverse-bin/keys/age.key \
     /usr/lib/reverse-bin/reverse-bin-detector --as-app APP_ROOT/NAME -- deno check main.ts
   ```
   `--as-app-dev` makes the source writable. `reverse-bin-detector APP_ROOT/NAME` prints what reverse-bin will run.
4. WebSockets: `curl -i --http1.1 -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' https://NAME.DOMAIN_SUFFIX/ws` answers `101`.
