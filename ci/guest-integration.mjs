// Runs scripts/integration-deb.sh on unkernel: Linux 7.3 with Landlock ABI
// 11 as a wasm VM, for hosts whose kernel is older (CI). argv[2] holds the
// cross-built pkg.deb (arm64, unkernel's user space) and it.sh. The guest
// exit code is the result.
import { createKernel, directBackend, fetchDistro, nodeFs } from 'unkernel';

const vm = await createKernel({
  distro: await fetchDistro('debian'), memoryMiB: 3072, net: directBackend(),
});

// run runs script under sh as root, echoing its output; true on exit 0.
async function run(script) {
  const { stdout, stderr, exitCode, signal } =
    await vm.exec('sh', ['-ec', script], { user: 'root' });
  process.stdout.write(stdout);
  process.stderr.write(stderr);
  return !signal && exitCode === 0;
}
try {
  await vm.mount('/work', nodeFs(process.argv[2]), { readOnly: true });
  // unkernel's PID 1 is its own init, which cannot be systemd. systemd runs
  // as PID 1 of new PID and mount namespaces instead, as in a container;
  // the test runs inside them. systemctl needs systemd's socket, then
  // --wait returns when boot has finished; degraded is
  // systemd-modules-load, which has no modules to load here.
  const ok = await run(`
    apt-get -qq update
    DEBIAN_FRONTEND=noninteractive apt-get -qq install -y --no-install-recommends \
      systemd dbus curl ca-certificates gpg iproute2 python3 adduser \
      libcap2-bin util-linux procps unattended-upgrades >/dev/null
    setsid unshare --pid --fork --mount --mount-proc sh -c \
      'mount -t tmpfs tmpfs /run && mkdir /run/lock && exec /usr/lib/systemd/systemd' \
      </dev/null >/tmp/systemd.log 2>&1 &
    for _ in $(seq 100); do pid=$(pgrep -xo systemd) && break; sleep 0.1; done
    [ -n "$pid" ] || { cat /tmp/systemd.log; exit 1; }
    echo "$pid" > /tmp/systemd.pid
    for _ in $(seq 300); do [ -S /proc/$pid/root/run/systemd/private ] && break; sleep 0.1; done
    state=$(nsenter -t "$pid" -a timeout 300 systemctl is-system-running --wait || :)
    case $state in running|degraded) ;; *) echo "systemd: $state"; exit 1 ;; esac
  `) && await run(`
    exec nsenter -t "$(cat /tmp/systemd.pid)" -a env REVERSE_BIN_TEST_NO_GVX=1 sh /work/it.sh /work/pkg.deb
  `);
  process.exitCode = ok ? 0 : 1;
} finally {
  vm.stop();
}
