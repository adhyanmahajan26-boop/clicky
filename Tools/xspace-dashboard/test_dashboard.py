"""Tests for the Chotta Tirri dashboard: run with python3 -m unittest test_dashboard (from this folder). Nothing here talks to
the app: a temporary home folder and a fake set of actions stand in for it."""
import json
import os
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

TMP = tempfile.mkdtemp()
os.environ["XSD_HOME"] = TMP
sys.path.insert(0, str(Path(__file__).parent))
import core  # noqa: E402
import server  # noqa: E402


class CoreTests(unittest.TestCase):
    def test_code_is_made_once_and_private(self):
        path = Path(TMP) / "code.txt"
        code = core.ensure_code(path)
        self.assertRegex(code, r"^\d{7}$")
        self.assertEqual(oct(path.stat().st_mode & 0o777), "0o600")
        self.assertEqual(core.ensure_code(path), code)

    def test_settings_are_checked(self):
        self.assertTrue(core.parse_setting("banter", "on"))
        self.assertFalse(core.parse_setting("repeatCheck", False))
        self.assertEqual(core.parse_setting("replyLength", "medium"), "medium")
        self.assertEqual(core.parse_setting("gapSeconds", "0.55"), 0.55)
        for key, value in [("gapSeconds", 9), ("voicePace", 0.2), ("replyLength", "huge"), ("banter", "maybe"), ("rm -rf", 1)]:
            with self.assertRaises(ValueError):
                core.parse_setting(key, value)

    def test_the_guard_is_in_every_note(self):
        for style in core.STYLES.values():
            for banter in (True, False):
                note = core.compose_note(style, banter)
                self.assertIn(core.GUARD, note)
                self.assertIn(core.STANCE, note)
                self.assertTrue(note.startswith(core.BASE_NOTE))
                self.assertEqual(core.BANTER in note, banter)
        self.assertNotIn("SEARCH", core.compose_note("", True).replace(core.BASE_NOTE, ""))

    def test_presets_and_a_custom_style(self):
        state, note = core.save_note(intensity="normal", banter=True)
        self.assertEqual(state["intensity"], "normal")
        self.assertIn(core.STYLES["normal"], note)
        self.assertEqual(core.NOTE_FILE.read_text(), note)
        state, note = core.save_note(style="Talk about cricket a lot.", banter=False)
        self.assertEqual(state["intensity"], "custom")
        self.assertIn("cricket", note)
        self.assertNotIn(core.BANTER, note)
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
        self.assertEqual(counts["spoken"], 1)
        self.assertEqual(counts["turns"], 1)
        self.assertEqual(counts["blocked"], 1)
        self.assertEqual(counts["passed"], 1)
        self.assertEqual(last, "10:05:03")
        self.assertTrue(all(isinstance(v, int) for v in counts.values()))

    def test_sessions_lock_after_wrong_codes_and_expire(self):
        sessions = core.Sessions("1234567", lifetime=10, max_failures=3, lock_seconds=60)
        for _ in range(3):
            self.assertEqual(sessions.login("0000000", "ip", now=100)[1], "wrong")
        self.assertEqual(sessions.login("1234567", "ip", now=101)[1], "locked")
        token, result = sessions.login("1234567", "ip", now=200)
        self.assertEqual(result, "ok")
        self.assertTrue(sessions.valid(token, now=205))
        self.assertFalse(sessions.valid(token, now=211))
        self.assertFalse(sessions.valid("made-up"))


class FakeActions:
    """Records what the server asks for, instead of the app."""
    def __init__(self):
        self.calls = []

    def __getattr__(self, name):
        def call(*args, **kwargs):
            self.calls.append((name, args, kwargs))
            if name == "load_state":
                return {"intensity": "full", "style": "x"}
            if name == "set_setting":
                return {"key": args[0], "value": args[1], "liveNow": False}
            if name == "bot" and args[0] not in ("start", "stop", "restart"):
                raise ValueError("start, stop or restart")
            return {"ok": True}
        return call


class ServerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.actions = FakeActions()
        cls.httpd = ThreadingHTTPServer(("127.0.0.1", 0), server.make_handler(core.Sessions("7654321"), cls.actions))
        cls.port = cls.httpd.server_address[1]
        threading.Thread(target=cls.httpd.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()

    def request(self, path, body=None, cookie=None, header=True):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(f"http://127.0.0.1:{self.port}{path}", data=data, method="POST" if body is not None else "GET")
        req.add_header("Content-Type", "application/json")
        if header:
            req.add_header("X-XSD", "1")
        if cookie:
            req.add_header("Cookie", cookie)
        try:
            with urllib.request.urlopen(req) as resp:
                return resp.status, resp.read().decode(), resp.headers
        except urllib.error.HTTPError as error:
            return error.code, error.read().decode(), error.headers

    def login(self):
        status, _, headers = self.request("/login", {"code": "7654321"})
        self.assertEqual(status, 200)
        cookie = headers["Set-Cookie"].split(";")[0]
        self.assertIn("HttpOnly", headers["Set-Cookie"])
        self.assertIn("SameSite=Strict", headers["Set-Cookie"])
        return cookie

    def test_the_login_page_comes_first(self):
        status, body, _ = self.request("/")
        self.assertEqual(status, 200)
        self.assertIn("Enter the dashboard code", body)
        self.assertEqual(self.request("/api/status")[0], 401)
        self.assertEqual(self.request("/api/say", {"text": "hi"})[0], 401)

    def test_a_wrong_code_is_refused(self):
        self.assertEqual(self.request("/login", {"code": "1111111"})[0], 403)

    def test_controls_after_login(self):
        cookie = self.login()
        status, body, _ = self.request("/", cookie=cookie)
        self.assertIn("Say this line", body)
        self.assertIn("Always on", body)
        self.assertEqual(self.request("/api/say", {"text": "Haan bhai"}, cookie)[0], 200)
        self.assertIn(("say", ("Haan bhai",), {}), self.actions.calls)
        self.assertEqual(self.request("/api/bot", {"action": "explode"}, cookie)[0], 400)
        self.request("/api/setting", {"key": "banter", "value": False}, cookie)
        self.assertTrue(any(c[0] == "apply_note" and c[2] == {"banter": False} for c in self.actions.calls))

    def test_posts_need_the_header(self):
        cookie = self.login()
        self.assertEqual(self.request("/api/say", {"text": "x"}, cookie, header=False)[0], 403)

    def test_logout_ends_the_session(self):
        cookie = self.login()
        self.request("/logout", {}, cookie)
        self.assertEqual(self.request("/api/status", cookie=cookie)[0], 401)


if __name__ == "__main__":
    unittest.main()
