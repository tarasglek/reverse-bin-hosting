# Security posture

Goal: protect the host from apps and apps from each other, with single-digit milliseconds of sandbox overhead per start. Apps are untrusted or semi-trusted; they share the host network and one service UID, and are separated by Landlock and namespaces, not by Unix users.

## Service (systemd unit)

- [x] Runs as the dedicated `reverse-bin` user, `WorkingDirectory=/var/lib/reverse-bin/home`, `RuntimeDirectory=reverse-bin`.
- [x] `ProtectHome=yes`: `/home`, `/root` and `/run/user` are invisible to Caddy, the detector and every app.
- [x] `KillMode=mixed`: a stop sends SIGTERM to Caddy alone, which stops its apps gracefully; if Caddy dies, systemd SIGKILLs every app left before restarting it.
- [x] Caddyfiles set `admin off`; otherwise an app could reach `127.0.0.1:2019` and load a config that runs unsandboxed commands.
- [x] HTTP-only mode listens on `/run/reverse-bin/http.sock`, which apps cannot replace (no Landlock write to `/run/reverse-bin`); a TCP port could be shared by an app with `SO_REUSEPORT`. Any local process can connect and set `X-Forwarded-For`. ACME mode issues certificates only for existing app directories and requires Host to match SNI (`strict_sni_host`).
- [x] A subdomain label must be `[a-z0-9-]` before it names an app directory.
- [ ] `/etc/reverse-bin/sites.d` is root-owned Caddy config with full power: it can open listeners and, with `reverse-bin`'s `exec`, run commands as the service user outside any sandbox. A loopback upstream named there is reachable by every app directly (shared loopback).
- [x] `NoNewPrivileges=yes`, `PrivateTmp=yes`, `ProtectSystem=strict` with `ReadWritePaths=/var/lib/reverse-bin /run/reverse-bin`; `CAP_NET_BIND_SERVICE` on the unit, not the binary.
- [x] postinst never writes as root where the service user can plant a symlink: `/var/lib/reverse-bin` and `keys/` are root's, everything below them is written as the service user.
- [x] Every bundled binary and source archive is pinned by sha256; the CI job that builds has no secrets, and signing runs in a separate job.

## Per app (detector)

Every app runs as

```sh
unshare --map-current-user --pid --fork --mount-proc --ipc --uts --kill-child -- \
  /usr/lib/reverse-bin/landrun <policy> --env NAME... -- /bin/sh -c '"$@"; exit $?' sh <command>
```

`sh` is the namespace's PID 1, so the app itself receives SIGTERM.

- [x] Under `unshare`: own PID namespace with a private `/proc`: no view of host or sibling processes; `--kill-child` ends every descendant, including ones that leave the process group.
- [x] Under `unshare`: own IPC and UTS namespaces; `--map-current-user` maps to the service UID, not root.
- [x] Environment values pass by name: secrets never appear in `/proc/*/cmdline`.
- [x] The detector refuses to plan below Landlock ABI 11 (Linux 7.3), and the package refuses to install or upgrade there. landrun runs strict: an option the kernel cannot enforce is an error, never a weaker sandbox.
- [x] `unshare` and `landrun` are absolute paths resolved by the detector, never through the app's `PATH`; glibc's distrusted variables in an app's env (`LD_*`, `GCONV_PATH`, `GETCONF_DIR`, `GLIBC_TUNABLES`, `LOCPATH`, `MALLOC_TRACE`, `NIS_PATH`, `NLSPATH`) are refused (they would act in `unshare`, before the sandbox).
- [x] `REVERSE_BIN_HOST` must be a loopback or wildcard IP.

`/etc/reverse-bin/isolation` (one word, not shipped; no file means `unshare`) picks this per host: `unshare`, `landrun` (drops the `unshare` prefix and the `sh`, for hosts that disable unprivileged user namespaces) or `gvx`:

- [x] Under `gvx`: each served app is PID 1 of a gVisor guest (own kernel, PID tree, IPC, network stack) inside the same landrun sandbox; it sees only `/usr`, `/lib*`, `/etc/alternatives`, its app dir (read-only) and `data/`. Static apps and SSH sessions run as under `landrun`. rungvx also gets its own cache dir (executables it maps; `/run` is noexec) under the service user's `~/.cache/reverse-bin/gvx`. Costs ~0.1 s per start and ~15–70 MB more per running app.
- [ ] Under `landrun`: apps see each other's (and Caddy's) command lines in `/proc` and share SysV IPC; a descendant that calls `setsid` survives the app's stop. Signals and ptrace to other apps, other apps' `environ` and abstract sockets stay denied by Landlock scoping.

Landlock policy:

| Path | Access |
|---|---|
| `/bin`, `/usr`, `/lib`, `/lib64`, `/proc`, `/sys/fs/cgroup`, app directory | read, execute |
| app `data/` (if a real directory, not a symlink) | read, write, execute |
| `/etc`, `/sys` (not static apps), the resolv.conf target's directory | read |
| `/dev` | read, write |
| static apps: `/run/reverse-bin/static-apps/app-<hash>/` | read, write (their socket) |
| network | outgoing unrestricted, except none for static apps |
| TCP bind | the app's own port, kernel-picked ports (port 0), plus `REVERSE_BIN_BIND_TCP`; none for static apps |
| pathname unix sockets | app directory and the resolver's directory only |

- [x] App source is read-only to the running app; only `--as-app-dev` and rb-ssh sessions get it writable.
- [x] Static apps never serve a path with a segment starting with `.` (`.env`, `.git/`), except `/.well-known/`. Everything else in the served directory is public; `dist/index.html` serves only `dist/`.
- [ ] uproot ships on every app's `PATH`: unprivileged, inside the same sandbox; its fake root is not isolation.
- [ ] rungvx (gVisor) ships on every app's `PATH` too: whatever an app runs under it stays inside the app's sandbox.
- [x] The detector reads `.env`, `secrets.enc.json` and entry points through Go `os.Root`, so a symlink out of the app directory is an error; `SOCKET_PATH` must stay inside it and hold no braces.
- [x] `/var/lib/reverse-bin/keys` is outside every policy.
- [ ] Landlock does not mediate metadata syscalls (`chmod`, `chown`, `utimensat`, `stat`): an app can loosen the mode of a file it owns outside its allowlist.
- [ ] An app binds its own port on any interface (`REVERSE_BIN_HOST=0.0.0.0`).
- [ ] Landlock does not govern autobind: an app can always `listen()` on a kernel-picked port, on every interface. The bind rule stops an app choosing a port, nothing more.
- [ ] The bind rule confines the running app, not its owner: `.env` chooses the ports, and dev sessions (`--as-app`, rb-ssh) are unrestricted. An owner can take another app's fixed port or share the ACME ask port.
- [ ] Shared UID: an app can `chmod` any file the service user owns, so it can make another app's files unreadable, or block a non-root front proxy by changing the listener socket's mode until the next restart. Only separate UIDs would stop this.

## Secrets

- [x] postinst creates `keys/` (`root:reverse-bin 0750`) and `age.key` (`root:reverse-bin 0640`): readable by the service, not writable or chmod-able by it. It never overwrites the key, and seeds `apps/.sops.yaml` with the recipient.
- [x] sops decrypts `secrets.enc.json` from stdin under landrun: system paths and the key read-only, no network, 5s cap (tenant metadata can name KMS, Vault or cloud metadata endpoints).
- [x] Apps receive decrypted values only, and `SOPS_AGE_KEY_FILE` only if their own env sets it.

## Per-app SSH

A key in `/var/lib/reverse-bin/home/.ssh/authorized_keys` grants one app's development sandbox: its environment, decrypted secrets and writable source. It is not a tenant boundary: anything that escapes to unsandboxed `reverse-bin` code can read every app's secrets.

- [x] `rb-ssh` is the login shell and accepts only `command="/usr/lib/reverse-bin/rb-ssh APP"` key lines; `sshd_config.d/reverse-bin.conf` allows public keys only and no forwarding; sftp and scp are refused.
- [x] A session dies with its SSH connection: PTY hangup or the sshd session process exiting kills the sandbox.
- [ ] SSH sessions run outside the systemd unit, so its hardening and cgroup kill do not apply; Landlock and namespaces do.

## Check on a host

```sh
systemd-analyze security reverse-bin.service
/usr/lib/reverse-bin/reverse-bin-detector /var/lib/reverse-bin/apps/www | jq .executable   # starts with unshare … landrun
sudo -u reverse-bin env PATH=/usr/lib/reverse-bin:/usr/bin:/bin /usr/lib/reverse-bin/reverse-bin-detector \
  --as-app /var/lib/reverse-bin/apps/www -- sh -c 'ls /home; cat /var/lib/reverse-bin/keys/age.key; ps ax'   # denied, denied, only its own processes
```
