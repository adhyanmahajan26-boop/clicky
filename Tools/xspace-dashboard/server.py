#!/usr/bin/env python3
"""Chotta Tirri dashboard: a small web server on the Mac's local network (port 8787), behind a passcode, for the owner
to run the X Space bot from his phone or the Mac. Only the local network: no tunnels or port forwarding.
Run: python3 server.py [--port 8787] [--host 0.0.0.0]. The passcode is in ~/Library/Application Support/VelloXSpace/dashboard-code.txt."""
import argparse
import json
import sys
from http import cookies
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import core  # noqa: E402

PAGE = (Path(__file__).parent / "index.html").read_text()
LOGIN = (Path(__file__).parent / "login.html").read_text()
COOKIE = "xsd"
MAX_BODY = 256 * 1024


def make_handler(sessions, actions=None):
    actions = actions or core

    class Handler(BaseHTTPRequestHandler):
        server_version = "XSpaceDashboard/1"

        # Nothing about requests is logged: the Personality and note texts go through here.
        def log_message(self, *args):
            pass

        def _token(self):
            jar = cookies.SimpleCookie(self.headers.get("Cookie", ""))
            return jar[COOKIE].value if COOKIE in jar else None

        def _authed(self):
            return sessions.valid(self._token())

        def _send(self, code, body, kind="application/json", extra=None):
            data = body if isinstance(body, bytes) else (json.dumps(body) if kind == "application/json" else body).encode()
            self.send_response(code)
            self.send_header("Content-Type", kind + ("; charset=utf-8" if "json" in kind or "html" in kind else ""))
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Frame-Options", "DENY")
            self.send_header("Referrer-Policy", "no-referrer")
            for k, v in (extra or {}).items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(data)

        def _body(self):
            length = int(self.headers.get("Content-Length") or 0)
            if length > MAX_BODY:
                raise ValueError("too big")
            raw = self.rfile.read(length) if length else b"{}"
            return json.loads(raw or b"{}")

        def do_GET(self):
            path = self.path.split("?")[0]
            if path in ("/", "/index.html"):
                return self._send(200, PAGE if self._authed() else LOGIN, "text/html")
            if not path.startswith("/api/"):
                return self._send(404, {"error": "not found"})
            if not self._authed():
                return self._send(401, {"error": "log in"})
            try:
                if path == "/api/status":
                    return self._send(200, actions.status())
                if path == "/api/settings":
                    return self._send(200, {"settings": actions.read_settings(), "liveNow": sorted(core.LIVE_NOW)})
                if path == "/api/personality":
                    return self._send(200, {"text": actions.read_personality()})
                if path == "/api/note":
                    state = actions.load_state()
                    return self._send(200, {"intensity": state["intensity"], "style": state["style"], "presets": core.STYLES,
                                            "guard": core.GUARD})
                if path == "/api/clips":
                    return self._send(200, actions.clips())
            except Exception as error:  # noqa: BLE001
                return self._send(500, {"error": str(error)})
            return self._send(404, {"error": "not found"})

        def do_POST(self):
            path = self.path.split("?")[0]
            client = self.client_address[0]
            try:
                body = self._body()
            except (ValueError, json.JSONDecodeError):
                return self._send(400, {"error": "bad request"})
            if path == "/login":
                token, result = sessions.login(body.get("code", ""), client)
                if not token:
                    return self._send(429 if result == "locked" else 403, {"error": "Too many tries, wait a minute" if result == "locked" else "Wrong code"})
                return self._send(200, {"ok": True}, extra={"Set-Cookie": f"{COOKIE}={token}; HttpOnly; SameSite=Strict; Path=/; Max-Age=43200"})
            if path == "/logout":
                sessions.logout(self._token())
                return self._send(200, {"ok": True}, extra={"Set-Cookie": f"{COOKIE}=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0"})
            if not self._authed():
                return self._send(401, {"error": "log in"})
            # A page on another site can't add this header to a request here.
            if self.headers.get("X-XSD") != "1":
                return self._send(403, {"error": "missing header"})
            try:
                if path == "/api/bot":
                    return self._send(200, actions.bot(body.get("action")))
                if path == "/api/watchdog":
                    return self._send(200, actions.watchdog(bool(body.get("on"))))
                if path == "/api/say":
                    return self._send(200, actions.say(body.get("text", "")))
                if path == "/api/brain":
                    return self._send(200, actions.set_brain(body.get("brain")))
                if path == "/api/setting":
                    result = actions.set_setting(body.get("key"), body.get("value"))
                    if body.get("key") == "banter":
                        actions.apply_note(banter=result["value"])
                    return self._send(200, result)
                if path == "/api/personality":
                    return self._send(200, actions.save_personality(body.get("text", "")))
                if path == "/api/note":
                    return self._send(200, actions.apply_note(style=body.get("style"), intensity=body.get("intensity")))
                if path == "/api/clips":
                    return self._send(200, actions.clips(body.get("phrases")))
                if path == "/api/clip/play":
                    return self._send(200, actions.play_clip())
            except ValueError as error:
                return self._send(400, {"error": str(error)})
            except Exception as error:  # noqa: BLE001
                return self._send(500, {"error": str(error)})
            return self._send(404, {"error": "not found"})

    return Handler


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=8787)
    args = parser.parse_args()
    sessions = core.Sessions(core.ensure_code())
    server = ThreadingHTTPServer((args.host, args.port), make_handler(sessions))
    print(f"Chotta Tirri dashboard on port {args.port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
