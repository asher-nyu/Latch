#!/bin/sh
# Two nonpersistent HTTPS origins, both on loopback. No Safari or system trust changes.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/latch-frame.XXXXXXXX")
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

style = """<!doctype html><style>
body { margin:0 }
iframe { border:0; width:440px; height:300px; display:block }
input { display:block; box-sizing:border-box; margin:16px; width:280px; height:36px }
[role=dialog] { position:fixed; left:490px; top:80px }
</style>"""
login = """
<form method="post" novalidate>
<input type="email" name="username" autocomplete="username">
<input type="password" name="password" autocomplete="current-password">
<button type="submit">Log in</button>
</form>"""
traps = '<input type="email" readonly><input type="password" readonly>'
redirected = """
<form novalidate data-test-id="login-form">
<input type="email" name="username" autocomplete="username" placeholder="Email or username">
<input type="password" placeholder="Password" aria-label="Password">
<button type="button" aria-label="Show password"></button>
<a href="/forgot">Forgot your password?</a>
<button type="submit">Log in</button>
<button type="button">Log in with SSO</button>
</form>"""
pages = {'/': traps, '/observe': traps, '/login': login, '/account-login': redirected,
         '/ambiguous': redirected.replace('Log in</button>', 'Continue</button>'),
         '/challenge': redirected.replace('placeholder="Password"', 'autocomplete="one-time-code"'),
         '/signup': login.replace('current-password', 'new-password').replace('Log in', 'Create account')}

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args): pass

    def do_GET(self):
        if self.path == '/_auth/login' and self.server.server_port == int(ports[0]):
            self.send_response(302)
            self.send_header('Location', 'https://127.0.0.1:' + ports[1] + '/account-login')
            self.end_headers()
            return
        if self.path not in pages:
            return self.send_error(404)
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Security-Policy', "default-src 'none'; style-src 'unsafe-inline'; "
                         "frame-src https://127.0.0.1:*; form-action 'none'; base-uri 'none'")
        self.end_headers()
        self.wfile.write((style + pages[self.path]).encode())

ports = []
for _ in range(2):
    server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    server.socket = tls.wrap_socket(server.socket, server_side=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    ports.append(str(server.server_port))
sys.exit(subprocess.run(['swift', 'Tests/ShutterstockFrameTests.swift', str(root / 'cert.der'), *ports]).returncode)
PY
