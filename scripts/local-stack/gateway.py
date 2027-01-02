#!/usr/bin/env python3
"""本地前缀网关：把 /qtcloud-auth /qtcloud-course /qtcloud-learn /qtclass
按线上网关口径去掉第一段前缀后转发到本机各 provider（Python 3 标准库）。"""

import http.client
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LISTEN_HOST = "127.0.0.1"
LISTEN_PORT = 8080

ROUTES = {
    "/qtcloud-auth": ("127.0.0.1", 8101),
    "/qtcloud-course": ("127.0.0.1", 8102),
    "/qtcloud-learn": ("127.0.0.1", 8103),
    "/qtclass": ("127.0.0.1", 8104),
}

HOP_BY_HOP = {
    "connection",
    "keep-alive",
    "proxy-authenticate",
    "proxy-authorization",
    "te",
    "trailers",
    "transfer-encoding",
    "upgrade",
    "host",
    "content-length",
}


class GatewayHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        sys.stderr.write("[gateway] %s - %s\n" % (self.address_string(), fmt % args))

    def _route(self, path):
        for prefix, target in ROUTES.items():
            if path == prefix or path.startswith(prefix + "/"):
                rest = path[len(prefix):]
                if rest == "":
                    rest = "/"
                return target, rest
        return None, None

    def _proxy(self):
        parsed = urllib.parse.urlsplit(self.path)
        target, rest = self._route(parsed.path)
        if target is None:
            body = b'{"error":"no route"}\n'
            self.send_response(404)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        upstream_path = rest
        if parsed.query:
            upstream_path += "?" + parsed.query

        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length > 0 else None

        headers = {}
        for key, value in self.headers.items():
            if key.lower() in HOP_BY_HOP:
                continue
            headers[key] = value

        conn = http.client.HTTPConnection(target[0], target[1], timeout=60)
        try:
            conn.request(self.command, upstream_path, body=body, headers=headers)
            resp = conn.getresponse()
            resp_body = resp.read()
            resp_headers = resp.getheaders()
        except Exception as exc:  # 上游未起或连接失败
            msg = ('{"error":"upstream unavailable","detail":%s}\n' % repr(str(exc))).encode()
            self.send_response(502)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(msg)))
            self.end_headers()
            self.wfile.write(msg)
            return
        finally:
            conn.close()

        self.send_response(resp.status, resp.reason)
        for key, value in resp_headers:
            if key.lower() in HOP_BY_HOP or key.lower() == "content-length":
                continue
            self.send_header(key, value)
        self.send_header("Content-Length", str(len(resp_body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(resp_body)

    def do_GET(self):
        if self.path == "/healthz":
            body = b'{"status":"ok"}\n'
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self._proxy()

    do_POST = _proxy
    do_PUT = _proxy
    do_PATCH = _proxy
    do_DELETE = _proxy
    do_HEAD = _proxy
    do_OPTIONS = _proxy


def main():
    server = ThreadingHTTPServer((LISTEN_HOST, LISTEN_PORT), GatewayHandler)
    sys.stderr.write("[gateway] listening on http://%s:%d\n" % (LISTEN_HOST, LISTEN_PORT))
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
