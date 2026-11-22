#!/usr/bin/env python3
"""Caddy's on-demand TLS ask endpoint, on a unix socket.

Usage: allow-domain.py SOCKET APP_ROOT --allowed-suffix .SUFFIX

GET /allow-domain?domain=NAME answers 200 when NAME is APP.SUFFIX and
APP_ROOT/APP is a directory (APP of letters, digits and "-"), or NAME is the
apex or www.SUFFIX and APP_ROOT/www exists; 403 otherwise. GET /health is 200.
"""

import os
import re
import sys
from http.server import BaseHTTPRequestHandler
from socketserver import ThreadingMixIn, UnixStreamServer
from urllib.parse import parse_qs, urlparse

LABEL = re.compile(r"[a-z0-9-]+")


class Handler(BaseHTTPRequestHandler):
    timeout = 5  # an idle or slow client must not hold the endpoint

    def do_GET(self):
        url = urlparse(self.path)
        if url.path == "/health":
            return self.reply(200)
        if url.path != "/allow-domain":
            return self.reply(404)
        domain = parse_qs(url.query).get("domain", [""])[0].strip().lower().rstrip(".")
        app = "www" if domain in (SUFFIX[1:], "www" + SUFFIX) else domain.removesuffix(SUFFIX)
        ok = domain.endswith(SUFFIX) or app == "www"
        self.reply(200 if ok and LABEL.fullmatch(app) and os.path.isdir(os.path.join(ROOT, app)) else 403)

    def reply(self, status):
        self.send_response(status)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *_):
        pass


class Server(ThreadingMixIn, UnixStreamServer):
    daemon_threads = True


if __name__ == "__main__":
    if len(sys.argv) != 5 or sys.argv[3] != "--allowed-suffix":
        sys.exit(__doc__)
    SOCKET, ROOT, SUFFIX = sys.argv[1], sys.argv[2], "." + sys.argv[4].strip().lower().strip(".")
    try:
        os.unlink(SOCKET)  # a stale socket from a previous run
    except FileNotFoundError:
        pass
    Server(SOCKET, Handler).serve_forever()
