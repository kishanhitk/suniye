"""page.py <port> <log> [<certificate> <key>]: serves this folder on 127.0.0.1 and writes what the page reports into the log."""
import http.server
import ssl
import sys
import time
from urllib.parse import unquote

PORT, LOG = int(sys.argv[1]), sys.argv[2]


class Page(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        if not self.path.startswith("/log?"):
            return super().do_GET()
        with open(LOG, "a", encoding="utf-8") as log:
            log.write(f"{time.time():.1f} {unquote(self.path[5:])}\n")
        self.send_response(204)
        self.end_headers()

    def log_message(self, *_):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Page)
if len(sys.argv) > 3:
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(sys.argv[3], sys.argv[4])
    server.socket = tls.wrap_socket(server.socket, server_side=True)
server.serve_forever()
