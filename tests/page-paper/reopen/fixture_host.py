"""Disposable loopback fixture. This is not InkNotebook or the Swift writer."""
from concurrent.futures import Future
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from queue import Queue
from threading import Thread
from uuid import uuid4
import json
import os


class PaperFiles:
    def __init__(self, directory, page):
        self.directory = Path(directory)
        self.activate(page)

    def activate(self, page):
        self.page = page
        self.session = str(uuid4()).upper()
        self.path = self.directory / (page + ".folio-paper")

    def read(self):
        try:
            record = self.path.read_bytes()
        except FileNotFoundError:
            return "blank"
        for template in ("blank", "ruled", "grid", "dot-grid"):
            if record == self.encode(template):
                return template
        return ""

    def encode(self, template):
        return f"folio-paper/1\n{self.page}\n{template}\n".encode()

    def state(self):
        return dict(page=self.page, session=self.session, templateId=self.read())

    def apply(self, request):
        if request["page"] != self.page:
            return "wrong-page"
        if request["session"] != self.session:
            return "expired"
        template = request["templateId"]
        current = self.read()
        if not current or template not in ("blank", "ruled", "grid", "dot-grid"):
            return "invalid"
        if template != current:
            staging = self.directory / "pending"
            try:
                staging.write_bytes(self.encode(template))
                staging.replace(self.path)
            except OSError:
                return "refused"
        self.activate(self.page)
        return "accepted"


class Endpoint(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, data):
        self.send_response(200)
        self.send_header("Access-Control-Allow-Origin", self.server.origin)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(json.dumps(data).encode())

    def do_GET(self):
        if self.path != "/state" or self.headers.get("Origin") != self.server.origin:
            return self.send_error(403)
        self.reply(self.server.files.state())

    def do_POST(self):
        if self.path != "/save" or self.headers.get("Origin") != self.server.origin:
            return self.send_error(403)
        count = int(self.headers.get("Content-Length", 0))
        if not 0 < count <= 512:
            return self.send_error(400)
        response = Future()
        self.server.requests.put((json.loads(self.rfile.read(count)), response))
        self.reply({"ok": response.result(timeout=30)})


def serve(pipe, directory, page, port, origin):
    """A fresh process has only the page ID and synthetic directory, never the answer."""
    files = PaperFiles(directory, page)
    with ThreadingHTTPServer(("127.0.0.1", port), Endpoint) as server:
        server.origin = origin
        server.files = files
        server.requests = Queue()
        Thread(target=server.serve_forever, args=(0.05,), daemon=True).start()
        pipe.send((os.getpid(), files.state()))
        held = None
        while True:
            op, value = pipe.recv()
            if op == "stop":
                server.shutdown()
                pipe.send(held is None and server.requests.empty())
                return
            if op == "take":
                assert held is None
                request, held = server.requests.get(timeout=8)
                result = request
            elif op == "activate":
                files.activate(value)
                result = files.state()
            elif op == "process":
                assert held is not None
                outcome = files.apply(request)
                result = outcome, files.state()
            elif op == "reply":
                held.set_result(outcome == "accepted")
                held = None
                result = True
            elif op == "replay":
                result = files.apply(value)
            elif op == "idle":
                result = held is None and server.requests.empty()
            else:
                raise ValueError(op)
            pipe.send(result)
