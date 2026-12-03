#!/usr/bin/env python3
"""The model picker and the CLI watcher, in a test profile of its own (THEOUI_PROFILE, default `tmmodels`). No network, no real CLI.

  python3 Tools/tests/model_picker.py --app <Clicky.app or its binary> --out <folder>

Checks, against the real app:
  1. A fake codex (Tools/fakecli style, in the profile's fake-bin) and a copy of a models cache: the picker lists its models,
     none marked New on day one.
  2. The fake binary swapped for a "newer" one and a model appended to the cache: after `cliWatcher tick`, with no relaunch,
     the new model is in the picker and marked New, and the old ones aren't.
  3. A stand-in npm registry (python http.server on 127.0.0.1) says a higher `latest`: codex is needsUpdate, the picker's
     state word says "Update to …" and the one-time Home card is waiting.
  4. `test.engines.missing` makes codex signed out: its group says Not connected (the Connect row), and its card is a Connect one.
Screenshots of the open picker in the composer and in bot settings, light and dark, go to <out>.
"""
import argparse, http.server, json, os, pathlib, shutil, subprocess, sys, threading, time

os.environ.setdefault("THEOUI_PROFILE", "tmmodels")
HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import theoui  # noqa: E402

DOMAIN = "com.personal.clicky." + theoui.PROFILE_ARG
HOME = theoui.ROOT / "home"

FAKE_CODEX = """#!/bin/sh
# Stand-in codex for the model picker test (version %s).
case "$1" in
  --version) echo "codex-cli %s" ;;
  login) echo "Logged in using ChatGPT" ;;
  *) echo "stand-in codex" ;;
esac
"""


def cache(models):
    return {"fetched_at": "2026-12-03T00:00:00Z", "models": [
        {"slug": slug, "display_name": label, "visibility": "list",
         "supported_reasoning_levels": [{"effort": "low"}, {"effort": "medium"}, {"effort": "high"}]} for slug, label in models]}


def write_codex(version, padding=""):
    fake_bin = HOME / "fake-bin"
    fake_bin.mkdir(parents=True, exist_ok=True)
    path = fake_bin / "codex"
    tmp = fake_bin / "codex.new"
    tmp.write_text(FAKE_CODEX % (version, version) + padding)
    tmp.chmod(0o755)
    tmp.rename(path)  # a new inode, like an installer replacing the file


def write_cache(models):
    folder = HOME / ".codex"
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "models_cache.json").write_text(json.dumps(cache(models)))


class Registry(http.server.BaseHTTPRequestHandler):
    latest = "0.3.0"
    asked = []

    def do_GET(self):
        Registry.asked.append(self.path)
        body = json.dumps({"name": "@openai/codex", "version": Registry.latest}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def result(obj, timeout=60):
    return theoui.send(obj, timeout).get("result") or {}


def group(state, group_id):
    return next((g for g in state.get("groups", []) if g["id"] == group_id), None)


def check(results, name, ok, detail=""):
    results.append({"check": name, "ok": bool(ok), "detail": detail if not ok else ""})
    print(("PASS " if ok else "FAIL ") + name + ("" if ok else "  -> " + json.dumps(detail)[:700]), flush=True)


def wait_for(predicate, seconds=40):
    deadline = time.time() + seconds
    value = None
    while time.time() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.5)
    return value


def popover_number():
    windows = theoui.send({"cmd": "uiWindows"}).get("result") or []
    found = [w for w in windows if "Popover" in w.get("class", "") and w.get("visible")]
    return found[-1]["number"] if found else None


def main_number():
    windows = theoui.send({"cmd": "uiWindows"}).get("result") or []
    found = [w for w in windows if w.get("visible") and w.get("frame", {}).get("w", 0) > 600 and "Popover" not in w.get("class", "")]
    return found[0]["number"] if found else None


def shoot(out, name):
    """The main window and the open popover, each on its own (Vello's windows only)."""
    paths = []
    theoui.OUT = out
    main = main_number()
    if main:
        paths.append(theoui.shot(name + "-window", main))
    pop = popover_number()
    if pop:
        paths.append(theoui.shot(name + "-picker", pop))
    return paths


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True)
    parser.add_argument("--out", required=True)
    options = parser.parse_args()
    app = pathlib.Path(options.app)
    binary = str(app / "Contents/MacOS/Clicky") if app.suffix == ".app" else str(app)
    out = pathlib.Path(options.out)
    out.mkdir(parents=True, exist_ok=True)

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Registry)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    port = server.server_address[1]

    # A fresh profile (no Keychain: test secrets live in the profile's own file).
    theoui.stop()
    shutil.rmtree(theoui.ROOT, ignore_errors=True)
    subprocess.run(["defaults", "delete", DOMAIN], capture_output=True)
    subprocess.run(["defaults", "write", DOMAIN, "v2.setup.completed", "-bool", "true"], check=True)
    write_codex("0.1.0")
    write_cache([("fake-model-a", "Fake Model A"), ("fake-model-b", "Fake Model B")])

    results = []
    shots = []
    try:
        theoui.start(binary)
        harnesses = wait_for(lambda: next((h for h in result({"cmd": "harnessState", "refresh": True}, 120).get("harnesses", [])
                                           if h["id"] == "codex" and h.get("installed") and h.get("loggedIn") is True), None), 90)
        check(results, "fake codex found and signed in", harnesses, harnesses)
        # 1. Listed, nothing New on day one.
        def listed():
            current = result({"cmd": "modelPicker", "action": "state"})
            found = group(current, "codex")
            return current if found and len(found["rows"]) >= 2 else None
        state = wait_for(listed, 30) or {}
        codex = group(state, "codex") or {}
        models = [r["model"] for r in codex.get("rows", [])]
        check(results, "picker lists the fake codex's models", {"fake-model-a", "fake-model-b"} <= set(models), codex)
        check(results, "nothing is New on day one", codex and not any(r["isNew"] for r in codex["rows"]), codex)
        check(results, "codex rows carry capability tags", codex and "Effort" in codex["rows"][0]["tags"], codex)
        first = result({"cmd": "cliWatcher", "action": "tick", "forceRegistry": False})
        check(results, "first tick only takes fingerprints", first.get("changed") == [] and not Registry.asked, first.get("changed"))

        # A bot on codex, its chat open, the composer's picker open.
        bot = result({"cmd": "botCreate", "name": "Picker Bot", "provider": "codex", "model": "fake-model-a"}).get("id")
        theoui.send({"cmd": "uiGo", "pane": "bot:%s" % bot})
        time.sleep(1.5)
        opened = result({"cmd": "modelPicker", "action": "open", "where": "composer"})
        check(results, "composer picker opens by inbox", opened.get("open") == "composer", opened.get("open"))
        current = [r for g in opened.get("groups", []) for r in g["rows"] if r["isCurrent"]]
        check(results, "composer picker checks the bot's model", [r["model"] for r in current] == ["fake-model-a"], current)
        searched = result({"cmd": "modelPicker", "action": "search", "query": "model b"})
        rows = [r["model"] for g in searched.get("groups", []) for r in g["rows"]]
        check(results, "search narrows to the match", rows == ["fake-model-b"], rows)
        result({"cmd": "modelPicker", "action": "search", "query": ""})
        shots += shoot(out, "composer-light")

        # 2. A newer binary and a new model: New without a relaunch.
        write_codex("0.1.5", padding="# a bigger binary\n" * 4)
        write_cache([("fake-model-c", "Fake Model C"), ("fake-model-a", "Fake Model A"), ("fake-model-b", "Fake Model B")])
        ticked = result({"cmd": "cliWatcher", "action": "tick", "forceRegistry": False}, 90)
        check(results, "the tick notices the changed binary", "codex" in (ticked.get("changed") or []), ticked.get("changed"))
        codex_state = next((h for h in ticked.get("harnesses", []) if h["id"] == "codex"), {})
        check(results, "the re-check reads the new version", codex_state.get("version") == "0.1.5", codex_state.get("version"))
        state = result({"cmd": "modelPicker", "action": "search", "query": ""})
        codex = group(state, "codex") or {}
        marks = {r["model"]: r["isNew"] for r in codex.get("rows", [])}
        check(results, "new model listed without a relaunch", "fake-model-c" in marks, marks)
        check(results, "only the new model is marked New", marks.get("fake-model-c") is True and not marks.get("fake-model-a") and not marks.get("fake-model-b"), marks)
        check(results, "new model comes first in its group", codex.get("rows") and codex["rows"][0]["model"] == "fake-model-c", [r["model"] for r in codex.get("rows", [])])
        shots += shoot(out, "composer-new-model")
        result({"cmd": "modelPicker", "action": "pick", "id": "codex|fake-model-c"})
        bots = result({"cmd": "botsState"}).get("bots", [])
        picked = next((b for b in bots if b.get("id") == bot), {})
        check(results, "picking saves the bot's model", picked.get("model") == "fake-model-c", picked)
        result({"cmd": "modelPicker", "action": "close"})

        # 3. A higher latest on the stand-in registry: Update.
        theoui.send({"cmd": "uiSetDefaults", "key": "test.cliWatcher.registryBase", "value": "http://127.0.0.1:%d" % port})
        ticked = result({"cmd": "cliWatcher", "action": "tick", "forceRegistry": True}, 60)
        codex_state = next((h for h in ticked.get("harnesses", []) if h["id"] == "codex"), {})
        check(results, "registry asked for codex's latest", any("codex" in p for p in Registry.asked), Registry.asked)
        check(results, "codex is outdated", codex_state.get("needsUpdate") is True and codex_state.get("latest") == "0.3.0", codex_state)
        check(results, "update command for the stand-in", (codex_state.get("updateCommand") or "").endswith("codex update"), codex_state.get("updateCommand"))
        state = result({"cmd": "modelPicker", "action": "state", "bot": bot})
        codex = group(state, "codex") or {}
        check(results, "picker shows Update to 0.3.0", codex.get("state") == "needsUpdate" and codex.get("stateWord") == "Update to 0.3.0", codex)
        prompts = ticked.get("prompts", [])
        check(results, "one-time Update card waiting", any(p["id"] == "codex|update|0.3.0" for p in prompts), prompts)
        theoui.send({"cmd": "uiGo", "pane": "home"})
        time.sleep(1.2)
        theoui.OUT = out
        number = main_number()
        if number:
            shots.append(theoui.shot("home-update-card", number))
        shown = subprocess.run(["defaults", "read", DOMAIN, "v4.models.promptsShown"], capture_output=True, text=True).stdout
        check(results, "the card is remembered once shown", "codex|update|0.3.0" in shown, shown)

        # Bot settings' picker.
        theoui.send({"cmd": "uiGo", "pane": "bot:%s" % bot})
        time.sleep(1.0)
        result({"cmd": "modelPicker", "action": "showBotSettings"})
        opened = result({"cmd": "modelPicker", "action": "open", "where": "botSettings"})
        check(results, "bot settings picker opens", opened.get("open") == "botSettings", opened.get("open"))
        shots += shoot(out, "bot-settings-light")
        result({"cmd": "modelPicker", "action": "close"})

        # 4. Signed out: Connect.
        theoui.send({"cmd": "uiSetDefaults", "key": "test.engines.missing", "value": ["codex"]})
        state = result({"cmd": "modelPicker", "action": "state", "bot": bot})
        codex = group(state, "codex") or {}
        check(results, "signed-out engine says Not connected (Connect row)", codex.get("state") == "signedOut" and codex.get("stateWord") == "Not connected", codex)
        prompts = result({"cmd": "cliWatcher", "action": "prompts"}).get("prompts", [])
        check(results, "Connect card waiting", any(p["id"] == "codex|connect" and p["button"] == "Connect" for p in prompts), prompts)
        theoui.send({"cmd": "uiGo", "pane": "bot:%s" % bot})
        time.sleep(1.0)
        opened = result({"cmd": "modelPicker", "action": "open", "where": "composer"})
        shots += shoot(out, "composer-connect")
        result({"cmd": "modelPicker", "action": "close"})

        # Dark.
        theoui.send({"cmd": "uiSet", "key": "theo.appearance", "value": "dark"})
        time.sleep(1.0)
        result({"cmd": "modelPicker", "action": "open", "where": "composer"})
        shots += shoot(out, "composer-dark")
        result({"cmd": "modelPicker", "action": "close"})
        result({"cmd": "modelPicker", "action": "showBotSettings"})
        result({"cmd": "modelPicker", "action": "open", "where": "botSettings"})
        shots += shoot(out, "bot-settings-dark")
        result({"cmd": "modelPicker", "action": "close"})
    finally:
        theoui.stop()
        server.shutdown()
    passed = sum(1 for r in results if r["ok"])
    (out / "results.json").write_text(json.dumps({"results": results, "shots": shots}, indent=1))
    print("%d/%d passed. Shots: %s" % (passed, len(results), ", ".join(shots)))
    sys.exit(0 if passed == len(results) else 1)


if __name__ == "__main__":
    main()
