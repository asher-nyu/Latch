#!/bin/sh
# Real WebKit POSTs, synthetic credentials and simulated sign-in responses.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/latch-same-path.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
/usr/bin/openssl req -new -x509 -nodes -days 1 -newkey rsa:2048 \
    -subj /CN=127.0.0.1 -addext subjectAltName=IP:127.0.0.1 \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null

python3 - "$tmp" <<'PY'
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import ssl, subprocess, sys, threading
from urllib.parse import parse_qs

root = Path(sys.argv[1])
tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
tls.load_cert_chain(root / 'cert.pem', root / 'key.pem')
(root / 'cert.der').write_bytes(ssl.PEM_cert_to_DER_cert((root / 'cert.pem').read_text()))

forms = """
<form method="post">
  <input name="username" autocomplete="username" required>
  <input name="password" type="password" autocomplete="current-password" required>
  <label><input type="checkbox" id="remember">Remember me</label>
  <button type="submit" name="login" value="login"><span>Log in</span></button>
</form>
<form method="post">
  <input name="email" type="email" autocomplete="email">
  <input name="password" type="password" autocomplete="new-password">
  <button type="submit" name="register">Register</button>
</form>
"""

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args): pass

    def page(self, state, html):
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Security-Policy', "default-src 'none'; form-action 'self'; base-uri 'none'")
        self.end_headers()
        self.wfile.write(f'<!doctype html><body data-state="{state}">{html}'.encode())

    def do_GET(self):
        if self.path != '/my-account/':
            return self.send_error(404)
        self.page('login', forms)

    def do_POST(self):
        if self.path != '/my-account/':
            return self.send_error(404)
        fields = parse_qs(self.rfile.read(int(self.headers['Content-Length'])).decode())
        password = fields.pop('password', [])
        if fields != {'username': ['buyer@example.invalid'], 'login': ['login']}:
            return self.send_error(400)
        if password == ['fixture-rejected']:
            self.page('denied', '<div role="alert">Incorrect password</div>' + forms)
        elif password == ['fixture-accepted']:
            self.page('account', '<div role="alert">  </div><main>Signed in</main>')
        else:
            self.send_error(400)

with ThreadingHTTPServer(('127.0.0.1', 0), Handler) as server:
    server.socket = tls.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    sys.exit(subprocess.run(['swift', 'Tests/SamePathTests.swift', str(root / 'cert.der'),
                             str(server.server_port)]).returncode)
PY
