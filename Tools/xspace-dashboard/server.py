#!/usr/bin/env python3
"""Chotta Tirri dashboard: a small web server on the Mac's local network (port 8787) for the owner to run the X Space bot
from his phone or the Mac. No passcode (the owner's choice, 29 Nov): anyone on the same Wi-Fi can open it. Only the local
network: no tunnels or port forwarding. Run: python3 server.py [--port 8787] [--host 0.0.0.0]."""
import argparse
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import core  # noqa: E402
import dj  # noqa: E402

PAGE = (Path(__file__).parent / "index.html").read_text()
MAX_BODY = 256 * 1024


def make_handler(actions=None, deejay=None):
    actions = actions or core
    deejay = deejay or dj

    class Handler(BaseHTTPRequestHandler):
        server_version = "XSpaceDashboard/1"

        # Nothing about requests is logged: the Personality and note texts go through here.
        def log_message(self, *args):
            pass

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
                return self._send(200, PAGE, "text/html")
            if path == "/spotify/callback":
                # Spotify sends the owner back here after he signs in on this Mac (PKCE).
                from urllib.parse import parse_qs, urlparse
                query = parse_qs(urlparse(self.path).query)
                try:
                    if query.get("error"):
                        raise ValueError(query["error"][0])
                    deejay.finish_login(query.get("code", [""])[0], query.get("state", [""])[0])
                    message = "Spotify connected. You can close this tab."
                except Exception as error:  # noqa: BLE001
                    message = "Spotify didn't connect: " + str(error)
                return self._send(200, f"<!doctype html><meta name=viewport content='width=device-width'><body style='font:18px system-ui;background:#0f1115;color:#eee;padding:24px'>{message}</body>", "text/html")
            if not path.startswith("/api/"):
                return self._send(404, {"error": "not found"})
            try:
                if path == "/api/status":
                    result = actions.status()
                    result["master"] = actions.master_state()
                    return self._send(200, result)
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
                if path == "/api/dj/status":
                    return self._send(200, deejay.status())
            except Exception as error:  # noqa: BLE001
                return self._send(500, {"error": str(error)})
            return self._send(404, {"error": "not found"})

        def do_POST(self):
            path = self.path.split("?")[0]
            try:
                body = self._body()
            except (ValueError, json.JSONDecodeError):
                return self._send(400, {"error": "bad request"})
            # A page on another site can't add this header to a request here.
            if self.headers.get("X-XSD") != "1":
                return self._send(403, {"error": "missing header"})
            try:
                if path == "/api/dj/command":
                    return self._send(200, deejay.command(body.get("action"), body.get("query")))
                if path == "/api/dj/track":
                    return self._send(200, deejay.track(body.get("mode"), body.get("uri", ""), body.get("title", ""), body.get("artist", ""), body.get("artworkURL", "")))
                if path == "/api/dj/search":
                    return self._send(200, deejay.search(body.get("query", "")))
                if path == "/api/dj/queue":
                    return self._send(200, deejay.queue_edit(body.get("op"), body.get("index"), body.get("from"), body.get("to")))
                if path == "/api/dj/settings":
                    return self._send(200, deejay.settings(body.get("set") or {}))
                if path == "/api/dj/keys":
                    return self._send(200, deejay.save_keys(body.get("clientId", ""), body.get("clientSecret", "")))
                if path == "/api/dj/connect":
                    return self._send(200, deejay.open_login())
                if path == "/api/dj/disconnect":
                    return self._send(200, deejay.disconnect())
                if path == "/api/master":
                    return self._send(200, actions.master(bool(body.get("on"))))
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
    core.start_space_watcher(f"http://localhost:{args.port}/")
    server = ThreadingHTTPServer((args.host, args.port), make_handler())
    print(f"Chotta Tirri dashboard on port {args.port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
