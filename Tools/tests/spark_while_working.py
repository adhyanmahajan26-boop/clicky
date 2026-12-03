#!/usr/bin/env python3
"""The spark under the pointer while work goes on, in a test profile of its own (`test-tmspark`), on a stand-in brain:
no network, no real key, no mic, no sound (a test profile's call plays at zero volume and opens no microphone).

  python3 Tools/tests/spark_while_working.py --app <Clicky.app or its binary> --out <folder>

Since every voice entry became a Vello call (#90), nothing drove the spark during work. Checks, against the real app,
with the debug inbox's `sparkStatus`:
  1. The overlay comes up with `sparkTest` and, once its 6 s show is over, breathes: no spin, no flight target set.
  2. Steps spin it: `actionsRun` with wait steps (dryRun false: waits act on nothing) spins it while they run, with
     ActionTaskController among the active sources, and it is back to idle when they end.
  3. A click step flies it: a dry run with a click on the screen's first element records the flight target (label,
     rect) without waiting, and the target is let go again (location cleared) after the flight.
  4. Vello's call spins it: a call on the stand-in brain (2 s to answer) spins it while the brain thinks; the stand-in
     answers with an <actions> block (a wait step), and the call's steps spin it too; while the answer is spoken and
     nothing else runs it does not spin; muting the call while its brain thinks stops the spin.
  5. Ending the call leaves no spin and no flight target.
  6. Idle cost: perfStatus before and after are the same idle loop (overlay body evaluations ~0, the cursor loop idle).
  7. With "Show" off (the spark hidden by choice), steps bring it up, spinning, and it fades again after.

Waiting for a yes is not driven here (it needs a real Send-like button on screen): ClickyCore SparkWorkStateTests
covers it. Physical input on this Mac cancels a running step (as it should); keep the mouse still while it runs.
"""
import argparse, json, os, pathlib, shutil, subprocess, sys, time, uuid

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from stranger_mac import Profile, start_stand_in_provider, custom_provider_data, PROVIDER_ID, AGENTS  # noqa: E402

STEPS_MARKER = "SPARK-STEPS"
CALL_STEPS_BLOCK = json.dumps({"goal": "wait a moment", "steps": [{"do": "wait", "seconds": 2.5}], "done": True}, separators=(",", ":"))


def wipe(profile):
    """A fresh profile: its folder and preferences gone. Test secrets live in its own file, so nothing touches the Keychain."""
    profile.stop()
    shutil.rmtree(profile.root, ignore_errors=True)
    subprocess.run(["defaults", "delete", profile.domain], capture_output=True)


def check(results, name, ok, detail=""):
    results.append({"check": name, "ok": bool(ok), "detail": detail})
    print(("PASS " if ok else "FAIL ") + name + ("" if ok else "  -> " + json.dumps(detail, default=str)[:700]), flush=True)


def debug_send(profile, obj, timeout=60):
    """The debug inbox (~/.clicky/debug-inbox in the profile's home): sparkTest, sparkStatus, perfStatus, actionsRun."""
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
        time.sleep(0.03)
    return {"ok": False, "error": "timeout"}


def debug_result(profile, obj, timeout=60):
    return debug_send(profile, obj, timeout).get("result") or {}


def spark(profile):
    return debug_result(profile, {"cmd": "sparkStatus"}, timeout=10)


def watch(profile, seconds, until=None, every=0.08):
    """sparkStatus samples for up to `seconds` (stops early once `until(sample)`), each with its time."""
    samples, began = [], time.time()
    while time.time() - began < seconds:
        sample = spark(profile)
        sample["t"] = round(time.time() - began, 2)
        samples.append(sample)
        if until and until(sample):
            break
        time.sleep(every)
    return samples


def brief(sample):
    call = sample.get("call") or {}
    return {"t": sample.get("t"), "spins": sample.get("spins"), "phase": sample.get("actionTaskPhase"), "sources": sample.get("activeSources"),
            "call": "".join(letter for flag, letter in [("live", "L"), ("thinking", "T"), ("looking", "K"), ("speaking", "S"), ("muted", "M")]
                            if call.get(flag)) or "-", "overlay": sample.get("isOverlayVisible"),
            "location": sample.get("detectedElementLocationSet")}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True)
    parser.add_argument("--out", required=True)
    options = parser.parse_args()
    app = pathlib.Path(options.app)
    binary = str(app / "Contents/MacOS/Clicky") if app.suffix == ".app" else str(app)
    out = pathlib.Path(options.out)
    out.mkdir(parents=True, exist_ok=True)
    record = out / "stand-in-requests"
    shutil.rmtree(record, ignore_errors=True)
    # The stand-in takes 2 s to answer (so the brain is seen thinking) and answers the marker with a step block.
    os.environ["STAND_IN_DELAY_SECONDS"] = "2"
    os.environ["STAND_IN_STEPS_MARKER"] = STEPS_MARKER
    os.environ["STAND_IN_STEPS_BLOCK"] = CALL_STEPS_BLOCK
    server, port = start_stand_in_provider(record)
    profile = Profile("tmspark")
    wipe(profile)
    profile.write_default("v2.setup.completed", "-bool", "true")
    profile.write_default("test.engines.missing", "-array", *AGENTS)
    profile.write_default("theo.providers.custom", "-data", custom_provider_data(port))
    profile.write_default("v2.call.model", "-string", "api:%s/stand-in-model" % PROVIDER_ID)
    results, timelines = [], {}
    try:
        profile.start(binary)
        profile.result({"cmd": "uiTestKey", "provider": PROVIDER_ID, "value": "sk-not-a-real-key"})
        # The key list is read at launch: start again so the stand-in counts as a brain.
        profile.stop()
        profile.start(binary)

        # 1. The overlay up, then breathing.
        debug_result(profile, {"cmd": "sparkTest"})
        first = spark(profile)
        check(results, "sparkTest puts the overlay up and spins it", first.get("isOverlayVisible") and first.get("spins"), first)
        time.sleep(7)
        idle = spark(profile)
        (out / "spark-idle.json").write_text(json.dumps(idle, indent=2))
        check(results, "after the test show the spark breathes: no spin, no flight target",
              idle.get("isOverlayVisible") and not idle.get("spins") and not idle.get("detectedElementLocationSet") and not idle.get("activeSources"), idle)
        time.sleep(6)
        perf_before = debug_result(profile, {"cmd": "perfStatus"})

        # 2. Steps spin it, and it stops when they end.
        reply = debug_send(profile, {"cmd": "actionsRun", "dryRun": False, "transcript": "wait a moment", "goal": "wait a moment", "done": True,
                              "steps": [{"do": "wait", "seconds": 1.5}, {"do": "wait", "seconds": 1.5}]})
        started = reply.get("result") or {"error": reply.get("error")}
        samples = watch(profile, 12, until=lambda s: s.get("t", 0) > 1 and s.get("actionTaskPhase") == "none")
        timelines["steps"] = [brief(s) for s in samples]
        running = [s for s in samples if s.get("actionTaskPhase") not in (None, "none")]
        check(results, "steps started (actionsRun, dryRun false)", started.get("started") is True, started)
        check(results, "the spark spins while the steps run, ActionTaskController asking",
              bool(running) and all(s.get("spins") and "ActionTaskController" in (s.get("activeSources") or []) for s in running), timelines["steps"])
        after = spark(profile)
        check(results, "the steps ended: back to idle, no flight target",
              after.get("actionTaskPhase") == "none" and not after.get("spins") and not after.get("detectedElementLocationSet"), after)
        status = debug_result(profile, {"cmd": "actionsStatus"})
        (out / "actions-after-steps.json").write_text(json.dumps(status, indent=2, default=str))

        # 3. A click step flies it (a dry run: nothing is pressed, the flight is not waited on).
        reply = debug_send(profile, {"cmd": "actionsRun", "dryRun": True, "transcript": "click it", "goal": "click it", "done": True,
                              "steps": [{"do": "click", "id": 1}]})
        decided = reply.get("result") or {"error": reply.get("error")}
        flown = spark(profile)
        (out / "dry-run-click.json").write_text(json.dumps({"decisions": decided, "sparkStatus": flown}, indent=2, default=str))
        decision = (decided.get("decisions") or [{}])[0]
        flight = flown.get("lastFlightTarget") or {}
        if decision.get("sparkFlies"):
            check(results, "a click step flies the spark to its target (flight target set, labelled beside the spark)",
                  flown.get("detectedElementLocationSet") and flight.get("label") and flight.get("rect") and "skipped" not in flight
                  and flight.get("labelShown") is True, {"decision": decision, "flight": flight})
            time.sleep(8)
            settled = spark(profile)
            check(results, "after the flight the target is let go (the riding spark shows again)", not settled.get("detectedElementLocationSet"), settled)
        else:
            # No element 1 with a frame on this screen, or it was refused: say what happened, nothing flew.
            check(results, "a click step's flight was decided (target or reason recorded)", bool(flight) or decision.get("failure") or decision.get("tier") == "refused",
                  {"decision": decision, "flight": flight})
            print("NOTE click flight not shown: %s" % json.dumps(decision, default=str)[:300], flush=True)

        # 4. Vello's call: thinking, the call's steps, speaking.
        profile.result({"cmd": "uiCallStart", "openingWords": STEPS_MARKER + " wait a moment please"})
        samples = watch(profile, 40, until=lambda s: s.get("t", 0) > 8 and s.get("actionTaskPhase") == "none"
                        and not (s.get("call") or {}).get("thinking") and not (s.get("call") or {}).get("looking"))
        timelines["call"] = [brief(s) for s in samples]
        thinking = [s for s in samples if (s.get("call") or {}).get("thinking")]
        call_steps = [s for s in samples if s.get("actionTaskPhase") in ("executing", "countdown", "waitingForModel")]
        speaking_only = [s for s in samples if (s.get("call") or {}).get("speaking") and s.get("actionTaskPhase") == "none"
                         and not (s.get("call") or {}).get("looking")]
        check(results, "the spark spins while Vello's call brain thinks (CallSparkActivitySource asking)",
              bool(thinking) and all(s.get("spins") and "CallSparkActivitySource" in (s.get("activeSources") or []) for s in thinking), timelines["call"])
        check(results, "the call's steps spin it (ActionTaskController asking)",
              bool(call_steps) and all(s.get("spins") and "ActionTaskController" in (s.get("activeSources") or []) for s in call_steps), timelines["call"])
        check(results, "no spin while Vello's answer is spoken and nothing else runs", bool(speaking_only) and all(not s.get("spins") for s in speaking_only),
              [brief(s) for s in speaking_only][:20])
        looked = [s for s in samples if (s.get("call") or {}).get("looking")]
        print("NOTE screen looks seen while sampling: %d (a capture is often quicker than one sample)" % len(looked), flush=True)
        check(results, "Vello's call steps ended: idle, no flight target",
              samples and samples[-1].get("actionTaskPhase") == "none" and not samples[-1].get("detectedElementLocationSet"), timelines["call"][-3:])

        # A second turn, muted while the brain thinks: no spin while muted.
        profile.result({"cmd": "uiCallStart", "openingWords": "and what now"})
        think_again = watch(profile, 5, until=lambda s: (s.get("call") or {}).get("thinking"))
        profile.result({"cmd": "uiCallMute", "on": True})
        muted = watch(profile, 1.0)
        timelines["muted"] = [brief(s) for s in think_again + muted]
        check(results, "muting the call while its brain thinks stops the spin",
              any((s.get("call") or {}).get("muted") for s in muted) and all(not s.get("spins") for s in muted if (s.get("call") or {}).get("muted")),
              timelines["muted"])

        # 5. The call ends.
        profile.send({"cmd": "uiCallEnd"})
        time.sleep(1.5)
        ended = spark(profile)
        (out / "spark-after-call.json").write_text(json.dumps(ended, indent=2))
        check(results, "after the call: not live, no spin, no flight target",
              "call" in ended and not ended["call"].get("live") and ended.get("spins") is False and ended.get("detectedElementLocationSet") is False, ended)

        # 6. Idle cost unchanged.
        time.sleep(3)
        perf_after = debug_result(profile, {"cmd": "perfStatus"})
        (out / "perf.json").write_text(json.dumps({"before": perf_before, "after": perf_after}, indent=2))
        print("perfStatus before: %s" % json.dumps(perf_before)[:400], flush=True)
        print("perfStatus after:  %s" % json.dumps(perf_after)[:400], flush=True)
        body_rate = lambda perf: sum(value for key, value in (perf.get("perSecond") or {}).items() if "body" in key.lower())
        check(results, "idle cost after the work is the same as before (overlay body evaluations, cursor loop not fast)",
              bool(perf_before.get("perSecond")) and bool(perf_after.get("perSecond")) and body_rate(perf_after) <= body_rate(perf_before) + 1
              and not perf_after.get("frameLoopRunning"), {"before": perf_before, "after": perf_after})
        # 7. The spark hidden by choice ("Show" off): work brings it up and it fades again after.
        profile.stop()
        profile.write_default("isClickyCursorEnabled", "-bool", "false")
        profile.start(binary)
        debug_result(profile, {"cmd": "sparkTest"})  # registers the sources; with Show off the overlay fades by itself
        time.sleep(8)
        hidden = spark(profile)
        check(results, "with Show off the spark is hidden once the test show is over", hidden.get("isOverlayVisible") is False
              and hidden.get("isClickyCursorEnabled") is False, hidden)
        debug_send(profile, {"cmd": "actionsRun", "dryRun": False, "transcript": "wait a moment", "goal": "wait a moment", "done": True,
                             "steps": [{"do": "wait", "seconds": 2}]})
        samples = watch(profile, 9, until=lambda s: s.get("t", 0) > 2.5 and s.get("actionTaskPhase") == "none" and s.get("isOverlayVisible") is False)
        timelines["hidden"] = [brief(s) for s in samples]
        running = [s for s in samples if s.get("actionTaskPhase") not in (None, "none")]
        check(results, "with Show off, work brings the spark up and it spins",
              bool(running) and all(s.get("isOverlayVisible") and s.get("spins") for s in running), timelines["hidden"])
        check(results, "with Show off, the spark fades again once the work ended",
              bool(samples) and samples[-1].get("isOverlayVisible") is False and samples[-1].get("actionTaskPhase") == "none", timelines["hidden"][-3:])
    finally:
        profile.stop()
        server.terminate()
        (out / "results.json").write_text(json.dumps(results, indent=2, default=str))
        (out / "timelines.json").write_text(json.dumps(timelines, indent=2, default=str))
    passed = sum(1 for r in results if r["ok"])
    print("\n%d of %d checks passed" % (passed, len(results)))
    return 0 if passed == len(results) else 1


if __name__ == "__main__":
    sys.exit(main())
