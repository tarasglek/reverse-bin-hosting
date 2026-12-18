# reverse-bin-hosting

A Debian package that serves every directory under `/var/lib/reverse-bin/apps/` at its own subdomain, like [smallweb](https://smallweb.run/) for any runtime: Caddy with [reverse-bin](https://github.com/tarasglek/caddy-reverse-bin) starts an app on its first request, in a Landlock sandbox built by [reverse-bin-detector](https://github.com/tarasglek/reverse-bin-detector), and stops it when idle.

- `APP.DOMAIN_SUFFIX` serves `apps/APP`; `DOMAIN_SUFFIX` and `www.DOMAIN_SUFFIX` serve `apps/www`.
- Writing apps: [`skills/reverse-bin-web-apps/SKILL.md`](skills/reverse-bin-web-apps/SKILL.md), installed at `/var/lib/reverse-bin/apps/skills/`.
- Isolation model: [`SECURITY-POSTURE.md`](SECURITY-POSTURE.md).

## Install

```sh
repo=https://reverse-bin-hosting.coolness.fyi
sudo curl -fsSLo /usr/share/keyrings/reverse-bin-archive-keyring.asc "$repo/reverse-bin-archive-keyring.asc"
sudo curl -fsSLo /etc/apt/sources.list.d/reverse-bin.sources "$repo/reverse-bin.sources"
sudo apt update && sudo apt install reverse-bin
```

Installing a downloaded `.deb` subscribes the host to the same signed repository (key fingerprint `31C9 D6D7 981A 9EDD D77A 81B7 B417 3BB2 A80C 12C0`). unattended-upgrades installs new releases and restarts the service, except when a release would prompt about a locally modified conffile. Delete the sources file to stop updates. Requires Linux 7.3+ (Landlock ABI 11; Debian 13: trixie-backports): the package refuses to install or upgrade on an older kernel, and the release in place keeps running.

## Configure

`/etc/default/reverse-bin`, then `sudo systemctl restart reverse-bin`:

| Setting | Meaning |
|---|---|
| `DOMAIN_SUFFIX` | Apps are served at `APP.DOMAIN_SUFFIX` |
| `REVERSE_BIN_CADDYFILE` | `/etc/reverse-bin/Caddyfile.acme`: public HTTPS, on-demand certificates for existing app directories. `/etc/reverse-bin/Caddyfile.http-only`: plain HTTP on the unix socket `/run/reverse-bin/http.sock`, behind Cloudflare Tunnel or another TLS-terminating proxy |
| `OPS_EMAIL` | ACME account contact (ACME mode) |

HTTP-only mode: point the TLS-terminating proxy at `unix:/run/reverse-bin/http.sock`. Cloudflare Tunnel: set the public hostname's service to `unix:/run/reverse-bin/http.sock` (in the dashboard for a token-based tunnel, under `ingress` in `config.yml` otherwise); the site is down from the package upgrade until the tunnel points there.

Both Caddyfiles import `/etc/reverse-bin/apps.caddy`, which maps hosts to app directories. Apps stop `REVERSE_BIN_IDLE_TIMEOUT_MS` (default 300000) after their last request and get `REVERSE_BIN_HEALTH_TIMEOUT_MS` (default 15000) to start; both can be set in the defaults file.

## Other sites

Site blocks for anything that is not an app go in `/etc/reverse-bin/sites.d/*.caddy`, imported by both Caddyfiles. The package ships the directory empty, so files there survive upgrades and never make one prompt. ACME mode (an ordinary certificate for that host, not an on-demand one):

```caddy
other.example.org {
	reverse_proxy 127.0.0.1:8123
}
```

HTTP-only mode; the `bind` line is required, or Caddy also listens on port 80:

```caddy
http://other.example.org {
	bind unix//run/reverse-bin/http.sock|0666
	reverse_proxy 127.0.0.1:8123
}
```

A broken file stops every app, so check before `sudo systemctl restart reverse-bin` (there is no reload: `admin off`):

```sh
sudo sh -c 'set -a; . /etc/default/reverse-bin; reverse-bin-caddy validate --adapter caddyfile --config "$REVERSE_BIN_CADDYFILE"'
```

These sites are not in the access log or the dashboard; a `log` in a drop-in must write under `/var/lib/reverse-bin` (`ProtectSystem=strict`).

## Logs dashboard

Caddy writes JSON access logs to `/var/lib/reverse-bin/apps/logs/caddy-logs/access.log`; the `logs` app renders them with GoAccess at `logs.DOMAIN_SUFFIX`. It stays locked until you set a password (user `admin`; read from stdin, or random; kept in `apps/logs/.logs-dashboard-password`):

```sh
sudo -u reverse-bin /var/lib/reverse-bin/apps/logs/setup.sh < password-file
```

## App secrets

The package creates the server age key `/var/lib/reverse-bin/keys/age.key` (public half `age.pub`) and seeds `apps/.sops.yaml` with it. Apps keep secrets in `secrets.enc.json`, encrypted to that key plus their editors' keys; see SKILL.md.

## Per-app SSH

An SSH key grants a development session in one app's sandbox, with its environment, secrets and writable source. Add one line per key to `/var/lib/reverse-bin/home/.ssh/authorized_keys`:

```sh
printf 'restrict,pty,command="/usr/lib/reverse-bin/rb-ssh %s" %s\n' todo "$(cat todo.pub)" |
  sudo -u reverse-bin tee -a /var/lib/reverse-bin/home/.ssh/authorized_keys
sudo systemctl reload ssh   # once, for /etc/ssh/sshd_config.d/reverse-bin.conf
```

Then `ssh -i todo.pem reverse-bin@HOST` opens a shell in `apps/todo`, and `git push reverse-bin@HOST:. main` deploys to it (once the app directory accepts pushes: `git config receive.denyCurrentBranch updateInstead`). A line without `command=` gets a refusal; sftp and scp are refused.

To run a command as an app does, outside SSH:

```sh
sudo -u reverse-bin env PATH=/usr/lib/reverse-bin:/usr/bin:/bin SOPS_AGE_KEY_FILE=/var/lib/reverse-bin/keys/age.key \
  /usr/lib/reverse-bin/reverse-bin-detector --as-app /var/lib/reverse-bin/apps/todo -- deno task migrate
```

## Development

```sh
make tests   # shellcheck, and the Caddyfiles validated by the built Caddy
make deb     # ../reverse-bin_VERSION_amd64.deb
make deb-arm64 test-guest   # integration-deb.sh in unkernel (Linux 7.3 as wasm), as CI
sudo ./scripts/integration-deb.sh ../reverse-bin_*.deb   # or on a throwaway host: installs it
```

`packaging/runtime-versions.env` pins Caddy, xcaddy, the plugin, the detector and the bundled runtimes (uv, landrun, deno, sops, age-keygen, goaccess, uproot, resocket-uproot, rungvx), each download by sha256, checked on every build. `resocket-uproot` is built with Clang and LLD from a pinned fork commit, updated by hand, and installed next to stock `uproot` in `/usr/lib/reverse-bin`. `make deps-check` rewrites the other versions and hashes to the latest releases and fails if that changed a file. A validation build from local checkouts:

```sh
PLUGIN_SRC=../caddy-reverse-bin DETECTOR_SRC=../reverse-bin-detector make deb
```

### Release

1. Add a `debian/changelog` entry and `release-notes/vX.Y.Z.md` (at most 100 words); run `make release-notes TAG=vX.Y.Z` and `make deps-check`.
2. Push tag `vX.Y.Z`. CI builds and tests the package, attaches it to a GitHub release and deploys the signed apt repository to GitHub Pages; hosts upgrade to the last deployed release. If only the `pages` job failed, rerun it alone.

The apt signing key is `packaging/apt/signing-key.sops.json`, encrypted to the maintainers' GitHub SSH keys and a CI age key (secret `APT_SOPS_AGE_KEY`). After a maintainer key changes, run `scripts/sync-sops-recipients.sh` and commit. Removing a key does not revoke it: rotate the signing key, shipping the new public key in a release signed with the old one.
