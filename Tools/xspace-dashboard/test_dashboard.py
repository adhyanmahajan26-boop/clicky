"""Tests for the Chotta Tirri dashboard: run with python3 -m unittest test_dashboard (from this folder). Nothing here talks to
the app: a temporary home folder and a fake set of actions stand in for it."""
import json
import os
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

TMP = tempfile.mkdtemp()
os.environ["XSD_HOME"] = TMP
sys.path.insert(0, str(Path(__file__).parent))
import core  # noqa: E402
import dj  # noqa: E402
import server  # noqa: E402


class CoreTests(unittest.TestCase):
    def test_settings_are_checked(self):
        self.assertTrue(core.parse_setting("banter", "on"))
        self.assertFalse(core.parse_setting("repeatCheck", False))
        self.assertEqual(core.parse_setting("replyLength", "medium"), "medium")
        self.assertEqual(core.parse_setting("gapSeconds", "0.55"), 0.55)
        for key, value in [("gapSeconds", 9), ("voicePace", 0.2), ("replyLength", "huge"), ("banter", "maybe"), ("rm -rf", 1)]:
            with self.assertRaises(ValueError):
                core.parse_setting(key, value)

    def test_the_guard_and_stance_are_in_every_note(self):
        for style in core.STYLES.values():
            for banter in (True, False):
                note = core.compose_note(style, banter)
                self.assertIn(core.GUARD, note)
                self.assertIn(core.STANCE, note)
                self.assertIn(core.IDENTITY, note)
                self.assertIn(core.HUMOR, note)
                self.assertTrue(note.startswith(core.BASE_NOTE))
                self.assertEqual("no gaali" in note, not banter)

    def test_presets_and_a_custom_style(self):
        state, note = core.save_note(intensity="normal", banter=True)
        self.assertEqual(state["intensity"], "normal")
        self.assertIn(core.STYLES["normal"], note)
        self.assertEqual(core.NOTE_FILE.read_text(), note)
        state, note = core.save_note(style="Talk about cricket a lot.", banter=False)
        self.assertEqual(state["intensity"], "custom")
        self.assertIn("cricket", note)
        self.assertIn("no gaali", note)
        with self.assertRaises(ValueError):
            core.save_note(intensity="nuclear", banter=True)

    def test_personality_saves_keep_a_backup(self):
        core.IDEOLOGY_FILE.parent.mkdir(parents=True, exist_ok=True)
        core.IDEOLOGY_FILE.write_text("old")
        result = core.save_personality("new", now=1_800_000_000)
        self.assertEqual(core.IDEOLOGY_FILE.read_text(), "new")
        self.assertEqual((core.IDEOLOGY_BACKUPS / result["backup"]).read_text(), "old")
        second = core.save_personality("newer", now=1_800_000_000)
        self.assertNotEqual(second["backup"], result["backup"])

    def test_counters_start_at_the_last_join_and_hold_no_words(self):
        log = "\n".join([
            "10:00:00.000 📞 Space: joined as @a", "10:00:01.000 📞 Call: Chotta Tirri is speaking", "10:05:00.000 📞 Space: joined as @a",
            "10:05:02.000 📞 Space: words from Rahul", "10:05:03.000 📞 Call: Chotta Tirri is speaking (ears: x)",
            "10:05:09.000 📞 Space: held back a sentence (slur)", "10:05:10.000 📞 Space: the local model let this turn pass (x)",
        ])
        counts, last = core.log_counters(log)
        self.assertEqual((counts["spoken"], counts["turns"], counts["blocked"], counts["passed"]), (1, 1, 1, 1))
        self.assertEqual(last, "10:05:03")
        self.assertTrue(all(isinstance(v, int) for v in counts.values()))


class MasterTests(unittest.TestCase):
    def test_off_stops_the_watchdog_first_and_is_kept(self):
        order = []
        saved = core.watchdog, core.stop_call, core.start_call
        core.watchdog = lambda on: order.append(("watchdog", on))
        core.stop_call = lambda: order.append(("stop",)) or {"ok": True}
        core.start_call = lambda: order.append(("start",)) or {"ok": True}
        try:
            self.assertEqual(core.master(False)["master"], "off")
            self.assertEqual(order, [("watchdog", False), ("stop",)])
            self.assertEqual(core.master_state(), "off")
            order.clear()
            self.assertEqual(core.master(True)["master"], "on")
            self.assertEqual(order, [("start",), ("watchdog", True)])
            self.assertEqual(core.master_state(), "on")
        finally:
            core.watchdog, core.stop_call, core.start_call = saved


class SpaceWatcherTests(unittest.TestCase):
    def test_opens_once_per_space(self):
        opened = []
        watcher = core.SpaceWatcher(lambda: opened.append(1), quiet_reset=120)
        self.assertFalse(watcher.tick(False, -100, now=1))
        self.assertTrue(watcher.tick(True, -100, now=10))      # Brave's mic opens
        self.assertFalse(watcher.tick(True, -20, now=13))      # same Space
        self.assertFalse(watcher.tick(False, -100, now=60))    # a short quiet
        self.assertFalse(watcher.tick(False, -30, now=70))     # sound again, same Space
        self.assertFalse(watcher.tick(False, -100, now=100))
        self.assertFalse(watcher.tick(False, -100, now=300))   # 2+ minutes quiet: that Space is over
        self.assertTrue(watcher.tick(False, -25, now=400))     # sound after silence: a new Space
        self.assertEqual(len(opened), 2)


class DJTests(unittest.TestCase):
    def test_keys_are_private_and_checked(self):
        dj.save_keys("abc123def456")
        self.assertEqual(oct(dj.KEYS_FILE.stat().st_mode & 0o777), "0o600")
        self.assertEqual(dj.client_id(), "abc123def456")
        for bad in ("", "has space", "x" * 101, "semi;colon"):
            with self.assertRaises(ValueError):
                dj.save_keys(bad)

    def test_pkce_login_round_trip(self):
        import base64, hashlib, urllib.parse
        dj.save_keys("abc123def456")
        url = dj.login_url(now=1000)
        query = urllib.parse.parse_qs(urllib.parse.urlparse(url).query)
        self.assertEqual(query["redirect_uri"], ["http://127.0.0.1:8787/spotify/callback"])
        self.assertEqual(query["code_challenge_method"], ["S256"])
        state = query["state"][0]
        verifier = dj._pending[state][0]
        self.assertEqual(query["code_challenge"][0], base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode())
        sent = {}
        def post(form):
            sent.update(urllib.parse.parse_qs(form.decode()))
            return {"access_token": "a", "refresh_token": "r", "expires_in": 3600}
        dj.finish_login("thecode", state, post=post)
        self.assertEqual(sent["code_verifier"], [verifier])
        self.assertNotIn("client_secret", sent)
        self.assertTrue(dj.connected())
        self.assertEqual(oct(dj.TOKENS_FILE.stat().st_mode & 0o777), "0o600")
        with self.assertRaises(ValueError):
            dj.finish_login("thecode", state, post=post)  # a state is used once
        dj.disconnect()
        self.assertFalse(dj.connected())

    def test_settings_and_tracks_are_checked(self):
        self.assertEqual(dj.parse_settings({"enabled": 1, "maxQueue": "10", "permission": "hosts"}), {"enabled": True, "maxQueue": 10, "permission": "hosts"})
        for bad in ({"permission": "everyone"}, {"source": "youtube"}, {"rm": 1}):
            with self.assertRaises(ValueError):
                dj.parse_settings(bad)
        with self.assertRaises(ValueError):
            dj.track("play", "https://evil.example/x.mp3")
        with self.assertRaises(ValueError):
            dj.command("explode")


class FakeActions:
    """Records what the server asks for, instead of the app."""
    def __init__(self):
        self.calls = []

    def __getattr__(self, name):
        def call(*args, **kwargs):
            self.calls.append((name, args, kwargs))
            if name == "master_state":
                return "on"
            if name == "status":
                return {"running": True}
            if name == "load_state":
                return {"intensity": "full", "style": "x"}
            if name == "set_setting":
                return {"key": args[0], "value": args[1], "liveNow": True}
            if name == "bot" and args[0] not in ("start", "stop", "restart"):
                raise ValueError("start, stop or restart")
            return {"ok": True}
        return call


class ServerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.actions = FakeActions()
        cls.deejay = FakeActions()
        cls.httpd = ThreadingHTTPServer(("127.0.0.1", 0), server.make_handler(cls.actions, cls.deejay))
        cls.port = cls.httpd.server_address[1]
        threading.Thread(target=cls.httpd.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()

    def request(self, path, body=None, header=True):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(f"http://127.0.0.1:{self.port}{path}", data=data, method="POST" if body is not None else "GET")
        req.add_header("Content-Type", "application/json")
        if header:
            req.add_header("X-XSD", "1")
        try:
            with urllib.request.urlopen(req) as resp:
                return resp.status, resp.read().decode()
        except urllib.error.HTTPError as error:
            return error.code, error.read().decode()

    def test_no_login_any_more(self):
        status, body = self.request("/")
        self.assertEqual(status, 200)
        self.assertIn("Say this line", body)
        self.assertIn('id="master"', body)
        self.assertIn("Always on", body)
        self.assertEqual(self.request("/login", {"code": "1"})[0], 404)

    def test_status_carries_the_master_state(self):
        status, body = self.request("/api/status")
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body)["master"], "on")

    def test_controls(self):
        self.assertEqual(self.request("/api/say", {"text": "Haan bhai"})[0], 200)
        self.assertIn(("say", ("Haan bhai",), {}), self.actions.calls)
        self.assertEqual(self.request("/api/bot", {"action": "explode"})[0], 400)
        self.request("/api/setting", {"key": "banter", "value": False})
        self.assertTrue(any(c[0] == "apply_note" and c[2] == {"banter": False} for c in self.actions.calls))
        self.assertEqual(self.request("/api/master", {"on": False})[0], 200)
        self.assertIn(("master", (False,), {}), self.actions.calls)

    def test_dj_routes(self):
        self.assertEqual(self.request("/api/dj/command", {"action": "pause"})[0], 200)
        self.assertIn(("command", ("pause", None), {}), self.deejay.calls)
        self.assertEqual(self.request("/api/dj/connect", {})[0], 200)
        self.assertIn(("open_login", (), {}), self.deejay.calls)
        status, body = self.request("/spotify/callback?code=c&state=s")
        self.assertEqual(status, 200)
        self.assertIn(("finish_login", ("c", "s"), {}), self.deejay.calls)
        self.assertIn("DJ mode", self.request("/")[1])

    def test_posts_need_the_header(self):
        self.assertEqual(self.request("/api/say", {"text": "x"}, header=False)[0], 403)


if __name__ == "__main__":
    unittest.main()
