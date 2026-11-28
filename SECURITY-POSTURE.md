# Security posture

Goal: protect the host from apps and apps from each other, with single-digit milliseconds of sandbox overhead per start. Apps are untrusted or semi-trusted; they share the host network and one service UID, and are separated by Landlock and namespaces, not by Unix users.

## Service (systemd unit)

- [x] Runs as the dedicated `reverse-bin` user, `WorkingDirectory=/var/lib/reverse-bin/home`, `RuntimeDirectory=reverse-bin`.
- [x] `ProtectHome=yes`: `/home`, `/root` and `/run/user` are invisible to Caddy, the detector and every app.
- [x] `KillMode=mixed`: a stop sends SIGTERM to Caddy alone, which stops its apps gracefully; if Caddy dies, systemd SIGKILLs every app left before restarting it.
- [x] Caddyfiles set `admin off`; otherwise an app could reach `127.0.0.1:2019` and load a config that runs unsandboxed commands.
- [x] HTTP-only mode binds `127.0.0.1` only; ACME mode issues certificates only for existing app directories and requires Host to match SNI (`strict_sni_host`).
- [ ] `NoNewPrivileges=yes`, `PrivateTmp=yes`, `ProtectSystem=strict` with `ReadWritePaths=/var/lib/reverse-bin /run/reverse-bin`.
- [x] postinst never writes as root where the service user can plant a symlink: `/var/lib/reverse-bin` and `keys/` are root's, everything below them is written as the service user.

## Per app (detector)

Every app runs as

```sh
unshare --map-current-user --pid --fork --mount-proc --ipc --uts --kill-child -- \
  /usr/lib/reverse-bin/landrun --best-effort <policy> --env NAME... -- /bin/sh -c '"$@"; exit $?' sh <command>
```

`sh` is the namespace's PID 1, so the app itself receives SIGTERM.

- [x] Own PID namespace with a private `/proc`: no view of host or sibling processes; `--kill-child` ends every descendant, including ones that leave the process group.
- [x] Own IPC and UTS namespaces; `--map-current-user` maps to the service UID, not root.
- [x] Environment values pass by name: secrets never appear in `/proc/*/cmdline`.
- [x] The detector refuses to plan below Landlock ABI 6 (Linux 6.12), where `landrun --best-effort` would silently run without a sandbox.
- [x] `unshare` and `landrun` are absolute paths resolved by the detector, never through the app's `PATH`; `LD_*`, `GCONV_PATH` and `GLIBC_TUNABLES` in an app's env are refused (they would act before the sandbox).
- [x] `REVERSE_BIN_HOST` must be a loopback or wildcard IP.

Landlock policy:

| Path | Access |
|---|---|
| `/bin`, `/usr`, `/lib`, `/lib64`, `/proc`, `/sys/fs/cgroup`, app directory | read, execute |
| app `data/` (if a real directory, not a symlink) | read, write, execute |
| `/etc`, `/sys` (not static apps), the resolv.conf target's directory | read |
| `/dev` | read, write |
| static apps: `/run/reverse-bin/static-apps/app-<hash>/` | read, write (their socket) |
| network | unrestricted, except none for static apps |

- [x] App source is read-only to the running app; only `--as-app-dev` and rb-ssh sessions get it writable.
- [x] The detector reads `.env`, `secrets.enc.json` and entry points through Go `os.Root`, so a symlink out of the app directory is an error; `SOCKET_PATH` must stay inside it and hold no braces.
- [x] `/var/lib/reverse-bin/keys` is outside every policy.
- [ ] Landlock does not mediate metadata syscalls (`chmod`, `chown`, `utimensat`, `stat`): an app can loosen the mode of a file it owns outside its allowlist.
- [ ] Below ABI 9 (Linux 7.1) apps can connect to any pathname unix socket the service user can open, such as the D-Bus system bus.
- [ ] Executable apps can bind any port on the shared host network, on any interface (`REVERSE_BIN_HOST=0.0.0.0` in an app's env); separate bind and connect policy would close this.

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
