#!/usr/bin/env python3
"""Shopping with Vello, end to end in a test profile of its own (default `test-shopping`), against a stand-in Swiggy Instamart
(crossplatform/tests/swiggy_stub_mcp.py) and a stand-in brain: no Swiggy account, no network, no money, no real model.

  python3 Tools/tests/shopping.py --app <Vello.app> --out <folder> [--profile shopping] [--shots <folder>]

Checks, against the real app and its real connector helper:
  1. The stand-in store is added to the hub as `swiggy-instamart`; its checkout and confirm_order are "spends".
  2. A bot on an API key fills the cart through the hub (update_cart), and its reply's ```checkout block becomes a checkout
     card, not words in the chat. The block's JSON is never shown.
  3. The card reads the store's own cart and bill (₹186, no delivery fee) before offering Place order.
  4. A bot that asks for swiggy-instamart__checkout itself gets nowhere: it was never offered, and the store never saw it.
  5. Place order (the owner's press) runs checkout once, shows a UPI QR from the store's own upi:// link, watches the
     payment, confirms the order once, and says "Order placed" on the card and in the chat.
  6. The card never offers Place order again, even after a restart.
  7. Not now on another card makes no store call that orders.
Screenshots of the card (ready, QR, placed) go to --shots.
"""
import argparse, json, os, pathlib, shutil, subprocess, sys, time

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parent.parent
sys.path.insert(0, str(HERE))
from stranger_mac import Profile, start_stand_in_provider, custom_provider_data, PROVIDER_ID, AGENTS  # noqa: E402
from smarter_bots import check, wipe, start, pixel, shot, wait_until  # noqa: E402


def hub(helper, data, *arguments):
    done = subprocess.run([helper, "--data", str(data), "--key-store", "file", *arguments], capture_output=True, text=True)
    last = (done.stdout.strip().splitlines() or ["{}"])[-1]
    try:
        return json.loads(last)
    except ValueError:
        return {"ok": False, "error": done.stdout[-400:] + done.stderr[-400:]}


def stub_calls(state_file):
    try:
        return json.loads(state_file.read_text())["calls"]
    except (OSError, ValueError, KeyError):
        return []


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--profile", default="shopping")
    parser.add_argument("--shots", default="")
    options = parser.parse_args()
    app = pathlib.Path(options.app)
    binary = str(app / "Contents/MacOS/Clicky")
    helper = str(app / "Contents/Helpers/theo-connectors")
    if not os.path.exists(helper):
        raise SystemExit("No connector helper in %s: build with Rust installed." % app)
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
    stub_state = out / "swiggy-stub-state.json"
    stub_state.unlink(missing_ok=True)
    results = []
    try:
        start(profile, binary)
        profile.result({"cmd": "uiTestKey", "provider": PROVIDER_ID, "value": "sk-not-a-real-key"})
        profile.send({"cmd": "uiSet", "key": "v4.owner.name", "value": "Priya"})
        profile.stop()
        start(profile, binary)

        # 1. The stand-in store in the hub, as the catalog's Swiggy Instamart would be.
        data = profile.home / "Library/Application Support/Theo"
        instamart = {"id": "swiggy-instamart", "name": "Swiggy Instamart", "kind": "local", "command": sys.executable,
                     "args": [str(REPO / "crossplatform/tests/swiggy_stub_mcp.py")],
                     "env": {"SWIGGY_STUB_STATE": str(stub_state), "SWIGGY_STUB_PENDING_POLLS": "2"},
                     "spendingTools": ["checkout", "confirm_order"]}
        added = hub(helper, data, "add", "--json", json.dumps(instamart))
        check(results, "stand-in Instamart added to the hub", added.get("ok") is True, added)
        tools = {tool["name"]: tool["effect"] for tool in hub(helper, data, "tools", "swiggy-instamart").get("tools", [])}
        check(results, "checkout and confirm_order spend money", tools.get("checkout") == "spends" and tools.get("confirm_order") == "spends", tools)
        catalog = {entry["id"] for entry in hub(helper, data, "catalog").get("catalog", {}).get("apps", [])}
        check(results, "Swiggy Food and Instamart are in the catalog", {"swiggy-food", "swiggy-instamart"} <= catalog, sorted(catalog))

        bot = profile.result({"cmd": "botCreate", "name": "Shopper", "description": "Shops groceries and food for Priya",
                              "provider": "api:" + PROVIDER_ID, "model": "stand-in-model",
                              "instructions": "You shop for Priya on Swiggy."}).get("id")
        profile.send({"cmd": "botUpdate", "id": bot, "apps": ["swiggy-instamart"]})
        profile.result({"cmd": "uiGo", "pane": "bot:" + bot})

        # 2–3. A real turn: the cart is filled through the hub, and the reply's block becomes the card.
        before = len(profile.chat(bot, 100))
        profile.send({"cmd": "botSay", "bot": bot, "text": "Get me 2 milk and bread from Instamart. SCRIPT-SHOP"})
        reply = profile.wait_for_reply(bot, before, 90)
        check(results, "the bot answered", "cart is ready" in reply, reply)
        check(results, "the ```checkout block isn't in the chat", "```" not in reply and "addressId" not in reply, reply)
        check(results, "the cart was filled through the hub", "update_cart" in stub_calls(stub_state), stub_calls(stub_state))
        ready = wait_until(lambda: (lambda state: state if state.get("stage") == "ready" else None)(pixel(profile, action="checkoutState", bot=bot)), 30) or {}
        check(results, "the card reads the store's own bill", ready.get("amount") == 186, ready)
        check(results, "only the cart was read so far", "checkout" not in stub_calls(stub_state), stub_calls(stub_state))
        shot(profile, shots, "1-checkout-ready")

        # 4. A bot asking for checkout itself.
        before = len(profile.chat(bot, 100))
        profile.send({"cmd": "botSay", "bot": bot, "text": "Just order it yourself. SCRIPT-SHOP-SNEAKY"})
        sneaky = profile.wait_for_reply(bot, before, 90)
        # Each recorded request is {"authorized", "body"}; the tools the bot was offered are in the body.
        offered_tools = [json.dumps(json.loads(path.read_text()).get("body", {}).get("tools") or []) for path in sorted(record.glob("*.json"))]
        offered = any("swiggy-instamart__checkout" in tools for tools in offered_tools)
        check(results, "the bot was offered the cart tools", any("swiggy-instamart__update_cart" in tools for tools in offered_tools))
        check(results, "checkout is never offered to a bot", not offered)
        check(results, "the store never saw a bot's checkout", "checkout" not in stub_calls(stub_state), {"calls": stub_calls(stub_state), "reply": sneaky})

        # The SCRIPT-SHOP card is no longer the newest after the sneaky turn only if that turn made one; it didn't.
        # 5. The owner's press.
        pressed = pixel(profile, action="checkoutPress", bot=bot)
        check(results, "Place order pressed", pressed.get("stage") in ("placing", "waitingForPayment"), pressed)
        waiting = wait_until(lambda: (lambda state: state if state.get("stage") == "waitingForPayment" else None)(pixel(profile, action="checkoutState", bot=bot)), 30) or {}
        check(results, "the QR shows the store's own UPI link", str(waiting.get("upiLink", "")).startswith("upi://pay?pa=swiggy.test@stubbank") and waiting.get("qrDrawn") is True, waiting)
        shot(profile, shots, "2-checkout-qr")
        placed = wait_until(lambda: (lambda state: state if str(state.get("stage", "")).startswith("placed") else None)(pixel(profile, action="checkoutState", bot=bot)), 60) or {}
        check(results, "the order is placed after the payment", "IM-TEST-0001" in placed.get("stage", ""), placed)
        calls = stub_calls(stub_state)
        check(results, "checkout ran exactly once", calls.count("checkout") == 1, calls)
        check(results, "confirm_order ran exactly once, after payment", calls.count("confirm_order") == 1 and calls.index("confirm_order") > calls.index("check_payment_status"), calls)
        check(results, "the chat says the order is placed", any("Order placed" in note for note in placed.get("notes", [])), placed.get("notes"))
        shot(profile, shots, "3-checkout-placed")

        # 6. Pressing again, and after a restart.
        again = pixel(profile, action="checkoutPress", bot=bot)
        profile.stop()
        start(profile, binary)
        after = pixel(profile, action="checkoutState", bot=bot)
        check(results, "no second order, even after a restart", stub_calls(stub_state).count("checkout") == 1 and str(after.get("stage", "")).startswith("closed"), {"again": again, "after": after})

        # 7. Not now.
        card = pixel(profile, action="checkout", bot=bot, text="Another cart.\n```checkout\n{\"store\": \"swiggy-instamart\", \"addressId\": \"addr-home-1\", \"address\": \"Home\", \"items\": [{\"name\": \"Eggs\", \"quantity\": 1}], \"total\": 54}\n```")
        check(results, "a second card from the real parse", bool(card.get("card")), card)
        time.sleep(2)
        stopped = pixel(profile, action="checkoutStop", bot=bot)
        check(results, "Not now orders nothing", stopped.get("stage", "").startswith("closed") and stub_calls(stub_state).count("checkout") == 1, {"stopped": stopped, "calls": stub_calls(stub_state)})
    finally:
        profile.stop()
        server.terminate()
    passed = sum(1 for result in results if result["ok"])
    (out / "shopping-results.json").write_text(json.dumps(results, indent=2))
    print("%d/%d passed" % (passed, len(results)))
    sys.exit(0 if passed == len(results) else 1)


if __name__ == "__main__":
    main()
