#!/usr/bin/env python3
"""Job bots and Look ahead, in a test profile of its own (`test-tmjobs`), on a stand-in brain: no network, no real key.

  python3 Tools/tests/job_bots.py --app <Clicky.app or its binary> --out <folder> [--shots <folder>]

Checks, against the real app:
  1. Settings › Bot teams lists the new job teams (Talent Scout, Paid Media, Bug Reproduction) beside the eight before.
  2. Adding Talent Scout makes its category, its manager and its bots, on the models the catalog names ("sonnet" for the
     manager, "haiku" for the bots: the stand-in offers stand-in-sonnet and stand-in-haiku), and moves nothing the owner had.
  3. Adding it again numbers the second copy ("Talent Scout 2", "Talent Lead 2").
  4. A new bot's prompt holds its job and none of the old product names.
  5. Look ahead: switching it on makes exactly one routine, marked lookAhead; a run the brain answers [SILENT] posts nothing
     and is recorded quiet; a run the brain answers with a proposal posts it with one [CHOOSE:] card; the run's prompt is
     the look-ahead prompt with the bot's job; switching it off deletes the routine; nothing fires on schedule here.
  6. Screenshots of Vello's own window: Settings › Bot teams, the new team in the sidebar, the Look ahead switch in the
     bot's settings and on the Routines page, and a look-ahead proposal in chat.

Uses Tools/tests/stand_in_openai.py (its stand-in-quiet and stand-in-proposer models). Never touches the owner's Vello.
"""
import argparse, json, pathlib, re, shutil, subprocess, sys, time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from stranger_mac import Profile, start_stand_in_provider, stand_in_requests, PROVIDER_ID, AGENTS  # noqa: E402

OWNER = "Priya"
MODELS = ["stand-in-model", "stand-in-haiku", "stand-in-sonnet", "stand-in-quiet", "stand-in-proposer"]


def provider_data(port):
    """A custom provider (Settings › Models & API keys › Custom) at the stand-in, with the models this test uses."""
    provider = {"id": PROVIDER_ID, "label": "Stand-in", "blurb": "http://127.0.0.1:%d/v1" % port, "group": "custom", "kind": "openAICompatible",
                "baseURL": "http://127.0.0.1:%d/v1" % port, "consoleURL": None, "keyHint": "Leave empty if it needs no key", "keyless": False,
                "modelsPath": "/models", "knownModels": MODELS, "testPath": None}
    return json.dumps([provider]).encode().hex()


def wipe(profile):
    """A fresh profile: its folder and preferences gone. Test secrets live in its own file, so nothing touches the Keychain."""
    profile.stop()
    shutil.rmtree(profile.root, ignore_errors=True)
    subprocess.run(["defaults", "delete", profile.domain], capture_output=True)


def check(results, name, ok, detail=""):
    results.append({"check": name, "ok": bool(ok), "detail": detail if not ok else ""})
    print(("PASS " if ok else "FAIL ") + name + ("" if ok else "  -> " + str(detail)[:600]), flush=True)


def ready_teams(profile, **command):
    return profile.result(dict({"cmd": "readyTeams"}, **command))


def bots_by_name(profile):
    return {bot["name"]: bot for bot in profile.result({"cmd": "botsState"}).get("bots", [])}


def routines(profile, **command):
    answer = profile.result(dict({"cmd": "routines"}, **command))
    return answer if isinstance(answer, list) else []


def wait_for_run(profile, routine_id, runs_before, seconds=90):
    deadline = time.time() + seconds
    while time.time() < deadline:
        for routine in routines(profile):
            if routine["id"] == routine_id and len(routine.get("runs", [])) > runs_before:
                last = routine["runs"][-1]
                if last.get("status") != "running":
                    return last
        time.sleep(0.5)
    return {}


def shot(profile, folder, name):
    """Vello's own window only, through theoui (its profile's window, never the display)."""
    if folder is None:
        return
    env = dict(__import__("os").environ, THEOUI_PROFILE=profile.argument[len("test-"):], THEOUI_OUT=str(folder))
    subprocess.run([sys.executable, str(HERE.parent / "theoui.py"), "shot", name], env=env, capture_output=True, timeout=60)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--shots")
    options = parser.parse_args()
    app = pathlib.Path(options.app)
    binary = str(app / "Contents/MacOS/Clicky") if app.suffix == ".app" else str(app)
    out = pathlib.Path(options.out)
    out.mkdir(parents=True, exist_ok=True)
    shots = pathlib.Path(options.shots) if options.shots else None
    if shots:
        shots.mkdir(parents=True, exist_ok=True)
    record = out / "stand-in-requests"
    shutil.rmtree(record, ignore_errors=True)
    server, port = start_stand_in_provider(record)
    profile = Profile("tmjobs")
    wipe(profile)
    profile.write_default("v2.setup.completed", "-bool", "true")
    profile.write_default("test.engines.missing", "-array", *AGENTS)
    profile.write_default("theo.providers.custom", "-data", provider_data(port))
    results = []
    try:
        profile.start(binary)
        profile.result({"cmd": "uiTestKey", "provider": PROVIDER_ID, "value": "sk-not-a-real-key"})
        profile.send({"cmd": "uiSet", "key": "v4.owner.name", "value": OWNER})
        # The key list is read at launch: start again so the stand-in counts as a brain.
        profile.stop()
        profile.start(binary)
        # Vello's own bot on the stand-in, so the bots it makes are too.
        profile.result({"cmd": "botUpdate", "id": "theo", "provider": "api:" + PROVIDER_ID, "model": "stand-in-model"})

        # 1. The catalog.
        listed = ready_teams(profile)
        names = [team["name"] for team in listed.get("teams", [])]
        (out / "ready-teams.json").write_text(json.dumps(listed, indent=2))
        check(results, "Bot teams lists the three new job teams", all(n in names for n in ["Talent Scout", "Paid Media", "Bug Reproduction"]), names)
        check(results, "and the eight from before, eleven in all", len(names) == 11 and names[:8] == ["Research Desk", "Content Studio", "Code Crew", "Personal Office",
                                                                                                          "Sales Team", "Money Desk", "Support Desk", "Super Digger Squad"], names)
        teams = {team["name"]: team for team in listed.get("teams", [])}
        check(results, "Sales Team, Money Desk and Personal Office gained one bot each and kept theirs",
              teams.get("Sales Team", {}).get("workers") == ["Lead Finder", "Outreach Writer", "Follow-up Keeper", "Intent Scorer"]
              and teams.get("Money Desk", {}).get("workers") == ["Bookkeeper", "Budget Watcher", "Invoice Chaser", "Receipt Logger"]
              and teams.get("Personal Office", {}).get("workers") == ["Inbox Sorter", "Scheduler", "Task Keeper", "Thread Follower"],
              {k: teams.get(k, {}).get("workers") for k in ["Sales Team", "Money Desk", "Personal Office"]})

        # The owner's own bot and category first, which adding a team must not move.
        mine = profile.result({"cmd": "botCreate", "name": "Account Keeper", "description": "Keeps the customer accounts healthy and renewing.",
                               "provider": "api:" + PROVIDER_ID, "model": "stand-in-model",
                               "instructions": "You are Account Keeper. You look after renewals."}).get("id")
        profile.result({"cmd": "uiBots", "action": "addCategory", "name": "Customers"})
        before = ready_teams(profile)
        customers = next((c for c in before.get("categories", []) if c["name"] == "Customers"), None)
        if customers:
            profile.result({"cmd": "uiBots", "action": "move", "item": "bot:" + mine, "section": customers["id"]})
        before = ready_teams(profile)
        bots_before = bots_by_name(profile)

        # 2. Adding Talent Scout.
        added = ready_teams(profile, action="add", id="talent")
        (out / "talent-added.json").write_text(json.dumps(added, indent=2))
        categories = {c["name"]: c for c in added.get("categories", [])}
        talent = categories.get("Talent Scout", {})
        check(results, "adding Talent Scout makes its category with Talent Lead managing",
              talent.get("manager") == "Talent Lead" and talent.get("members") == ["Talent Lead", "Candidate Sourcer", "Intro Writer", "Interview Scheduler"], talent)
        after = bots_by_name(profile)
        models = {name: after.get(name, {}).get("model") for name in ["Talent Lead", "Candidate Sourcer", "Intro Writer", "Interview Scheduler"]}
        check(results, "the manager runs on the sonnet model and the bots on the haiku one",
              models["Talent Lead"] == "stand-in-sonnet" and all(models[n] == "stand-in-haiku" for n in ["Candidate Sourcer", "Intro Writer", "Interview Scheduler"]), models)
        unchanged = all(c in added.get("categories", []) for c in before.get("categories", []))
        check(results, "nothing the owner had moved or changed",
              unchanged and all(after.get(n) == b for n, b in bots_before.items()), [before.get("categories"), added.get("categories")])

        # 3. Again.
        again = ready_teams(profile, action="add", id="talent")
        categories = {c["name"]: c for c in again.get("categories", [])}
        second = categories.get("Talent Scout 2", {})
        check(results, "adding it twice numbers the second copy",
              second.get("manager") == "Talent Lead 2" and "Candidate Sourcer 2" in second.get("members", [])
              and categories.get("Talent Scout", {}).get("members") == talent.get("members"), second)

        # 4. A new bot's prompt.
        bots = bots_by_name(profile)
        sourcer = bots.get("Candidate Sourcer", {}).get("id", "")
        persona = profile.result({"cmd": "uiBotPrompt", "bot": sourcer}).get("persona", "")
        (out / "candidate-sourcer-prompt.txt").write_text(persona)
        check(results, "a new bot's prompt holds its job", persona.startswith("You are Candidate Sourcer on the Talent Scout team.") and "skip anyone already in it" in persona, persona[:400])
        # Folder paths keep their old names (Application Support/Theo); the words a bot reads must not.
        old_names = re.findall(r"\b(Theo|Clicky)\b", re.sub(r"\S*/\S*", "", persona))
        check(results, "and none of the old product names", not old_names, old_names)

        # 5. Look ahead, on the owner's own bot.
        profile.result({"cmd": "botUpdate", "id": mine, "model": "stand-in-quiet"})
        listed_routines = routines(profile, action="lookAhead", bot=mine, on=True)
        routines(profile, action="lookAhead", bot="Account Keeper", on=True)
        looking = [r for r in routines(profile) if r.get("target") == mine and r.get("lookAhead")]
        check(results, "Look ahead on makes exactly one routine, even switched on twice", len(looking) == 1 and len(listed_routines) >= 1, looking)
        routine = looking[0] if looking else {}
        check(results, "it's weekdays at 8:30 and not paused",
              routine.get("schedule", {}).get("kind") == "weekdays" and routine.get("schedule", {}).get("hour") == 8
              and routine.get("schedule", {}).get("minute") == 30 and not routine.get("paused"), routine.get("schedule"))
        check(results, "the ready-made managers don't have it on", not any(r.get("lookAhead") and r.get("target") != mine for r in routines(profile)))

        chat_before = len(profile.chat(mine, 60))
        asked = len(stand_in_requests(record))
        routines(profile, action="run", id=routine.get("id", ""))
        quiet = wait_for_run(profile, routine.get("id", ""), 0)
        time.sleep(1.0)
        check(results, "a run answered [SILENT] is recorded quiet", quiet.get("status") == "quiet", quiet)
        check(results, "and posts nothing in the chat", len(profile.chat(mine, 60)) == chat_before, profile.chat(mine, 60)[chat_before:])
        run_requests = [r for r in stand_in_requests(record)[asked:] if "Look ahead: this is your morning check" in json.dumps(r.get("messages", []))]
        prompt_text = json.dumps(run_requests[0].get("messages", [])) if run_requests else ""
        (out / "look-ahead-request.json").write_text(json.dumps(run_requests[:1], indent=2))
        check(results, "the run's prompt is the look-ahead prompt with the bot's job",
              bool(run_requests) and "Your job: Keeps the customer accounts healthy and renewing." in prompt_text and "[SILENT]" in prompt_text
              and "do not start a coding run" in prompt_text, prompt_text[:600])

        profile.result({"cmd": "botUpdate", "id": mine, "model": "stand-in-proposer"})
        routines(profile, action="run", id=routine.get("id", ""))
        proposal = wait_for_run(profile, routine.get("id", ""), 1)
        time.sleep(1.0)
        messages = profile.chat(mine, 60)
        replies = [m for m in messages[chat_before:] if m.get("author") == mine]
        text = replies[-1].get("text", "") if replies else ""
        check(results, "a run answered with a proposal is recorded done", proposal.get("status") == "done", proposal)
        check(results, "and posts the message with one [CHOOSE:] card",
              "Three of your accounts renew next month" in text and text.count("[CHOOSE:") == 1 and "Not now" in text, text)

        # 6. Screenshots, before Look ahead goes off.
        profile.send({"cmd": "uiGo", "pane": "settings:teams"})
        time.sleep(1.5)
        shot(profile, shots, "bot-teams-settings")
        profile.send({"cmd": "uiScroll", "x": 770, "y": 500, "dy": 100000})
        time.sleep(1.0)
        shot(profile, shots, "bot-teams-settings-new-teams")
        profile.send({"cmd": "uiGo", "pane": "routines"})
        time.sleep(1.5)
        shot(profile, shots, "routines-look-ahead")
        profile.send({"cmd": "uiGo", "pane": "bot:" + mine})
        time.sleep(1.5)
        shot(profile, shots, "look-ahead-proposal-in-chat")
        profile.send({"cmd": "uiCrew", "action": "settings"})
        time.sleep(1.5)
        profile.send({"cmd": "uiScroll", "x": 1110, "y": 500, "dy": 1300})
        time.sleep(1.0)
        shot(profile, shots, "look-ahead-switch-in-bot-settings")
        lead = bots_by_name(profile).get("Talent Lead", {}).get("id", "")
        profile.send({"cmd": "uiGo", "pane": "bot:" + lead})
        time.sleep(1.5)
        shot(profile, shots, "talent-scout-in-sidebar")

        # Off.
        routines(profile, action="lookAhead", bot=mine, on=False)
        check(results, "Look ahead off deletes the routine", not any(r.get("target") == mine and r.get("lookAhead") for r in routines(profile)))
        # Never on schedule in a test profile: the only runs were the two Run nows.
        check(results, "nothing fired on schedule", profile.read_default("test.routines.run") in ("", "0"), profile.read_default("test.routines.run"))
    finally:
        profile.stop()
        server.terminate()
        (out / "results.json").write_text(json.dumps(results, indent=2))
    passed = sum(1 for r in results if r["ok"])
    print("\n%d of %d checks passed" % (passed, len(results)))
    return 0 if passed == len(results) else 1


if __name__ == "__main__":
    sys.exit(main())
