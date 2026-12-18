"""Loopback-only transport to one serialized editor. Its files live outside the web root."""
import json
import mimetypes
import subprocess
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Lock
from pathlib import Path
from urllib.parse import urlsplit

stage = Path(sys.argv[1]).resolve()
port = int(sys.argv[2])
host = f"127.0.0.1:{port}"
serial = Lock()
files = {p.name: p for p in (stage / "web").iterdir()
         if p.is_file() and not p.name.startswith(".")}


class Request(BaseHTTPRequestHandler):
    def reply(self, body, kind):
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = urlsplit(self.path).path
        asset = files.get("index.html" if path == "/" else path[1:])
        if self.headers.get("Host") != host or not asset:
            self.send_error(404)
            return
        self.reply(asset.read_bytes(), mimetypes.guess_type(asset.name)[0] or "application/octet-stream")

    def do_POST(self):
        if (self.path != "/edit" or self.headers.get("Host") != host
                or self.headers.get("Origin") != f"http://{host}"
                or self.headers.get_content_type() != "application/json"):
            self.send_error(403)
            return
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= 65536:
                raise ValueError
            payload = json.loads(self.rfile.read(size))
            if not isinstance(payload, dict):
                raise ValueError
            line = json.dumps(payload, allow_nan=False).encode()
        except (ValueError, RecursionError):
            self.send_error(400)
            return
        try:
            with serial:
                editor.stdin.write(line + b"\n")
                editor.stdin.flush()
                answer = editor.stdout.readline()
            if not answer:
                raise BrokenPipeError
        except BrokenPipeError:
            self.send_error(503)
            return
        self.reply(answer, "application/json")


with ThreadingHTTPServer(("127.0.0.1", port), Request) as server, subprocess.Popen(
    [str(stage / "preview"), str(stage / "notes")], stdin=subprocess.PIPE, stdout=subprocess.PIPE
) as editor:
    print(f"Disposable Exact preview at http://{host}/", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        editor.stdin.close()
        if editor.wait(timeout=5) != 0:
            raise RuntimeError("Editor failed during shutdown")
