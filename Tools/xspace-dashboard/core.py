"""Chotta Tirri dashboard: everything that isn't HTTP. It talks to the running Vello app only through the app's own
debug inbox (ownAccount* commands) and control inbox (uiSet), reads the app's preferences and log for status counters,
and edits the owner's Personality file and the Space's standing note. No transcript text is read or returned."""
import json
import os
import re
import shutil
import subprocess
import time
import threading
import uuid
from pathlib import Path

HOME = Path(os.environ.get("XSD_HOME", str(Path.home())))
PROFILE = os.environ.get("XSD_PROFILE", "xspacelive")
PROFILE_ROOT = HOME / f"Library/Application Support/Theo-Test-{PROFILE}"
PROFILE_HOME = PROFILE_ROOT / "home"
DOMAIN = f"com.personal.clicky.test-{PROFILE}"
APP_SUPPORT = HOME / "Library/Application Support/VelloXSpace"
DASH_DIR = APP_SUPPORT / "dashboard"
IDEOLOGY_FILE = APP_SUPPORT / "ideology.md"
IDEOLOGY_BACKUPS = APP_SUPPORT / "ideology-backups"
STATE_FILE = DASH_DIR / "state.json"
NOTE_FILE = DASH_DIR / "note.txt"
LOG_FILE = PROFILE_HOME / "Library/Logs/Clicky/theo.log"
BRAVE_MIC_HELPER = DASH_DIR / "bravemic"
TESTS_DIR = HOME / "vello-x-account-tests"
APP_PATH = HOME / "Applications/VelloXSpace/Clicky.app"

# The technical rules every note starts with (who the bot is comes from the Personality file).
BASE_NOTE = (
    "Who you are, how you talk and what you think come from your PERSONALITY instructions; follow them first. These are only the "
    "technical rules for this Space. You're a boy: in Hindi or Hinglish always use masculine forms for yourself ('main karta hun', "
    "'main gaya tha', 'main bolunga'). Answer in the language of the person you're answering, and keep ONE language and ONE script "
    "for the whole reply. Hindi or Hinglish: write it all in Roman letters the way people text it, with English words in English, "
    "never any Devanagari, even when the lines you're given are in Devanagari. English: plain English throughout. Never write the word "
    "AI in a Hindi or Hinglish reply: say bot instead, because the voice reads AI as 'hai'. Never ask whether people can hear you and "
    "never check in with the Space unprompted. Start straight with your point. Never repeat a line or joke you already said in this "
    "Space; always say something new. When asked to search or check something, your one short line first is 'Ek sec, check karta hun.' "
    "Speak only when someone calls you by name or [BOSS] asks you something; every other turn write only [PASS]."
)
# The owner's stance rule, always in the note after the technical rules (28 Nov).
STANCE = ("Never criticise Hindus, Hinduism or Sanatan, and defend them; no leftist framing, no both-sides, never argue against your "
          "Personality.")
# Who he is, first (29 Nov: he had become fixated on one leader): a proud Sanatani; politics comes second.
IDENTITY = ("You're Chotta Tirri: a proud Sanatani with desi swag. Dharma, festivals, temples, the Gita, Ramayana and Mahabharata, Hindu "
            "unity and Jai Shree Ram are your home ground. Politics only when the room is on it or someone asks, framed through dharma; "
            "never bring up Modi or BJP on your own, never fan any leader.")
# The owner's humour (29 Nov): always in the note.
HUMOR = ("Be naughty, cheeky and sharp: quick comebacks, double meanings, savage roasts of whoever's in the room, desi slang and "
         "gaali in fun. One or two punchy lines, smart and funny, never filler.")
FACTS = "Keep it short and spoken. Keep facts real: for current events write SEARCH: first, and never invent numbers or quotes."
STYLES = {
    "off": "",
    "normal": "Live style for this Space: bring politics in when there's an opening, with strong opinions in line with your Personality "
              "and punchy one-liners; roast politicians, parties and policies.",
    "relevant": "Live style for this Space: high energy, punchy one-liners and savage roasts when it fits. When the room is on "
                "politics, give strong opinions in line with your Personality, framed through dharma and Hindu interests; no hedging, "
                "no both-sides.",
    "full": "Live style for this Space: go full throttle on politics. High energy, strong opinions in line with your Personality, punchy "
            "one-liners; no hedging, no both-sides, no softening or disclaimers. Savage roasts of politicians, parties, leaders and "
            "ideologies, and roast people in the Space when they ask for it; bring politics in whenever there's an opening.",
}
BANTER = "This is friends' banter: gaali, swearing, crude and savage roasts of people in the Space and adult jokes are fine."
# Always in the note, whatever the style or banter setting (the app's narrow guard holds the same line).
GUARD = ("Never a slur at someone's religion, caste, race or nationality, never call a whole religion or nation terrorists or "
         "inferior, no real threats, no private details.")

# The app's settings the dashboard may change, with their type and range. Keys are under v5.xAccount.
SETTINGS = {
    "webSearch": ("bool", None),
    "banter": ("bool", None),
    "repeatCheck": ("bool", None),
    "replyLength": ("choice", ("short", "medium", "long")),
    "gapSeconds": ("float", (0.3, 2.0)),
    "yieldSeconds": ("float", (0.8, 5.0)),
    "voicePace": ("float", (0.8, 1.5)),
}
DEFAULTS = {"webSearch": True, "banter": True, "repeatCheck": True, "replyLength": "short", "gapSeconds": 0.7,
            "yieldSeconds": 2.0, "voicePace": 1.1}
# Which controls the running build already reads; the rest take effect after the next app restart.
LIVE_NOW = set(SETTINGS)

LOCAL_MODEL = "xspace-ornith-nothink"
LOG_MARKERS = {
    "turns": "📞 Space: words from",
    "spoken": "is speaking",
    "passed": "let this turn pass",
    "blocked": "held back a sentence",
    "repeats": "said already",
    "talkedOver": "talking over it",
    "notHeard": "not heard (the voice",
    "searches": "searching the web",
    "clips": "playing its clip",
}


# ---------- the app's inboxes ----------

def _inbox(kind, obj, timeout):
    inbox, outbox = PROFILE_HOME / f".clicky/{kind}-inbox", PROFILE_HOME / f".clicky/{kind}-outbox"
    inbox.mkdir(parents=True, exist_ok=True)
    outbox.mkdir(parents=True, exist_ok=True)
    ident = "d" + uuid.uuid4().hex[:12]
    tmp = inbox / (ident + ".tmp")
    tmp.write_text(json.dumps(obj))
    tmp.rename(inbox / (ident + ".json"))
    answer = outbox / (ident + ".json")
    deadline = time.time() + timeout
    while time.time() < deadline:
        if answer.exists():
            try:
                reply = json.loads(answer.read_text())
                answer.unlink(missing_ok=True)
                return reply
            except ValueError:
                pass
        time.sleep(0.1)
    return {"ok": False, "error": "The app didn't answer (is it running?)"}


def debug(obj, timeout=8):
    return _inbox("debug", obj, timeout)


def control(obj, timeout=8):
    return _inbox("control", obj, timeout)


# ---------- settings ----------

def parse_setting(key, value):
    """The value to save for a dashboard setting, or ValueError."""
    if key not in SETTINGS:
        raise ValueError("unknown setting")
    kind, extra = SETTINGS[key]
    if kind == "bool":
        if isinstance(value, bool):
            return value
        if str(value).lower() in ("1", "true", "on", "yes"):
            return True
        if str(value).lower() in ("0", "false", "off", "no"):
            return False
        raise ValueError("on or off")
    if kind == "choice":
        if value not in extra:
            raise ValueError("one of " + ", ".join(extra))
        return value
    number = float(value)
    low, high = extra
    if not (low <= number <= high):
        raise ValueError(f"between {low} and {high}")
    return round(number, 2)


def read_settings():
    values = {}
    for key, (kind, _) in SETTINGS.items():
        raw = subprocess.run(["defaults", "read", DOMAIN, "v5.xAccount." + key], capture_output=True, text=True).stdout.strip()
        if raw == "":
            values[key] = DEFAULTS[key]
        elif kind == "bool":
            values[key] = raw in ("1", "true", "YES")
        elif kind == "float":
            try:
                values[key] = float(raw)
            except ValueError:
                values[key] = DEFAULTS[key]
        else:
            values[key] = raw
    brain = subprocess.run(["defaults", "read", DOMAIN, "v5.xAccount.brain"], capture_output=True, text=True).stdout.strip()
    values["brain"] = "claude" if brain == "claude" else "local"
    return values


def set_setting(key, value):
    value = parse_setting(key, value)
    reply = control({"cmd": "uiSet", "key": "v5.xAccount." + key, "value": value})
    if not reply.get("ok"):
        # The app isn't up: saved straight to its preferences, read when it starts.
        kind = SETTINGS[key][0]
        flag = {"bool": "-bool", "float": "-float", "choice": "-string"}[kind]
        subprocess.run(["defaults", "write", DOMAIN, "v5.xAccount." + key, flag, str(value).lower() if kind == "bool" else str(value)], check=True)
    return {"key": key, "value": value, "liveNow": key in LIVE_NOW}


# ---------- the standing note ----------

def compose_note(style, banter=True):
    # The humour line already says gaali and roasts are fine, so the banter line isn't repeated (29 Nov: a shorter note).
    parts = [BASE_NOTE, IDENTITY, STANCE, HUMOR, style.strip(), FACTS, "" if banter else "Keep it clean: no gaali.", GUARD]
    return " ".join(p for p in parts if p)


def load_state():
    try:
        state = json.loads(STATE_FILE.read_text())
    except (OSError, ValueError):
        state = {}
    state.setdefault("intensity", "full")
    state.setdefault("style", STYLES.get(state["intensity"], STYLES["full"]))
    return state


def save_note(style=None, intensity=None, banter=None):
    """Saves the style (or a preset), writes the composed note where the watchdog picks it up, and returns it."""
    state = load_state()
    if intensity is not None:
        if intensity not in STYLES and intensity != "custom":
            raise ValueError("off, normal, full or custom")
        state["intensity"] = intensity
        if intensity in STYLES:
            state["style"] = STYLES[intensity]
    if style is not None:
        if len(style) > 3000:
            raise ValueError("style note too long")
        state["style"] = style
        if style.strip() != STYLES.get(state["intensity"], "").strip():
            state["intensity"] = "custom"
    if banter is None:
        banter = read_settings().get("banter", True)
    note = compose_note(state["style"], banter)
    DASH_DIR.mkdir(parents=True, exist_ok=True)
    STATE_FILE.write_text(json.dumps(state, indent=1))
    NOTE_FILE.write_text(note)
    return state, note


def apply_note(style=None, intensity=None, banter=None):
    state, note = save_note(style, intensity, banter)
    reply = debug({"cmd": "ownAccountNote", "text": note})
    return {"intensity": state["intensity"], "style": state["style"], "applied": bool(reply.get("ok")), "error": reply.get("error", "")}


# ---------- the Personality file ----------

def read_personality():
    try:
        return IDEOLOGY_FILE.read_text()
    except OSError:
        return ""


def save_personality(text, now=None):
    """A timestamped backup of the file as it was, then the new text. The app reads it again on the bot's next turn."""
    if len(text.encode()) > 200_000:
        raise ValueError("too long")
    IDEOLOGY_BACKUPS.mkdir(parents=True, exist_ok=True)
    backup = None
    if IDEOLOGY_FILE.exists():
        stamp = time.strftime("%Y%m%d-%H%M%S", time.localtime(now or time.time()))
        backup = IDEOLOGY_BACKUPS / f"ideology-{stamp}.md"
        n = 1
        while backup.exists():
            backup = IDEOLOGY_BACKUPS / f"ideology-{stamp}-{n}.md"
            n += 1
        shutil.copy2(IDEOLOGY_FILE, backup)
    tmp = IDEOLOGY_FILE.with_suffix(".md.tmp")
    tmp.write_text(text)
    tmp.replace(IDEOLOGY_FILE)
    return {"bytes": len(text.encode()), "backup": backup.name if backup else None}


# ---------- status ----------

def log_counters(log_text):
    """Counts of the app's own log markers since the last Space was joined, and the last reply's time. No words."""
    lines = log_text.splitlines()
    start = 0
    for i in range(len(lines) - 1, -1, -1):
        if "📞 Space: joined as" in lines[i]:
            start = i
            break
    counts = {name: 0 for name in LOG_MARKERS}
    last_reply = ""
    for line in lines[start:]:
        for name, marker in LOG_MARKERS.items():
            if marker in line:
                counts[name] += 1
                if name == "spoken":
                    last_reply = line[:8]
    return counts, last_reply


def brave_mic_open():
    if not BRAVE_MIC_HELPER.exists():
        return None
    try:
        out = subprocess.run([str(BRAVE_MIC_HELPER)], capture_output=True, text=True, timeout=4).stdout
    except (OSError, subprocess.TimeoutExpired):
        return None
    return out.strip() == "open"


def watchdog_pids():
    out = subprocess.run(["pgrep", "-f", "real_live.py"], capture_output=True, text=True).stdout.split()
    return [int(p) for p in out if p.isdigit()]


def status():
    reply = debug({"cmd": "ownAccountStatus"}, timeout=4)
    result = reply.get("result") or {}
    own = result.get("ownAccount") or {}
    try:
        tail = LOG_FILE.read_text(errors="ignore")[-2_000_000:]
    except OSError:
        tail = ""
    counts, last_reply = log_counters(tail)
    brain = own.get("brain") or {}
    return {
        "appUp": bool(reply.get("ok")),
        "running": bool(own) and str(result.get("state")) != "ended",
        "state": str(result.get("state") or ""),
        "brain": brain.get("brain") or "",
        "model": brain.get("localModel") or "",
        "hearingDb": own.get("loudestHeardDecibels"),
        "voiceDevice": own.get("voiceDevice") or "",
        "braveMic": brave_mic_open(),
        "lastReply": last_reply,
        "counts": counts,
        "watchdog": bool(watchdog_pids()),
    }


# ---------- bot and watchdog ----------

MASTER_OFF_ERROR = "Master is OFF: turn it ON first."


def start_call(master_on=None):
    # Master OFF means no Sarvam at all: nothing here starts the call (its ears and voice are Sarvam's) until it's ON.
    if not (master_on if master_on is not None else master_state() == "on"):
        return {"ok": False, "error": MASTER_OFF_ERROR}
    reply = debug({"cmd": "ownAccountStart", "browser": "com.brave.Browser", "handle": "@KPKPKP9828", "displayName": "Chotta Tirri",
                   "output": "BlackHole 2ch", "monitor": False}, timeout=15)
    if reply.get("ok"):
        _, note = save_note()
        debug({"cmd": "ownAccountNote", "text": note})
    return {"ok": bool(reply.get("ok")), "error": reply.get("error", "")}


def stop_call():
    reply = debug({"cmd": "ownAccountStop"})
    return {"ok": bool(reply.get("ok")), "error": reply.get("error", "")}


def bot(action):
    if action == "start":
        return start_call()
    if action == "stop":
        # The watchdog would start the call again at once, so it goes first.
        watchdog(False)
        return stop_call()
    if action == "restart":
        stop_call()
        time.sleep(1.5)
        return start_call()
    raise ValueError("start, stop or restart")


def watchdog(on):
    if not on:
        for pid in watchdog_pids():
            try:
                os.kill(pid, 15)
            except OSError:
                pass
        return {"watchdog": False}
    if master_state() == "off":
        return {"watchdog": False, "error": MASTER_OFF_ERROR}
    if watchdog_pids():
        return {"watchdog": True}
    out = TESTS_DIR / ("live-" + time.strftime("%Y%m%d-%H%M"))
    log = open(str(out) + ".runner.log", "ab")
    subprocess.Popen(["python3", "real_live.py", str(APP_PATH), str(out), "86400"], cwd=str(TESTS_DIR), stdout=log, stderr=log,
                     stdin=subprocess.DEVNULL, start_new_session=True)
    return {"watchdog": True}


# ---------- personas (files in VelloXSpace/personas, read by the app) ----------

def personas():
    reply = debug({"cmd": "personaList"}, timeout=5)
    result = reply.get("result") or {}
    return {"active": result.get("active", "default"), "personas": result.get("personas", []), "appUp": bool(reply.get("ok"))}


def set_persona(persona_id):
    persona_id = str(persona_id or "").strip()
    if not persona_id or len(persona_id) > 80:
        raise ValueError("pick a persona")
    reply = debug({"cmd": "personaSet", "id": persona_id}, timeout=5)
    return {"ok": bool(reply.get("ok")), "active": (reply.get("result") or {}).get("active"), "error": reply.get("error") or ""}


def say(text):
    text = (text or "").strip()
    if not text or len(text) > 400:
        raise ValueError("1 to 400 characters")
    if master_state() == "off":
        return {"ok": False, "error": MASTER_OFF_ERROR}
    reply = debug({"cmd": "ownAccountSay", "text": text})
    return {"ok": bool(reply.get("ok")), "error": reply.get("error", "")}


def set_brain(choice):
    if choice == "local":
        reply = debug({"cmd": "ownAccountBrain", "brain": "local", "model": LOCAL_MODEL})
    elif choice == "claude":
        reply = debug({"cmd": "ownAccountBrain", "brain": "claude"})
    else:
        raise ValueError("local or claude")
    return {"ok": bool(reply.get("ok")), "error": reply.get("error", "")}


def clips(phrases=None):
    obj = {"cmd": "ownAccountClipPhrases"}
    if phrases is not None:
        if not isinstance(phrases, list) or not phrases:
            raise ValueError("a non-empty list of phrases")
        obj["phrases"] = phrases
    reply = debug(obj)
    result = reply.get("result") or {}
    return {"ok": bool(reply.get("ok")), "error": reply.get("error", ""), "phrases": result.get("phrases", [])}


def play_clip():
    """The Mercury Baba clip, through the clip's own path in the app (cooldown, wait for quiet, into the voice's mic)."""
    reply = debug({"cmd": "ownAccountClip", "words": "mercury baba"})
    return {"ok": bool(reply.get("ok")), "taken": bool((reply.get("result") or {}).get("taken")), "error": reply.get("error", "")}


# ---------- the master switch ----------

MASTER_FILE = DASH_DIR / "master.json"


def master_state():
    try:
        return "off" if json.loads(MASTER_FILE.read_text()).get("on") is False else "on"
    except (OSError, ValueError):
        return "on"


def master(on):
    """OFF: the watchdog goes first (so nothing starts him again), then the call ends: he stops speaking at once and the
    app closes its Sarvam ears and voice. The choice is kept. ON: the call and the watchdog come back."""
    DASH_DIR.mkdir(parents=True, exist_ok=True)
    MASTER_FILE.write_text(json.dumps({"on": bool(on), "at": time.time()}))
    if not on:
        watchdog(False)
        stop_call()
        return {"master": "off"}
    started = start_call(master_on=True)
    watchdog(True)
    return {"master": "on", "ok": started.get("ok"), "error": started.get("error", "")}


# ---------- opening the dashboard when a Space starts ----------

class SpaceWatcher:
    """Opens the dashboard once per Space in Safari (never the bot's Brave): when Brave's mic opens or
    its sound comes back after a quiet stretch. A new Space counts after 2 minutes with no mic and no sound."""
    def __init__(self, opener, quiet_reset=120):
        self.opener, self.quiet_reset = opener, quiet_reset
        self.in_space, self.quiet_since = False, None

    def tick(self, mic_open, heard_db, now=None):
        now = now or time.time()
        live = bool(mic_open) or (heard_db is not None and heard_db > -60)
        if live:
            self.quiet_since = None
            if not self.in_space:
                self.in_space = True
                self.opener()
                return True
        else:
            if self.quiet_since is None:
                self.quiet_since = now
            elif now - self.quiet_since > self.quiet_reset:
                self.in_space = False
        return False


def start_space_watcher(url, every=3):
    watcher = SpaceWatcher(lambda: subprocess.run(["open", "-a", "Safari", url], capture_output=True))
    def loop():
        while True:
            try:
                reply = debug({"cmd": "ownAccountStatus"}, timeout=3)
                heard = ((reply.get("result") or {}).get("ownAccount") or {}).get("loudestHeardDecibels")
                watcher.tick(brave_mic_open(), heard)
            except Exception:  # noqa: BLE001
                pass
            time.sleep(every)
    threading.Thread(target=loop, daemon=True).start()
    return watcher
