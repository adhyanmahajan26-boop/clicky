"""DJ mode on the dashboard: the owner's Spotify developer app keys (a private file), the one-time Spotify login with PKCE
(no client secret; the browser on this Mac comes back to http://127.0.0.1:8787/spotify/callback), and the app's DJ
commands through its debug inbox. Tokens and keys never leave this Mac except to Spotify."""
import base64
import hashlib
import json
import os
import secrets
import subprocess
import time
import urllib.parse
import urllib.request

import core

KEYS_FILE = core.APP_SUPPORT / "spotify-keys.json"
TOKENS_FILE = core.APP_SUPPORT / "spotify-tokens.json"
REDIRECT_URI = "http://127.0.0.1:8787/spotify/callback"
SCOPES = "user-read-playback-state user-modify-playback-state user-read-currently-playing"
_pending = {}  # state -> (verifier, created)


def _write_private(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(data, f)
    os.chmod(tmp, 0o600)
    tmp.replace(path)
    os.chmod(path, 0o600)


def save_keys(client_id, client_secret=""):
    client_id = (client_id or "").strip()
    if not client_id or len(client_id) > 100 or not client_id.isalnum():
        raise ValueError("a Client ID from developer.spotify.com")
    data = {"clientId": client_id}
    if client_secret:
        data["clientSecret"] = client_secret.strip()
    _write_private(KEYS_FILE, data)
    return {"saved": True, "hasSecret": bool(client_secret)}


def client_id():
    try:
        return json.loads(KEYS_FILE.read_text()).get("clientId") or ""
    except (OSError, ValueError):
        return ""


def connected():
    try:
        return bool(json.loads(TOKENS_FILE.read_text()).get("refresh_token"))
    except (OSError, ValueError):
        return False


def login_url(now=None):
    """The Spotify sign-in page for the owner, with a PKCE challenge kept here until Spotify sends him back."""
    cid = client_id()
    if not cid:
        raise ValueError("save the Client ID first")
    verifier = secrets.token_urlsafe(64)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    state = secrets.token_urlsafe(16)
    now = now or time.time()
    for old in [s for s, (_, at) in _pending.items() if now - at > 900]:
        _pending.pop(old, None)
    _pending[state] = (verifier, now)
    query = urllib.parse.urlencode({"client_id": cid, "response_type": "code", "redirect_uri": REDIRECT_URI, "scope": SCOPES,
                                    "code_challenge_method": "S256", "code_challenge": challenge, "state": state})
    return "https://accounts.spotify.com/authorize?" + query


def open_login():
    """Opens the sign-in page in Safari on this Mac (the redirect comes back to this Mac only)."""
    url = login_url()
    subprocess.run(["open", "-a", "Safari", url], capture_output=True)
    return {"opened": True}


def finish_login(code, state, post=None):
    """Spotify sent the owner back: the code is exchanged for tokens, kept in a private file."""
    entry = _pending.pop(state or "", None)
    if not entry or not code:
        raise ValueError("this sign-in link is old or wasn't started here; press Connect Spotify again")
    verifier, _ = entry
    form = urllib.parse.urlencode({"grant_type": "authorization_code", "code": code, "redirect_uri": REDIRECT_URI,
                                   "client_id": client_id(), "code_verifier": verifier}).encode()
    post = post or (lambda data: json.loads(urllib.request.urlopen(urllib.request.Request(
        "https://accounts.spotify.com/api/token", data=data, headers={"Content-Type": "application/x-www-form-urlencoded"}), timeout=10).read()))
    answer = post(form)
    if not answer.get("refresh_token"):
        raise ValueError("Spotify didn't give a login")
    _write_private(TOKENS_FILE, {"access_token": answer.get("access_token", ""), "refresh_token": answer["refresh_token"],
                                 "expires_at": time.time() + float(answer.get("expires_in", 3600)), "client_id": client_id()})
    return {"connected": True}


def disconnect():
    try:
        TOKENS_FILE.unlink()
    except OSError:
        pass
    return {"connected": False}


# ---------- the app's DJ commands ----------

ACTIONS = {"play", "queue", "pause", "resume", "next", "previous", "volumeUp", "volumeDown", "nowPlaying", "stop"}
SETTINGS = {"enabled": bool, "permission": str, "cooldownSeconds": float, "maxQueue": int, "duckLevel": float, "talkOverMusic": bool,
            "source": str, "folder": str, "volume": int}


def _reply(obj, timeout=12):
    reply = core.debug(obj, timeout=timeout)
    result = reply.get("result") or {}
    if not reply.get("ok"):
        result = dict(result, error=reply.get("error") or "The app didn't answer.")
    return result


def status():
    result = _reply({"cmd": "djStatus"}, timeout=6)
    result["spotifyConnected"] = connected()
    result["clientIdSaved"] = bool(client_id())
    return result


def command(action, query=None):
    if action not in ACTIONS:
        raise ValueError("unknown DJ action")
    obj = {"cmd": "djCommand", "action": action}
    if query:
        obj["query"] = str(query)[:200]
    return _reply(obj, timeout=15)


def track(mode, uri, title="", artist="", artwork=""):
    if mode not in ("play", "queue") or not str(uri).startswith(("spotify:track:", "file://")):
        raise ValueError("play or queue a spotify:track or a music-folder file")
    return _reply({"cmd": "djPlayTrack" if mode == "play" else "djQueueTrack", "uri": uri, "title": title, "artist": artist, "artworkURL": artwork})


def search(query):
    return _reply({"cmd": "djSearch", "query": str(query or "")[:200]}, timeout=15)


def queue_edit(op, index=None, src=None, dst=None):
    if op not in ("remove", "move", "clear"):
        raise ValueError("remove, move or clear")
    obj = {"cmd": "djQueueEdit", "op": op}
    if index is not None:
        obj["index"] = int(index)
    if src is not None and dst is not None:
        obj["from"], obj["to"] = int(src), int(dst)
    return _reply(obj)


def parse_settings(values):
    clean = {}
    for key, value in (values or {}).items():
        if key not in SETTINGS:
            raise ValueError("unknown DJ setting " + key)
        kind = SETTINGS[key]
        if kind is bool:
            clean[key] = bool(value)
        elif kind is int:
            clean[key] = int(value)
        elif kind is float:
            clean[key] = float(value)
        else:
            clean[key] = str(value)[:300]
    if "permission" in clean and clean["permission"] not in ("anyone", "hosts", "owner"):
        raise ValueError("anyone, hosts or owner")
    if "source" in clean and clean["source"] not in ("spotify", "folder"):
        raise ValueError("spotify or folder")
    return clean


def settings(values):
    return _reply({"cmd": "djSettings", "set": parse_settings(values)})
