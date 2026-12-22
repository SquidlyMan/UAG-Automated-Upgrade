#!/usr/bin/env python3
"""Loopback stand-ins for the real-browser test of the SAML sign-in
(tests/UAD.Fix0104.RealBrowser.Tests.ps1). Nothing here is a UAG or an
identity provider: three small TLS servers on loopback addresses which answer
the few requests the browser login makes.

  appliance A   https://127.0.0.1:<port_a>
  appliance B   https://127.0.0.2:<port_b>
  identity      https://127.0.0.3:<port_i>

An appliance sends its SAML start to the identity stand-in, which "signs in"
at once when the browser shows no session cookie of its own (counted as
interactive: a person would type a password here) and passes straight through
when it does (counted as silent). The counts are read at /counts.

Its session cookie has no expiry by default, as a sign-in session has. GET
/mode?persist=1 makes it a persistent cookie (Max-Age), as an identity
provider which remembers a browser for longer sets one; /mode?persist=0 sets
the default back. Chrome 158 and later write a cookie with no expiry into the
profile at a graceful close and drop it at the next start, so only a
persistent cookie carries a sign-in from one run to the next on a kept folder.

Usage: saml_stub.py <cert.pem> <key.pem> <port_a> <port_b> <port_i>
"""
import http.server
import json
import secrets
import ssl
import sys
import threading
import urllib.parse

COUNTS = {"interactive": 0, "silent": 0}
MODE = {"persist": False}
SESSIONS = {}          # appliance host:port -> set of valid JSESSIONID values
LOCK = threading.Lock()


def cookies_of(handler):
    out = {}
    for part in (handler.headers.get("Cookie") or "").split(";"):
        if "=" in part:
            k, v = part.strip().split("=", 1)
            out[k] = v
    return out


class Base(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def send(self, status, body=b"", ctype="text/html", headers=()):
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        if body:
            self.wfile.write(body)

    def redirect(self, where, headers=()):
        self.send(302, b"", headers=[("Location", where)] + list(headers))


class Appliance(Base):
    idp = ""

    def me(self):
        return "%s:%d" % self.server.server_address

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        if length:
            self.rfile.read(length)
        if self.path.startswith("/rest/v1/jwt/login"):
            # Admin SAML is on: the password login answers with a redirect.
            self.redirect("/saml2/authenticate?registrationId=admin")
        else:
            self.send(404, b"{}", "application/json")

    def do_GET(self):
        path = urllib.parse.urlparse(self.path).path
        base = "https://" + self.me()
        if path == "/saml2/authenticate":
            self.redirect(self.idp + "/sso?back=" + urllib.parse.quote(base + "/acs", safe=""))
        elif path == "/acs":
            sid = secrets.token_hex(8)
            with LOCK:
                SESSIONS.setdefault(self.me(), set()).add(sid)
            self.redirect("/admin/index.html", headers=[
                ("Set-Cookie", "JSESSIONID=%s; Path=/; Secure; HttpOnly" % sid),
                ("Set-Cookie", "XSRF-TOKEN=%s; Path=/; Secure" % secrets.token_hex(8))])
        elif path == "/admin/index.html":
            self.send(200, b"<html><title>admin stand-in</title><body>admin stand-in</body></html>")
        elif path == "/rest/v1/config/certs/ssl/details/admin":
            with LOCK:
                ok = cookies_of(self).get("JSESSIONID") in SESSIONS.get(self.me(), set())
            self.send(200 if ok else 401, b"{}", "application/json")
        else:
            self.send(404, b"not here")


class Identity(Base):
    def do_GET(self):
        url = urllib.parse.urlparse(self.path)
        if url.path == "/counts":
            with LOCK:
                body = json.dumps(COUNTS).encode()
            self.send(200, body, "application/json")
        elif url.path == "/mode":
            persist = urllib.parse.parse_qs(url.query).get("persist", ["0"])[0] == "1"
            with LOCK:
                MODE["persist"] = persist
            self.send(200, json.dumps(MODE).encode(), "application/json")
        elif url.path == "/sso":
            back = urllib.parse.parse_qs(url.query).get("back", [""])[0]
            if "IDPSESSION" in cookies_of(self):
                with LOCK:
                    COUNTS["silent"] += 1
                self.redirect(back)
            else:
                with LOCK:
                    COUNTS["interactive"] += 1
                # A session cookie: no Expires and no Max-Age, as a sign-in session has;
                # with /mode?persist=1 a persistent one.
                with LOCK:
                    life = "; Max-Age=3600" if MODE["persist"] else ""
                self.redirect(back, headers=[("Set-Cookie", "IDPSESSION=%s; Path=/; Secure; HttpOnly%s" % (secrets.token_hex(8), life))])
        else:
            self.send(404, b"not here")


def serve(address, port, handler, cert, key):
    srv = http.server.ThreadingHTTPServer((address, port), handler)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(cert, key)
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


def main():
    cert, key, pa, pb, pi = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5])
    Appliance.idp = "https://127.0.0.3:%d" % pi
    serve("127.0.0.1", pa, Appliance, cert, key)
    serve("127.0.0.2", pb, Appliance, cert, key)
    serve("127.0.0.3", pi, Identity, cert, key)
    print("ready", flush=True)
    threading.Event().wait()


if __name__ == "__main__":
    main()
