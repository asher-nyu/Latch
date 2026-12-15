#!/bin/sh
# A real HTTPS document and iframe exercise WebKit's own origin and hit testing.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/latch-popup.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
/usr/bin/openssl req -new -x509 -nodes -days 1 -newkey rsa:2048 \
    -subj /CN=127.0.0.1 -addext subjectAltName=IP:127.0.0.1 \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null

python3 - "$tmp" <<'PY'
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import ssl, subprocess, sys, threading

root = Path(sys.argv[1])
tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
tls.load_cert_chain(root / 'cert.pem', root / 'key.pem')
(root / 'cert.der').write_bytes(ssl.PEM_cert_to_DER_cert((root / 'cert.pem').read_text()))

login = """
<form method="post"><h1>Log in or create account</h1>
<button type="button">Continue with Google</button>
<input type="email" autocomplete="username">
<input type="password" autocomplete="current-password">
<button type="submit">Log in</button></form>
"""
pages = {
    '/': '<style>body{margin:0}iframe{width:440px;height:320px;border:0}</style>',
    '/login_iframe': login,
    '/signup': login.replace('current-password', 'new-password').replace('>Log in<', '>Create account<'),
    '/nested': '<div role="dialog"><iframe src="/login_iframe" width="400" height="290"></iframe></div>',
}

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args): pass

    def do_GET(self):
        if self.path not in pages:
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Security-Policy', "default-src 'none'; style-src 'unsafe-inline'; "
                         "frame-src https://127.0.0.1:*; form-action 'none'; base-uri 'none'")
        self.end_headers()
        self.wfile.write(('<!doctype html>' + pages[self.path]).encode())

# A second port makes an actual cross-origin frame without leaving this Mac.
ports = []
for _ in range(2):
    server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    server.socket = tls.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    ports.append(str(server.server_port))
sys.exit(subprocess.run(['swift', 'Tests/PopupTests.swift', str(root / 'cert.der'), *ports]).returncode)
PY
