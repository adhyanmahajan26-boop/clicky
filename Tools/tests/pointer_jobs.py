#!/usr/bin/env python3
"""Jobs Vello hands Pointer Assistant, end to end in a test profile of its own (`test-pointerjobs`), on a stand-in brain that
plays Pointer Assistant: no network, no real model, no sound, nothing clicked or typed (the steps are only waits).

  python3 Tools/tests/pointer_jobs.py --app <Vello.app> --out <folder>

On 4 Dec a Swiggy order Vello gave Pointer Assistant reloaded swiggy.com three times, typed "pepperoni" into Domino's menu
search and was reported as done with nothing in the cart; the retry then failed at once with "Pointer Assistant couldn't
do that: … (Swift.CancellationError error 1.)". Checks, against the real app (orders go in with `clickyTeam` order):
  1. CHECK: a job whose block says "done" gets one more look before it ends (the look asks to check the cart), and it
     carries on when the stand-in says it isn't there yet; the card ends Done.
  2. LIMIT: a job that never reaches its goal gets 40 steps (not 12), and when they run out the card says it didn't
     finish ("Not finished"), never "Done on screen".
  3. INTERRUPT: a newer turn that starts while a job's steps are still running (here an `ask` that takes 12 s to answer)
     is never cancelled by that job's next look at the screen: the ask gets its answer, and the old job ends as replaced,
     not as Done. Before the fix the look cancelled the newer turn (CancellationError).
"""
import argparse, http.server, json, os, pathlib, re, shutil, subprocess, sys, threading, time, uuid

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from stranger_mac import Profile, custom_provider_data, PROVIDER_ID, AGENTS  # noqa: E402

MODEL = "stand-in-pointer"
LOCK = threading.Lock()
SEEN = []          # every request's newest user text, in order
LOOKS = {}         # observe turns per job goal


def block(goal, steps, done=False):
    plan = {"goal": goal, "steps": steps}
    if done:
        plan["done"] = True
    return "<actions>%s</actions>" % json.dumps(plan, separators=(",", ":"))


def waits(count, seconds):
    return [{"do": "wait", "seconds": seconds} for _ in range(count)]


def answer_for(text):
    """What Pointer Assistant says to this request, and how long it thinks first."""
    if "ACTION TASK IN PROGRESS" in text:
        part = text[text.index("ACTION TASK IN PROGRESS"):]
        goal = (re.search(r"goal: (\S+)", part) or [None, ""])[1]
        with LOCK:
            LOOKS[goal] = LOOKS.get(goal, 0) + 1
            look = LOOKS[goal]
        if goal == "JOB-CHECK":
            # First check: not in the cart yet, one more step. Second check: it is.
            if look == 1:
                return "Not in the cart yet, adding it. " + block("JOB-CHECK", waits(1, 0.3), done=True), 0
            return "It's in the cart now.", 0
        if goal == "JOB-LIMIT":
            return "Still going. " + block("JOB-LIMIT", waits(10, 0.1)), 0
        if goal == "JOB-SLOW":
            return "That's done.", 0
        return "Done.", 0
    newest = text.rsplit('USER SAID: "', 1)[-1]
    if "JOB-CHECK" in newest:
        return "On it. " + block("JOB-CHECK", waits(1, 0.3), done=True), 0
    if "JOB-LIMIT" in newest:
        return "On it. " + block("JOB-LIMIT", waits(10, 0.1)), 0
    if "JOB-SLOW" in newest:
        return "On it. " + block("JOB-SLOW", waits(2, 4)), 0
    if "ASK-SLOW" in newest:
        return "Here's the answer to the newer question.", 12
    return "Okay.", 0


def last_user_text(body):
    for message in reversed(body.get("messages", [])):
        if message.get("role") != "user":
            continue
        content = message.get("content")
        if isinstance(content, str):
            return content
        return " ".join(part.get("text", "") for part in content or [] if isinstance(part, dict))
    return ""


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send_json(self, obj):
        data = json.dumps(obj).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.send_json({"object": "list", "data": [{"id": MODEL, "object": "model"}, {"id": "stand-in-model", "object": "model"}]})

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)) or b"{}")
        text = last_user_text(body)
        with LOCK:
            SEEN.append(text)
        answer, delay = answer_for(text)
        time.sleep(delay)
        if not body.get("stream"):
            return self.send_json({"id": "chatcmpl-pointer", "object": "chat.completion", "model": MODEL,
                                   "choices": [{"index": 0, "message": {"role": "assistant", "content": answer}, "finish_reason": "stop"}]})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        for start in range(0, len(answer), 40):
            payload = {"id": "chatcmpl-pointer", "object": "chat.completion.chunk", "model": MODEL,
                       "choices": [{"index": 0, "delta": {"content": answer[start:start + 40]}, "finish_reason": None}]}
            self.wfile.write(("data: %s\n\n" % json.dumps(payload)).encode())
        payload = {"id": "chatcmpl-pointer", "object": "chat.completion.chunk", "model": MODEL, "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}
        self.wfile.write(("data: %s\n\ndata: [DONE]\n\n" % json.dumps(payload)).encode())


def check(results, name, ok, detail=""):
    results.append({"check": name, "ok": bool(ok), "detail": detail})
    print(("PASS " if ok else "FAIL ") + name + ("" if ok else "  -> " + json.dumps(detail, default=str)[:900]), flush=True)


def debug_send(profile, obj, timeout=60):
    inbox, outbox = profile.home / ".clicky/debug-inbox", profile.home / ".clicky/debug-outbox"
    inbox.mkdir(parents=True, exist_ok=True)
    outbox.mkdir(parents=True, exist_ok=True)
    ident = uuid.uuid4().hex
    tmp = inbox / (ident + ".tmp")
    tmp.write_text(json.dumps(obj))
    tmp.rename(inbox / (ident + ".json"))
    reply = outbox / (ident + ".json")
    deadline = time.time() + timeout
    while time.time() < deadline:
        if reply.exists():
            try:
                text = reply.read_text()
                reply.unlink()
                return json.loads(text)
            except (OSError, ValueError):
                pass
        time.sleep(0.05)
    return {"ok": False, "error": "timeout"}


def job(profile, marker):
    jobs = profile.result({"cmd": "clickyTeam", "action": "state"}).get("jobs") or []
    found = [j for j in jobs if marker in j.get("task", "")]
    return found[-1] if found else None


def wait_for_job_end(profile, marker, seconds):
    deadline = time.time() + seconds
    while time.time() < deadline:
        found = job(profile, marker)
        if found and found.get("phase") in ("done", "failed"):
            return found
        time.sleep(0.5)
    return job(profile, marker)


def actions_status(profile):
    return debug_send(profile, {"cmd": "actionsStatus"}).get("result") or {}


def output_muted():
    out = subprocess.run(["osascript", "-e", "output muted of (get volume settings)"], capture_output=True, text=True).stdout.strip()
    return out == "true"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--profile", default="pointerjobs")
    options = parser.parse_args()
    app = pathlib.Path(options.app)
    binary = str(app / "Contents/MacOS/Clicky") if app.suffix == ".app" else str(app)
    out = pathlib.Path(options.out)
    out.mkdir(parents=True, exist_ok=True)

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()

    # Nothing may sound: mute the output for the run (and put it back as it was), and the profile is silent too.
    was_muted = output_muted()
    if not was_muted:
        subprocess.run(["osascript", "-e", "set volume with output muted"], check=False)

    profile = Profile(options.profile)
    profile.wipe()
    profile.write_default("v2.setup.completed", "-bool", "true")
    profile.write_default("test.engines.missing", "-array", *AGENTS)
    profile.write_default("theo.providers.custom", "-data", custom_provider_data(port))
    profile.write_default("selectedClaudeCodeModelAlias", "-string", "api:%s/%s" % (PROVIDER_ID, MODEL))
    profile.write_default("v2.voice.silent", "-bool", "true")
    results = []
    try:
        profile.start(binary)
        profile.result({"cmd": "uiTestKey", "provider": PROVIDER_ID, "value": "sk-not-a-real-key"})
        # The key list is read at launch: start again so the stand-in counts as a brain.
        profile.stop()
        profile.start(binary)

        # 1. CHECK: "done" is checked against the screen first.
        profile.send({"cmd": "clickyTeam", "action": "order", "text": "JOB-CHECK put the pizza in the cart"})
        checked = wait_for_job_end(profile, "JOB-CHECK", 90)
        (out / "job-check.json").write_text(json.dumps(checked, indent=2, default=str))
        check_lines = [t for t in SEEN if "ACTION TASK IN PROGRESS" in t and "goal: JOB-CHECK" in t]
        check(results, "a job that says done gets a look to check the cart first",
              len(check_lines) >= 1 and all("you said those were the last steps" in t and "in the cart" in t for t in check_lines), check_lines[-1:] if check_lines else SEEN[-3:])
        check(results, "it carried on when the look showed the goal wasn't reached, and ended after the second check", LOOKS.get("JOB-CHECK") == 2, LOOKS)
        check(results, "the card ends Done with what was done", checked and checked.get("phase") == "done" and "Done on screen" in checked.get("result", ""), checked)

        # 2. LIMIT: 40 steps, then an honest "not finished".
        profile.send({"cmd": "clickyTeam", "action": "order", "text": "JOB-LIMIT order a pepperoni pizza"})
        limited = wait_for_job_end(profile, "JOB-LIMIT", 240)
        last = actions_status(profile).get("last") or {}
        (out / "job-limit.json").write_text(json.dumps({"job": limited, "actions": last}, indent=2, default=str))
        check(results, "a job from Vello gets 40 steps, not 12", last.get("stepLimit") == 40 and last.get("stepsUsed") == 40, {k: last.get(k) for k in ("stepLimit", "stepsUsed", "status")})
        check(results, "running out of steps shows Didn't finish, not Done", limited and limited.get("phase") == "failed", limited)
        check(results, "the report says it isn't finished", limited and "Not finished" in limited.get("result", "") and "Done on screen" not in limited.get("result", ""), limited)

        # 3. INTERRUPT: a newer turn while a job's steps run is never cancelled by the job's next look.
        profile.send({"cmd": "clickyTeam", "action": "order", "text": "JOB-SLOW find the pepperoni pizza"})
        deadline = time.time() + 60
        while time.time() < deadline and not ((actions_status(profile).get("active") or {}).get("goal") == "JOB-SLOW"):
            time.sleep(0.2)
        started = (actions_status(profile).get("active") or {}).get("goal") == "JOB-SLOW"
        check(results, "the slow job's steps started", started, actions_status(profile))
        time.sleep(1.5)
        asked = profile.send({"cmd": "ask", "text": "ASK-SLOW what's the newest thing", "speak": False}, timeout=90)
        (out / "ask-during-job.json").write_text(json.dumps(asked, indent=2, default=str))
        error = asked.get("error") or ""
        check(results, "the newer turn got its answer (no CancellationError)",
              asked.get("ok") and "newer question" in ((asked.get("result") or {}).get("answer") or "") and "Cancellation" not in error, asked)
        slow = wait_for_job_end(profile, "JOB-SLOW", 60)
        (out / "job-slow.json").write_text(json.dumps({"job": slow, "actions": actions_status(profile)}, indent=2, default=str))
        check(results, "the older job ended as replaced, not as Done",
              slow and slow.get("phase") == "failed" and "Done on screen" not in slow.get("result", "") and "newer request" in slow.get("result", ""), slow)
        check(results, "the older job never looked at the screen again", LOOKS.get("JOB-SLOW", 0) == 0, LOOKS)
    finally:
        profile.stop()
        server.shutdown()
        if not was_muted:
            subprocess.run(["osascript", "-e", "set volume without output muted"], check=False)
    (out / "requests.json").write_text(json.dumps(SEEN, indent=2))
    (out / "results.json").write_text(json.dumps(results, indent=2, default=str))
    passed = sum(1 for r in results if r["ok"])
    print("%d/%d passed" % (passed, len(results)), flush=True)
    sys.exit(0 if passed == len(results) else 1)


if __name__ == "__main__":
    main()
