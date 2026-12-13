#!/bin/sh
# Verify the packaged fork redirects a TCP listener to a private Unix socket.
set -eu
bin=$1
[ -x "$bin" ] || { echo "missing executable: $bin" >&2; exit 1; }
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT INT TERM
mkdir "$dir/tmp"
UPROOT_TMP_DIR=$dir/tmp timeout 10 "$bin" -r / -p "*:$dir/" -- /usr/bin/python3 - "$dir/18080.sock" <<'PY'
import os, socket, stat, sys

path = sys.argv[1]
with socket.socket() as listener:
    listener.bind(("127.0.0.1", 18080))
    assert not os.path.lexists(path), "socket exposed before listen()"
    listener.listen()
    mode = os.stat(path).st_mode
    assert stat.S_ISSOCK(mode) and stat.S_IMODE(mode) == 0o600, oct(mode)
    with socket.socket(socket.AF_UNIX) as client:
        client.connect(path)
        with listener.accept()[0] as connection:
            connection.sendall(b"ok")
            assert client.recv(2, socket.MSG_WAITALL) == b"ok"
PY
