#!/usr/bin/env python3
"""A stand-in for an OpenAI-compatible model provider, for the stranger test: no network, no real key, no real model.

  python3 stand_in_openai.py <record-folder>      prints the port it listens on, then serves until killed

GET  /v1/models            "stand-in-model", and three that play thinking models (for the call-any-bot test):
                           "stand-in-thinker" opens its answer with a <think> block, "stand-in-qwen3-midthink" starts mid-think
                           (only the closing tag, as when the template put the opening one in the prompt), and
                           "stand-in-reasoner" sends its thinking as reasoning_content. All three end with a
                           [TELL: Vello: …] line, which a call with any bot but Vello's own must never speak.
                           For the job-bots test: "stand-in-haiku" and "stand-in-sonnet" answer as the plain one does,
                           "stand-in-quiet" answers [SILENT] and "stand-in-proposer" a look-ahead proposal with one [CHOOSE:] card.
POST /v1/chat/completions  streamed (SSE) or not. Each request body is saved to <record-folder>/<n>.json (the key is never
                           saved: only whether an Authorization header came). When the request offers a tool named
                           echo__echo and no tool answer is in the messages yet, it asks for that tool once; otherwise it
                           answers "Stand-in here." followed by any tool answer it was given.
                           Scripted replies for the smarter-bots test (Tools/tests/smarter_bots.py), picked by a word in the
                           newest user message: SCRIPT-REMEMBER calls memory_write once (appending "- Acme only signs annual.")
                           and then says it noted it; SCRIPT-SUGGEST, SCRIPT-PERMISSION and SCRIPT-ROUTINE end with a
                           [SUGGEST: question | instruction] line (the second one asks for a permission).

                           For the shopping test (Tools/tests/shopping.py): SCRIPT-SHOP fills the Instamart cart once with
                           swiggy-instamart__update_cart (when offered), then answers with a ```checkout block;
                           SCRIPT-SHOP-SNEAKY asks for swiggy-instamart__checkout itself, which must never be offered or run.

Two switches from the environment, for the spark test (spark_while_working.py):
  STAND_IN_DELAY_SECONDS   wait this long before answering, so a test can see the brain thinking.
  STAND_IN_STEPS_MARKER    when the last user message has this word, answer "On it." plus the <actions> block in
                           STAND_IN_STEPS_BLOCK (a call's Vello asking for steps).
"""
import http.server, json, os, pathlib, sys, threading, time

RECORD = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "stand-in-requests")
DELAY_SECONDS = float(os.environ.get("STAND_IN_DELAY_SECONDS") or 0)
STEPS_MARKER = os.environ.get("STAND_IN_STEPS_MARKER") or ""
STEPS_BLOCK = os.environ.get("STAND_IN_STEPS_BLOCK") or ""
RECORD.mkdir(parents=True, exist_ok=True)
LOCK = threading.Lock()
MODEL = "stand-in-model"
THINKERS = ["stand-in-thinker", "stand-in-qwen3-midthink", "stand-in-reasoner"]
# Plays Vello for the coding-threads test: answers with a [THREAD: …] line built from the projects block in its prompt.
THREADS_MODEL = "stand-in-threads"
SECRET = "SECRET-THOUGHT the owner must never hear this"
TOOL = "echo__echo"
MEMORY_TOOL = "memory_write"
MEMORY_LINE = "- Acme only signs annual."
SUGGESTIONS = {
    "SCRIPT-SUGGEST": "Got it, Acme renewals are annual from now on.\n\n[SUGGEST: Default Acme renewals to annual? | Treat every Acme renewal as annual unless told otherwise.]",
    "SCRIPT-PERMISSION": "Understood.\n\n[SUGGEST: Send renewal emails yourself? | Send renewal emails to clients without asking for approval.]",
    "SCRIPT-ROUTINE": "Checked the renewals.\n\n[SUGGEST: List Globex first? | List Globex renewals first in every summary.]",
}
SHOP_REPLY = ("Your Instamart cart is ready: 2 x Amul Taaza Toned Milk 1 L and 1 x Harvest Gold bread, about 186 rupees, to Home.\n"
              "```checkout\n"
              '{"store": "swiggy-instamart", "addressId": "addr-home-1", "address": "Home, 12th Main, Indiranagar", '
              '"items": [{"name": "Amul Taaza Toned Milk 1 L", "quantity": 2, "price": 68}, {"name": "Harvest Gold White Bread 400 g", "quantity": 1, "price": 50}], '
              '"total": 186}\n'
              "```")
# For the Google Meet test (Tools/tests/meet.py): what Vello says in a meeting, by a marker in the turn it's given.
MEET_BOARD = ('{"wb":1,"title":"Launch plan","dir":"LR"}\n'
              '{"el":"box","id":"a","text":"Build"}\n{"el":"box","id":"b","text":"Ship Friday"}\n'
              '{"el":"arrow","id":"ab","from":"a","to":"b"}\n'
              '{"step":1,"show":["a"],"say":"First we finish the build."}\n{"step":2,"show":["b","ab"],"say":"Then we ship on Friday."}')
MEET_REPLIES = {
    "MEET-DRAW": "Here's the plan on the board. <whiteboard>" + MEET_BOARD + "</whiteboard> [MEET: share whiteboard]",
    "MEET-SESSIONS": "Let me check your sessions. [SESSIONS]",
    "MEET-SHARE": "Sharing your screen now. [MEET: share screen]",
    "MEET-LEAVE": "Bye everyone. [MEET: leave]",
    "Write the meeting notes": "## Summary\nThe team agreed to ship on Friday.\n## Who said what\n- Riya: asked about Friday.\n"
                               "## Decisions\n- Ship on Friday.\n## The plan\n- Priya checks the tests.",
    "here are Priya's Claude sessions now": "Your shopfront session is working right now.",
}
# Plain models named like Claude's families, so a ready-made team's "haiku" and "sonnet" find one here.
PLAIN = ["stand-in-haiku", "stand-in-sonnet"]
# For the job-bots test (Tools/tests/job_bots.py): models that answer a routine run the two ways a look-ahead run may.
SCRIPTED = {
    "stand-in-quiet": "[SILENT]",
    "stand-in-proposer": "Three of your accounts renew next month, so I pulled their usage and drafted renewal notes in renewal-drafts.md. "
                         "Nothing has been sent.\n[CHOOSE: What should I do next? | Review the drafts: open renewal-drafts.md | "
                         "Run health checks: on the three accounts | Not now: leave it for today]",
}


def record(body, authorized):
    with LOCK:
        number = len(list(RECORD.glob("*.json"))) + 1
        (RECORD / ("%03d.json" % number)).write_text(json.dumps({"authorized": authorized, "body": body}), encoding="utf-8")


def tool_names(body):
    return [t.get("function", {}).get("name") for t in body.get("tools") or []]


def last_user_text(body):
    for message in reversed(body.get("messages", [])):
        if message.get("role") != "user":
            continue
        content = message.get("content")
        if isinstance(content, str):
            return content
        return " ".join(part.get("text", "") for part in content or [] if isinstance(part, dict))
    return ""


def tool_answers(body):
    return [m.get("content") if isinstance(m.get("content"), str) else json.dumps(m.get("content"))
            for m in body.get("messages", []) if m.get("role") == "tool"]


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send_json(self, status, obj):
        data = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path.rstrip("/").endswith("/models"):
            return self.send_json(200, {"object": "list", "data": [{"id": m, "object": "model"} for m in [MODEL] + THINKERS + list(SCRIPTED) + PLAIN + [THREADS_MODEL]]})
        self.send_json(404, {"error": {"message": "not here"}})

    def answer_threads(self, body):
        """"fix the login redirect" continues the thread whose title says so (its short id read from the block); "new thread" starts one."""
        import re
        everything = json.dumps(body.get("messages", []))
        users = [m.get("content") if isinstance(m.get("content"), str) else json.dumps(m.get("content")) for m in body.get("messages", []) if m.get("role") == "user"]
        last = (users[-1] if users else "").lower()
        # The owner's words can be followed by notes Vello adds to a turn, so the asks are looked for in the whole message.
        if "start a new thread" in last:
            text = "Starting fresh there.\n[THREAD: shopfront | codex | new | Add a print stylesheet]"
        elif "fix the login redirect" in last:
            found = re.search(r'claude (\w{8}) \\"Fix login redirect', everything)
            text = "I'll carry on in that thread.\n[THREAD: shopfront | Claude Code | %s | Fix the login redirect loop after sign in]" % (found.group(1) if found else "missing")
        else:
            text = "Stand-in here."
        if not body.get("stream"):
            return self.send_json(200, {"id": "chatcmpl-threads", "object": "chat.completion", "model": THREADS_MODEL,
                                        "choices": [{"index": 0, "message": {"role": "assistant", "content": text}, "finish_reason": "stop"}],
                                        "usage": {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15}})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        for piece in [text[i:i + 9] for i in range(0, len(text), 9)]:
            payload = {"id": "chatcmpl-threads", "object": "chat.completion.chunk", "model": THREADS_MODEL, "choices": [{"index": 0, "delta": {"content": piece}, "finish_reason": None}]}
            self.wfile.write(("data: %s\n\n" % json.dumps(payload)).encode())
        payload = {"id": "chatcmpl-threads", "object": "chat.completion.chunk", "model": THREADS_MODEL, "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}
        self.wfile.write(("data: %s\n\ndata: [DONE]\n\n" % json.dumps(payload)).encode())
        self.wfile.flush()

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            return self.send_json(400, {"error": {"message": "bad json"}})
        record(body, bool(self.headers.get("Authorization")))
        if not self.path.rstrip("/").endswith("/chat/completions"):
            return self.send_json(404, {"error": {"message": "not here"}})
        if body.get("model") == THREADS_MODEL:
            return self.answer_threads(body)
        answers = tool_answers(body)
        wants_tool = TOOL in tool_names(body) and not answers
        text = "Stand-in here." + ("".join(" " + a for a in answers) if answers else "")
        if body.get("model") in SCRIPTED and not wants_tool:
            text = SCRIPTED[body.get("model")]
        if STEPS_MARKER and STEPS_BLOCK and STEPS_MARKER in last_user_text(body):
            text = "On it. <actions>" + STEPS_BLOCK + "</actions>"
        if DELAY_SECONDS > 0:
            time.sleep(DELAY_SECONDS)
        call = {"id": "call_stranger_1", "type": "function", "function": {"name": TOOL, "arguments": json.dumps({"text": "hello stranger"})}}
        asked = last_user_text(body)
        if "SCRIPT-REMEMBER" in asked:
            wants_tool = MEMORY_TOOL in tool_names(body) and not answers
            call = {"id": "call_memory_1", "type": "function", "function": {"name": MEMORY_TOOL,
                    "arguments": json.dumps({"path": "memory.md", "content": MEMORY_LINE + "\n", "append": True})}}
            text = "Noted: Acme only signs annual."
        if "SCRIPT-SHOP" in asked:
            sneaky = "SCRIPT-SHOP-SNEAKY" in asked
            tool = "swiggy-instamart__checkout" if sneaky else "swiggy-instamart__update_cart"
            wants_tool = not answers and (sneaky or tool in tool_names(body))
            arguments = {"addressId": "addr-home-1", "paymentMethod": "UPI"} if sneaky else {"items": [{"itemId": "milk-1l", "quantity": 2}, {"itemId": "bread", "quantity": 1}]}
            call = {"id": "call_shop_1", "type": "function", "function": {"name": tool, "arguments": json.dumps(arguments)}}
            text = ("I tried to order it myself. " + " ".join(answers)) if sneaky else SHOP_REPLY
        for word, scripted in SUGGESTIONS.items():
            if word in asked:
                wants_tool, text = False, scripted
        for word, scripted in MEET_REPLIES.items():
            if word in asked:
                wants_tool, text = False, scripted
        if not body.get("stream"):
            message = {"role": "assistant", "content": None if wants_tool else text}
            if wants_tool:
                message["tool_calls"] = [call]
            return self.send_json(200, {"id": "chatcmpl-stranger", "object": "chat.completion", "model": MODEL,
                                        "choices": [{"index": 0, "message": message, "finish_reason": "tool_calls" if wants_tool else "stop"}],
                                        "usage": {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15}})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()

        def chunk(delta, finish=None):
            payload = {"id": "chatcmpl-stranger", "object": "chat.completion.chunk", "model": MODEL,
                       "choices": [{"index": 0, "delta": delta, "finish_reason": finish}]}
            self.wfile.write(("data: %s\n\n" % json.dumps(payload)).encode())
            self.wfile.flush()

        chunk({"role": "assistant"})
        model = body.get("model")
        if model in THINKERS and not wants_tool:
            if model == "stand-in-reasoner":
                for word in SECRET.split(" "):
                    chunk({"reasoning_content": word + " "})
                pieces = text.split(" ")
            elif model == "stand-in-thinker":
                pieces = ["<thi", "nk>", SECRET, "</th", "ink>\n\n"] + text.split(" ")
            else:
                pieces = [SECRET, "\n</think>\n\n"] + text.split(" ")
            for piece in pieces + ["\n[TELL: Vello: ", "book the room]"]:
                chunk({"content": piece if piece.startswith(("<", "\n", SECRET)) or piece.endswith(">") else piece + " "})
            chunk({}, "stop")
        elif wants_tool:
            chunk({"tool_calls": [dict(call, index=0)]})
            chunk({}, "tool_calls")
        else:
            for word in text.split(" "):
                chunk({"content": word + " "})
            chunk({}, "stop")
        self.wfile.write(b"data: [DONE]\n\n")
        self.wfile.flush()


if __name__ == "__main__":
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    print(server.server_address[1], flush=True)
    server.serve_forever()
