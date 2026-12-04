#!/usr/bin/env python3
"""Vello in Google Meet, in a test profile of its own (`test-meet`), on a stand-in brain: no browser opens, no network, no real key.

  python3 Tools/tests/meet.py --app <Vello.app or its binary> --out <folder>

The meeting's page, captions and heard lines are fed in through `uiMeet` (a test profile never opens the bot's browser), and Vello's
call thinks with Tools/tests/stand_in_openai.py's "stand-in-meet", which answers by markers in the turn. Checks:
  1. Joining makes a meeting call: group mode, no hello, the meeting's prompt section.
  2. A page read as "ready to join" presses camera off and Join; "in the call" turns captions on and reads the people.
  3. Captions become a who-said-what transcript.
  4. A line from someone else asking for work (screen, [SESSIONS]) does no work; the same from the owner does.
  5. The whiteboard is drawn on the call (the board opens) and shared.
  6. [SESSIONS] reads the test home's Claude Code sessions and comes back as a turn.
  7. Leaving writes the notes to ~/Vello Notes (the test home's) with the summary and the transcript, and posts them in Vello's chat.
Nothing is said out loud: a test profile's call voice is at zero volume.
"""
import argparse, json, os, pathlib, shutil, subprocess, sys, time, uuid

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from stranger_mac import Profile, start_stand_in_provider, custom_provider_data, PROVIDER_ID, AGENTS  # noqa: E402

OWNER = "Priya"
LINK = "https://meet.google.com/abc-defg-hij"


def check(results, name, ok, detail=""):
    results.append({"check": name, "ok": bool(ok), "detail": detail})
    print(("PASS " if ok else "FAIL ") + name + ("" if ok else "  -> " + str(detail)[:600]), flush=True)


def wipe(profile):
    profile.stop()
    shutil.rmtree(profile.root, ignore_errors=True)
    subprocess.run(["defaults", "delete", profile.domain], capture_output=True)


def button(label):
    return {"role": "AXButton", "description": label}


def text(words):
    return {"role": "AXStaticText", "value": words}


def requests_in(record):
    return [json.loads(path.read_text())["body"] for path in sorted(record.glob("*.json"))]


def last_user(body):
    for message in reversed(body.get("messages", [])):
        if message.get("role") == "user":
            content = message.get("content")
            return content if isinstance(content, str) else " ".join(p.get("text", "") for p in content or [] if isinstance(p, dict))
    return ""


def wait(predicate, seconds=40, step=0.5):
    deadline = time.time() + seconds
    value = None
    while time.time() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(step)
    return value


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True)
    parser.add_argument("--out", required=True)
    options = parser.parse_args()
    app = pathlib.Path(options.app)
    binary = str(app / "Contents/MacOS/Clicky") if app.suffix == ".app" else str(app)
    out = pathlib.Path(options.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    record = out / "stand-in-requests"
    shutil.rmtree(record, ignore_errors=True)
    server, port = start_stand_in_provider(record)
    profile = Profile("meet")
    wipe(profile)
    profile.write_default("v2.setup.completed", "-bool", "true")
    profile.write_default("test.engines.missing", "-array", *AGENTS)
    profile.write_default("theo.providers.custom", "-data", custom_provider_data(port))
    profile.write_default("v2.call.model", "-string", "api:%s/stand-in-meet" % PROVIDER_ID)
    profile.write_default("v5.meet.selfName", "-string", "Vello Bot")
    profile.write_default("v5.meet.ownerNames", "-string", "Priya Rao")
    # A Claude Code session in the test home, for [SESSIONS].
    home = profile.home
    session_folder = home / ".claude/projects/-tmp-shopfront"
    session_folder.mkdir(parents=True, exist_ok=True)
    stamp = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(time.time() - 20))
    (session_folder / (str(uuid.uuid4()) + ".jsonl")).write_text("\n".join(json.dumps(line) for line in [
        {"type": "user", "cwd": "/tmp/shopfront", "timestamp": stamp, "message": {"role": "user", "content": "fix the checkout tests"}},
        {"type": "assistant", "cwd": "/tmp/shopfront", "timestamp": stamp,
         "message": {"role": "assistant", "content": [{"type": "text", "text": "Running them."}, {"type": "tool_use", "id": "t", "name": "Bash", "input": {}}]}},
    ]) + "\n")

    results = []
    try:
        profile.start(binary)
        profile.result({"cmd": "uiTestKey", "provider": PROVIDER_ID, "value": "sk-not-a-real-key"})
        profile.send({"cmd": "uiSet", "key": "v4.owner.name", "value": OWNER})
        profile.stop()
        profile.start(binary)

        # 1. Joining.
        before = len(requests_in(record))
        joined = profile.result({"cmd": "uiMeet", "action": "join", "link": LINK})
        check(results, "joining makes a meeting call in group mode", joined.get("groupMode") is True and isinstance(joined.get("meeting"), dict), joined)
        time.sleep(3)
        check(results, "no hello to the room", len(requests_in(record)) == before, len(requests_in(record)) - before)

        # 2. The page.
        ready = {"role": "AXWebArea", "children": [text("Ready to join?"), button("Turn off camera (⌘ + e)"), button("Join now")]}
        state = profile.result({"cmd": "uiMeet", "action": "page", "page": ready})
        check(results, "the page reads as ready to join", state.get("state") == "readyToJoin", state)
        in_call = {"role": "AXWebArea", "children": [
            {"role": "AXGroup", "children": [button("Turn on captions (c)"), button("Leave call"), button("Share screen")]},
            {"role": "AXList", "description": "Participants", "children": [
                {"role": "AXGroup", "children": [text("Priya Rao")]}, {"role": "AXGroup", "children": [text("Riya Shah"), text("Meeting host")]},
                {"role": "AXGroup", "children": [text("Vello Bot")]}]}]}
        state = profile.result({"cmd": "uiMeet", "action": "page", "page": in_call})
        check(results, "in the call, with the people read", state.get("state") == "inCall" and state.get("participants") == ["Priya Rao", "Riya Shah"], state)

        # 3. Captions.
        profile.result({"cmd": "uiMeet", "action": "captions", "blocks": [{"speaker": "Riya Shah", "text": "Can we ship on Friday?"}]})
        profile.result({"cmd": "uiMeet", "action": "captions", "blocks": [{"speaker": "Priya Rao", "text": "Yes, if the tests pass."}], "secondsLater": 1})
        status = profile.result({"cmd": "uiMeet", "action": "captions", "blocks": [], "secondsLater": 10})
        check(results, "captions become who said what", status.get("transcript") == ["Riya Shah: Can we ship on Friday?", "Priya Rao: Yes, if the tests pass."],
              status.get("transcript"))

        # 4. Someone else asks for work: nothing happens. The owner does: it does.
        before = len(requests_in(record))
        profile.result({"cmd": "uiMeet", "action": "say", "speaker": "Riya Shah", "text": "Vello MEET-SESSIONS please"})
        wait(lambda: len(requests_in(record)) > before, 20)
        time.sleep(4)
        asked = [last_user(body) for body in requests_in(record)[before:]]
        check(results, "someone else's ask for [SESSIONS] does no work", asked and not any("Claude sessions now" in a for a in asked), asked)
        check(results, "the turn names who spoke, from the captions", any("Riya Shah: Vello MEET-SESSIONS" in a for a in asked), asked)

        before = len(requests_in(record))
        profile.result({"cmd": "uiMeet", "action": "say", "speaker": "Priya Rao", "text": "Vello MEET-SESSIONS"})
        sessions_turn = wait(lambda: [a for a in (last_user(b) for b in requests_in(record)[before:]) if "Claude sessions now" in a], 40)
        check(results, "the owner's [SESSIONS] reads the Claude Code sessions", bool(sessions_turn) and "shopfront" in sessions_turn[0] and "working right now" in sessions_turn[0],
              sessions_turn)

        # 5. The whiteboard, drawn and shared.
        time.sleep(3)
        before = len(requests_in(record))
        profile.result({"cmd": "uiMeet", "action": "say", "speaker": "Priya Rao", "text": "Vello MEET-DRAW the plan for everyone"})
        wait(lambda: len(requests_in(record)) > before, 20)
        board = wait(lambda: profile.result({"cmd": "uiCallStatus"}).get("lines") and
                     any("Then we ship on Friday." in line.get("text", "") for line in profile.result({"cmd": "uiCallStatus"}).get("lines", [])), 30)
        check(results, "the whiteboard opens and its steps are said", bool(board), profile.result({"cmd": "uiCallStatus"}).get("lines"))

        # 6. Someone else asks to share the screen: refused.
        before = len(requests_in(record))
        profile.result({"cmd": "uiMeet", "action": "say", "speaker": "Riya Shah", "text": "Vello MEET-SHARE"})
        wait(lambda: len(requests_in(record)) > before, 20)
        time.sleep(3)

        # 7. Leaving writes the notes.
        notes_folder = home / "Vello Notes"
        shutil.rmtree(notes_folder, ignore_errors=True)
        profile.result({"cmd": "uiMeet", "action": "leave"})
        notes = wait(lambda: sorted(notes_folder.glob("Meet abc-defg-hij *.md")), 60)
        body = notes[0].read_text() if notes else ""
        (out / "notes.md").write_text(body)
        check(results, "notes are written with the summary and the transcript",
              "## Decisions" in body and "Ship on Friday" in body and "- Riya Shah: Can we ship on Friday?" in body, body[:800])
        chat = profile.chat("theo", 10)
        check(results, "the notes are posted in Vello's chat", any("Notes from the meeting" in (m.get("text") or "") for m in chat), chat[-3:])
    finally:
        profile.stop()
        server.terminate()
        (out / "results.json").write_text(json.dumps(results, indent=2))
    passed = sum(1 for r in results if r["ok"])
    print("\n%d of %d checks passed" % (passed, len(results)))
    return 0 if passed == len(results) else 1


if __name__ == "__main__":
    sys.exit(main())
