"""Hands commands to the test page and its answers back: server.py <port>.

The page asks for work itself, so the same way serves every browser, Safari too.
"""

import json
import pathlib
import queue
import socketserver
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

here = pathlib.Path(__file__).resolve().parent
commands = queue.Queue()
answers = {}
arrived = threading.Condition()
numbers = iter(range(1, 1_000_000))


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, status, body=b"", kind="application/json"):
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        files = {"/": "page.html", "/editors.js": "editors.js"}
        if self.path == "/next":
            try:
                self.reply(200, json.dumps(commands.get(timeout=10)).encode())
            except queue.Empty:
                self.reply(204)
        elif self.path in files and (here / files[self.path]).exists():
            kind = "text/html; charset=utf-8" if self.path == "/" else "text/javascript"
            self.reply(200, (here / files[self.path]).read_bytes(), kind)
        else:
            self.reply(404)

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path == "/answer":
            answer = json.loads(body)
            with arrived:
                answers[answer["id"]] = answer
                arrived.notify_all()
            self.reply(200)
        elif self.path == "/run":
            number = next(numbers)
            commands.put({"id": number, "code": body.decode()})
            with arrived:
                arrived.wait_for(lambda: number in answers, timeout=20)
                answer = answers.pop(number, {"error": "the page did not answer"})
            self.reply(200, json.dumps(answer).encode())
        else:
            self.reply(404)


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def server_bind(self):
        """Python asks for the name of the Mac here, before anybody can load a page. That can take half
        a minute, and a browser that came too early shows an error page instead."""
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


if __name__ == "__main__":
    Server(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
