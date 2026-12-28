#!/usr/bin/env python3
"""Check `/pair` in line mode against a stub daemon on a spare port.

The pairing server now answers `POST /v1/pair` with one link per reachable
address, each carrying its own one-use code. This script starts a stub that
speaks that reply (and, with `--legacy`, the older single-code reply), points a
data directory at it through `serve.json`, and runs `oi` with `/pair` piped in.

    python3 pair_check.py ./oi
    python3 pair_check.py ./oi --legacy
"""

import argparse
import json
import os
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

NEW_LINKS = [
    {"url": "http://127.0.0.1:%d", "code": "LOCAL-AAA111"},
    {"url": "https://public.example.test", "code": "REMOTE-BBB222"},
]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path == "/health":
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"ok")
        elif self.path == "/openapi.json" and self.headers.get("Authorization") == "Bearer test-token":
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"{}")
        else:
            self.send_response(401)
            self.end_headers()

    def do_POST(self):
        if self.path != "/v1/pair":
            self.send_response(404)
            self.end_headers()
            return
        body = json.dumps(self.server.reply).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def main():
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8", errors="replace")
    ap = argparse.ArgumentParser()
    ap.add_argument("binary")
    ap.add_argument("--legacy", action="store_true")
    args = ap.parse_args()

    srv = HTTPServer(("127.0.0.1", 0), Handler)  # port 0: a spare port
    port = srv.server_address[1]
    if args.legacy:
        srv.reply = {"code": "ONE-CODE-333", "expires_in": 300, "name": "testbox",
                     "urls": ["http://127.0.0.1:%d" % port, "https://public.example.test"]}
    else:
        links = [dict(l) for l in NEW_LINKS]
        links[0]["url"] = links[0]["url"] % port
        srv.reply = {"code": "shared-unused", "expires_in": 300, "name": "testbox", "links": links}
    threading.Thread(target=srv.serve_forever, daemon=True).start()

    tmp = tempfile.mkdtemp(prefix="oi-pair-")
    data_dir = os.path.join(tmp, "data", "oi")
    os.makedirs(data_dir)
    with open(os.path.join(data_dir, "serve.json"), "w", encoding="utf-8") as f:
        json.dump({"url": "http://127.0.0.1:%d" % port, "token": "test-token",
                   "pid": 1, "port": port, "web": True, "tunnel": False}, f)

    env = os.environ.copy()
    env.update({"XDG_DATA_HOME": os.path.join(tmp, "data"),
                "XDG_CONFIG_HOME": os.path.join(tmp, "config"),
                "HOME": tmp, "OI_OFFLINE": "1"})
    proc = subprocess.run([os.path.abspath(args.binary), "--db", os.path.join(tmp, "oi.db")],
                          input="/pair\n/exit\n", text=True, capture_output=True, env=env, timeout=60)
    out = proc.stdout + proc.stderr
    print(out)
    local = "http://127.0.0.1:%d/auth/connect/LOCAL-AAA111" % port
    remote = "https://public.example.test/auth/connect/REMOTE-BBB222"
    checks = []
    if args.legacy:
        checks.append(("one shared code stated", "every link below shares it" in out))
        checks.append(("This machine heading", "This machine (open this link here):" in out))
        checks.append(("Another device heading", "Another device:" in out))
        checks.append(("local link uses the shared code", local.replace("LOCAL-AAA111", "ONE-CODE-333") in out))
        checks.append(("remote link uses the same code",
                       "https://public.example.test/auth/connect/ONE-CODE-333" in out))
        checks.append(("QR carries the public address", "The QR code carries https://public.example.test" in out))
    else:
        checks.append(("This machine heading", "This machine (open this link here):" in out))
        checks.append(("Another device heading", "Another device:" in out))
        checks.append(("local link has its own code", local in out))
        checks.append(("remote link has its own code", remote in out))
        checks.append(("the two codes differ", "LOCAL-AAA111" in out and "REMOTE-BBB222" in out
                       and "LOCAL-AAA111" != "REMOTE-BBB222"))
        checks.append(("QR carries the public address",
                       "The QR code carries https://public.example.test" in out))
    ok = True
    for name, passed in checks:
        print(("[PASS]" if passed else "[FAIL]") + " " + name)
        ok = ok and passed
    srv.shutdown()
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
