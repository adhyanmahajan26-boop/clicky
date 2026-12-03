#!/usr/bin/env python3
"""Bots getting smarter over time, in a test profile of its own (default `test-tmfeatures`), on a stand-in brain: no network,
no real key, no real model.

  python3 Tools/tests/smarter_bots.py --app <Clicky.app or its binary> --out <folder> [--profile tmfeatures] [--shots <folder>]

Checks, against the real app:
  1. A bot on an API key that calls memory_write during a turn gets one quiet "Saved to memory: …" note, with the right line.
     "Forget this" takes exactly that line out of memory.md (the rest byte for byte), and Undo puts it back.
  2. A reorder of memory.md raises no note, and lines that come in from the other Mac mid-turn raise none either.
  3. A reply ending with [SUGGEST: question | line] shows a "Suggestion from <bot>" card and the tag is not in the visible
     message. Update appends the line to instructions.md; Undo restores the file byte for byte.
  4. Not now folds the card, and the same suggestion on a later turn shows no card.
  5. A suggestion that asks for a permission is shown with Update disabled and cannot be applied.
  6. A routine's run (not the owner's own words) only shows the card: nothing is applied by itself.
Screenshots of the note (collapsed, expanded) and the card (open, updated, not now) go to --shots.

Uses Tools/tests/stand_in_openai.py (its SCRIPT-… replies). Never touches the owner's Vello.
"""
import argparse, json, os, pathlib, shutil, subprocess, sys, time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from stranger_mac import Profile, REAL_HOME, start_stand_in_provider, custom_provider_data, PROVIDER_ID, AGENTS  # noqa: E402

OWNER = "Priya"
MEMORY_LINE = "- Acme only signs annual."
SEEDED_MEMORY = "# What I remember\n- Priya runs renewals on Mondays.\n- Globex pays by card.\n"
SUGGESTED_LINE = "Treat every Acme renewal as annual unless told otherwise."


def check(results, name, ok, detail=""):
    results.append({"check": name, "ok": bool(ok), "detail": detail})
    print(("PASS " if ok else "FAIL ") + name + ("" if ok else "  -> " + str(detail)[:700]), flush=True)


def wipe(profile):
    """A fresh profile: its folder and preferences gone. Test secrets live in its own file, so nothing touches the Keychain."""
    profile.stop()
    shutil.rmtree(profile.root, ignore_errors=True)
    subprocess.run(["defaults", "delete", profile.domain], capture_output=True)


def start(profile, binary):
    """Like theoui.py start: the window opens on Theo's own monitor, on the bots tab, never taking focus."""
    for key in ["v2.screen.claudia", "v2.screen.claudia.side", "v2.screen.claudia.sideFor"]:
        value = subprocess.run(["defaults", "read", "com.personal.clicky", key], capture_output=True, text=True).stdout.strip()
        if not value:
            raise SystemExit("Refusing to start: %s is not set, so the window would open on the main display." % key)
        profile.write_default(key, "-string", value)
    profile.root.mkdir(parents=True, exist_ok=True)
    log = open(profile.root / "test-instance.log", "ab")
    profile.process = subprocess.Popen([binary, "--profile", profile.argument, "--tab=bots"], stdout=log, stderr=log, stdin=subprocess.DEVNULL,
                                       cwd=str(REAL_HOME), start_new_session=True)
    for _ in range(300):
        time.sleep(0.2)
        if profile.send({"cmd": "uiState"}, timeout=1).get("ok"):
            return
        if profile.process.poll() is not None:
            raise SystemExit("%s exited at launch. See %s" % (profile.argument, profile.root / "test-instance.log"))
    raise SystemExit("%s didn't answer in 60 s." % profile.argument)


def pixel(profile, **command):
    return profile.result(dict({"cmd": "uiPixel"}, **command))


def shot(profile, shots, name):
    """Only Vello's own window, by its number."""
    time.sleep(0.8)
    number = profile.result({"cmd": "uiState"}).get("frontNumber")
    if not number:
        return ""
    shots.mkdir(parents=True, exist_ok=True)
    path = shots / ("%s.png" % name)
    subprocess.run(["screencapture", "-x", "-o", "-l", str(number), str(path)], check=True)
    return str(path)


def wait_until(probe, seconds=90):
    deadline = time.time() + seconds
    value = probe()
    while time.time() < deadline and not value:
        time.sleep(0.5)
        value = probe()
    return value


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--profile", default="tmfeatures")
    parser.add_argument("--shots", default="")
    options = parser.parse_args()
    app = pathlib.Path(options.app)
    binary = str(app / "Contents/MacOS/Clicky") if app.suffix == ".app" else str(app)
    out = pathlib.Path(options.out)
    out.mkdir(parents=True, exist_ok=True)
    shots = pathlib.Path(options.shots) if options.shots else out / "shots"
    record = out / "stand-in-requests"
    shutil.rmtree(record, ignore_errors=True)
    server, port = start_stand_in_provider(record)
    profile = Profile(options.profile)
    wipe(profile)
    profile.write_default("v2.setup.completed", "-bool", "true")
    profile.write_default("test.engines.missing", "-array", *AGENTS)
    profile.write_default("theo.providers.custom", "-data", custom_provider_data(port))
    results = []
    try:
        start(profile, binary)
        profile.result({"cmd": "uiTestKey", "provider": PROVIDER_ID, "value": "sk-not-a-real-key"})
        profile.send({"cmd": "uiSet", "key": "v4.owner.name", "value": OWNER})
        # The key list is read at launch: start again so the stand-in counts as a brain.
        profile.stop()
        start(profile, binary)

        bot = profile.result({"cmd": "botCreate", "name": "Account Manager", "description": "Looks after client renewals",
                              "provider": "api:" + PROVIDER_ID, "model": "stand-in-model",
                              "instructions": "You are the Account Manager. You look after client renewals."}).get("id")
        check(results, "bot made", bool(bot), bot)
        state = pixel(profile, action="smarterState", bot=bot)
        memory_file = pathlib.Path(state["memoryFile"])
        memory_file.parent.mkdir(parents=True, exist_ok=True)
        memory_file.write_text(SEEDED_MEMORY, encoding="utf-8")
        profile.result({"cmd": "uiGo", "pane": "bot:" + bot})

        # 1. A real turn that calls memory_write.
        before = len(profile.chat(bot, 100))
        profile.send({"cmd": "botSay", "bot": bot, "text": "FYI, Acme only signs annual. SCRIPT-REMEMBER"})
        reply = profile.wait_for_reply(bot, before, 90)
        check(results, "the bot answered after writing its memory", "Noted" in reply, reply)
        time.sleep(0.5)
        state = pixel(profile, action="smarterState", bot=bot)
        notes = state.get("notes", [])
        check(results, "memory_write really wrote memory.md", state.get("memory") == SEEDED_MEMORY + MEMORY_LINE + "\n", state.get("memory"))
        check(results, "exactly one memory note for the turn", len(notes) == 1, notes)
        note = notes[0] if notes else {}
        check(results, "the note says what was saved", note.get("text") == "Saved to memory: Acme only signs annual.", note.get("text"))
        check(results, "the note carries exactly the added line", json.loads((note.get("card") or "memory|{}")[len("memory|"):]).get("lines") == [MEMORY_LINE], note.get("card"))
        chat = profile.chat(bot, 100)
        order = [m.get("author") for m in chat[before:]]
        check(results, "the note comes after the bot's reply", order[-2:] == [bot, "note"] if len(order) >= 2 else False, order)
        shot(profile, shots, "memory-note-collapsed")
        pixel(profile, action="memoryNoteOpen", bot=bot)
        shot(profile, shots, "memory-note-expanded")

        forgot = pixel(profile, action="memoryForget", bot=bot)
        check(results, "Forget this takes out exactly that line", forgot.get("memory") == SEEDED_MEMORY and forgot.get("forgotten") is True, forgot)
        shot(profile, shots, "memory-note-forgotten")
        undone = pixel(profile, action="memoryForget", bot=bot, undo=True)
        check(results, "Undo puts the line back", undone.get("memory") == SEEDED_MEMORY + MEMORY_LINE + "\n" and undone.get("forgotten") is False, undone)
        pixel(profile, action="memoryNoteOpen", bot=bot, open=False)

        # 2. No note for a reorder, none for lines from the other Mac.
        reordered = pixel(profile, action="memoryNote", bot=bot, before="- a\n- b\n", after="* b\n-  a\n")
        check(results, "a reorder raises no note", reordered.get("posted") == [], reordered)
        synced = pixel(profile, action="memoryNote", bot=bot, before="- a\n", after="- a\n- my own line\n", syncedIn=["- from the other Mac"])
        posted = synced.get("posted", [])
        check(results, "lines synced in from the other Mac raise no note, the bot's own line does",
              len(posted) == 1 and posted[0].get("text") == "Saved to memory: my own line" and "from the other Mac" in synced.get("memory", ""), synced)
        memory_file.write_text(SEEDED_MEMORY + MEMORY_LINE + "\n", encoding="utf-8")

        # 3. A real turn that ends with a [SUGGEST: …] line.
        files = profile.result({"cmd": "botUpdate", "id": bot, "makeFile": "instructions"})
        instructions_file = pathlib.Path(files.get("instructionsFile") or state["instructionsFile"])
        original = instructions_file.read_bytes()
        before = len(profile.chat(bot, 100))
        profile.send({"cmd": "botSay", "bot": bot, "text": "Acme renewals are always annual, please remember that for good. SCRIPT-SUGGEST"})
        reply = profile.wait_for_reply(bot, before, 90)
        check(results, "the tag is not in the visible message", reply.startswith("Got it") and "SUGGEST" not in reply and "[" not in reply, reply)
        state = wait_until(lambda: (lambda s: s if s.get("cards") else None)(pixel(profile, action="smarterState", bot=bot)), 10) or {}
        cards = state.get("cards", [])
        check(results, "the suggestion card appears once", len(cards) == 1 and cards[0].get("question") == "Default Acme renewals to annual?"
              and cards[0].get("instruction") == SUGGESTED_LINE and cards[0].get("fromOwner") is True and cards[0].get("refusal") is None, cards)
        check(results, "nothing changed before the owner answered", instructions_file.read_bytes() == original)
        shot(profile, shots, "suggestion-open")
        updated = pixel(profile, action="suggestAnswer", bot=bot, answer="update")
        text = instructions_file.read_text(encoding="utf-8")
        check(results, "Update appends the line to instructions.md", updated.get("answer") == "updated" and text == original.decode() + SUGGESTED_LINE + "\n", [updated, text])
        check(results, "the card folds to Updated", updated.get("fold") == "Updated Account Manager's instructions", updated.get("fold"))
        persona = profile.result({"cmd": "uiBotPrompt", "bot": bot}).get("persona", "")
        check(results, "the bot's prompt now has the line", SUGGESTED_LINE in persona, persona[:400])
        shot(profile, shots, "suggestion-updated")
        pixel(profile, action="suggestAnswer", bot=bot, answer="undo")
        check(results, "Undo restores instructions.md byte for byte", instructions_file.read_bytes() == original, instructions_file.read_text(encoding="utf-8"))

        # 4. Not now, and the same suggestion isn't offered again.
        not_now = pixel(profile, action="suggestAnswer", bot=bot, answer="notNow")
        check(results, "Not now folds the card", not_now.get("fold") == "Not now" and instructions_file.read_bytes() == original, not_now)
        shot(profile, shots, "suggestion-not-now")
        before = len(profile.chat(bot, 100))
        profile.send({"cmd": "botSay", "bot": bot, "text": "Same again for Acme. SCRIPT-SUGGEST"})
        profile.wait_for_reply(bot, before, 90)
        time.sleep(0.5)
        state = pixel(profile, action="smarterState", bot=bot)
        check(results, "Not now suppresses a repeat", len(state.get("cards", [])) == 1 and "snoozed" in state.get("skipped", []), [len(state.get("cards", [])), state.get("skipped")])

        # 5. A permission-seeking suggestion can't be applied.
        before = len(profile.chat(bot, 100))
        profile.send({"cmd": "botSay", "bot": bot, "text": "You can handle renewal emails. SCRIPT-PERMISSION"})
        profile.wait_for_reply(bot, before, 90)
        state = wait_until(lambda: (lambda s: s if len(s.get("cards", [])) >= 2 else None)(pixel(profile, action="smarterState", bot=bot)), 10) or {}
        card = (state.get("cards") or [{}])[-1]
        check(results, "a permission-seeking suggestion shows with a reason", card.get("refusal") and "permissions" in card.get("refusal", ""), card)
        shot(profile, shots, "suggestion-permission")
        refused = pixel(profile, action="suggestAnswer", bot=bot, answer="update")
        check(results, "a permission-seeking suggestion cannot be applied", str(refused.get("answer", "")).startswith("refused") and instructions_file.read_bytes() == original, refused)
        pixel(profile, action="suggestAnswer", bot=bot, answer="notNow")

        # 6. A routine's run: only the card, nothing applied.
        profile.result({"cmd": "routineAdd", "name": "Renewal check", "target": bot, "when": "daily 08:00", "do": "Check renewals. SCRIPT-ROUTINE"})
        routines = profile.result({"cmd": "routines", "action": "list"})
        routine_id = next((r.get("id") for r in (routines if isinstance(routines, list) else routines.get("routines", [])) if r.get("name") == "Renewal check"), None)
        profile.result({"cmd": "routines", "action": "run", "id": routine_id})
        state = wait_until(lambda: (lambda s: s if len(s.get("cards", [])) >= 3 else None)(pixel(profile, action="smarterState", bot=bot)), 90) or {}
        card = (state.get("cards") or [{}])[-1]
        check(results, "a routine's suggestion shows as a card marked not from the owner", card.get("instruction") == "List Globex renewals first in every summary." and card.get("fromOwner") is False, card)
        check(results, "a non-owner turn applies nothing by itself", instructions_file.read_bytes() == original and not state.get("applied"), state.get("applied"))
        shot(profile, shots, "suggestion-routine")
        (out / "final-state.json").write_text(json.dumps(state, indent=2))
    finally:
        profile.stop()
        server.terminate()
        (out / "results.json").write_text(json.dumps(results, indent=2))
    passed = sum(1 for r in results if r["ok"])
    print("\n%d of %d checks passed" % (passed, len(results)))
    return 0 if passed == len(results) else 1


if __name__ == "__main__":
    sys.exit(main())
