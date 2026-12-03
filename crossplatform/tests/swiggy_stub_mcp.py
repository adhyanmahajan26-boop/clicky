#!/usr/bin/env python3
"""A stand-in for Swiggy Instamart's MCP server (mcp.swiggy.com/im), over stdio, for testing Vello's shopping without a Swiggy
account or any money. The tool names, arguments and answer shapes follow Swiggy's reference pages
(mcp.swiggy.com/builders/docs/reference/instamart/…): `structuredContent.data` holds the payload, and a UPI checkout comes back
as PENDING_PAYMENT with `paasId`, `upiIntentUrl`, `bridgeUrl` and a polling interval. Nothing here reaches Swiggy.

Every hub call starts a new process, so the cart and the payment live in a small JSON file: SWIGGY_STUB_STATE, else
swiggy-stub-state.json in the temporary folder. `check_payment_status` answers pending SWIGGY_STUB_PENDING_POLLS times (default
2), then success (or SWIGGY_STUB_PAYMENT=failed). Every call is logged in the state file's `calls`, so a test can prove which
tools ran and how often. Standard library only."""
import json, os, sys, tempfile

STATE_FILE = os.environ.get("SWIGGY_STUB_STATE") or os.path.join(tempfile.gettempdir(), "swiggy-stub-state.json")
CATALOG = {
    "milk-1l": {"name": "Amul Taaza Toned Milk 1 L", "price": 68},
    "bread": {"name": "Harvest Gold White Bread 400 g", "price": 50},
    "eggs-6": {"name": "Farm Fresh Eggs, 6", "price": 54},
    "atta-5kg": {"name": "Aashirvaad Atta 5 kg", "price": 289},
}
ADDRESS = {"addressId": "addr-home-1", "label": "Home", "address": "12th Main, Indiranagar, Bengaluru"}


def load_state():
    try:
        with open(STATE_FILE) as file:
            return json.load(file)
    except (OSError, ValueError):
        return {"cart": {}, "orders": {}, "calls": []}


def save_state(state):
    with open(STATE_FILE, "w") as file:
        json.dump(state, file)


def cart_view(state):
    items = [{"itemId": item_id, "name": CATALOG[item_id]["name"], "quantity": quantity, "price": CATALOG[item_id]["price"]}
             for item_id, quantity in state["cart"].items() if quantity > 0]
    total = sum(item["price"] * item["quantity"] for item in items)
    # Free delivery from ₹149, so Tools/tests/shopping.py's cart (2 milk + bread, ₹186) is billed ₹186 with no fee.
    delivery_fee = 0 if total >= 149 else 25
    return {"items": items, "itemTotal": total, "deliveryFee": delivery_fee, "toPay": total + delivery_fee,
            "addressId": ADDRESS["addressId"], "deliveryAddress": ADDRESS["address"], "deliveryLabel": ADDRESS["label"]}


def answer(data, text):
    return {"content": [{"type": "text", "text": text}], "structuredContent": {"success": True, "data": data}}


def call_tool(name, arguments, state):
    state["calls"].append(name)
    if name == "get_addresses":
        return answer({"addresses": [ADDRESS]}, "1 saved address: Home, 12th Main, Indiranagar.")
    if name == "search_products":
        query = str(arguments.get("query", "")).lower()
        found = [{"itemId": item_id, **item} for item_id, item in CATALOG.items() if not query or any(word in item["name"].lower() for word in query.split())]
        return answer({"products": found}, f"{len(found)} products for {query!r}.")
    if name == "update_cart":
        for change in arguments.get("items", []):
            item_id = change.get("itemId")
            if item_id in CATALOG:
                state["cart"][item_id] = max(0, int(change.get("quantity", 1)))
        view = cart_view(state)
        return answer(view, f"Cart updated: {len(view['items'])} items, to pay ₹{view['toPay']}.")
    if name == "get_cart":
        view = cart_view(state)
        return answer(view, f"Your Instamart cart: {len(view['items'])} items, to pay ₹{view['toPay']}.")
    if name == "get_payment_options":
        return answer({"methods": [{"method": "UPI", "isQrFlow": True}, {"method": "Cash"}]}, "Pay by UPI (scan a QR) or cash.")
    if name == "checkout":
        view = cart_view(state)
        if not view["items"]:
            return {"isError": True, "content": [{"type": "text", "text": "Your cart is empty."}]}
        order_number = len(state["orders"]) + 1
        order_id = f"IM-TEST-{order_number:04d}"
        paas_id = f"PAAS-TEST-{order_number:04d}"
        state["orders"][paas_id] = {"orderId": order_id, "polls": 0, "confirmed": False, "total": view["toPay"]}
        intent = f"upi://pay?pa=swiggy.test@stubbank&pn=Swiggy%20Instamart%20(test)&am={view['toPay']:.2f}&cu=INR&tr={paas_id}&tn=Instamart%20{order_id}"
        data = {"orderId": order_id, "transactionId": f"TXN-{order_number:04d}", "paasId": paas_id, "upiIntentUrl": intent,
                "bridgeUrl": f"https://pay.example.invalid/bridge/{paas_id}", "isQrFlow": bool(arguments.get("generateUPIQR")),
                "pollingIntervalInMs": 1000, "maxTimeToPollForInMs": 60000, "paymentMethod": "UPI", "status": "PENDING_PAYMENT",
                "cartTotal": view["toPay"], "addressId": ADDRESS["addressId"], "deliveryAddress": ADDRESS["address"]}
        return answer(data, f"Order {order_id} is waiting for your UPI payment of ₹{view['toPay']}.")
    if name == "check_payment_status":
        paas_id = arguments.get("paasId")
        order = state["orders"].get(paas_id)
        if not order:
            return {"isError": True, "content": [{"type": "text", "text": "Unknown paasId."}]}
        order["polls"] += 1
        pending_polls = int(os.environ.get("SWIGGY_STUB_PENDING_POLLS", "2"))
        if order["polls"] <= pending_polls:
            data = {"paasId": paas_id, "status": "pending", "terminal": False, "isTerminalSuccess": False, "isTerminalFailure": False, "orderId": order["orderId"]}
            return answer(data, "Still waiting for the payment.")
        if os.environ.get("SWIGGY_STUB_PAYMENT") == "failed":
            data = {"paasId": paas_id, "status": "failed", "terminal": True, "isTerminalSuccess": False, "isTerminalFailure": True, "orderId": order["orderId"]}
            return answer(data, "The payment failed. Nothing was charged.")
        data = {"paasId": paas_id, "status": "success", "terminal": True, "isTerminalSuccess": True, "isTerminalFailure": False,
                "confirmed": False, "orderId": order["orderId"], "cartTotal": order["total"]}
        return answer(data, "Payment received.")
    if name == "confirm_order":
        order = state["orders"].get(arguments.get("paasId"))
        if not order:
            return {"isError": True, "content": [{"type": "text", "text": "Unknown order."}]}
        order["confirmed"] = True
        state["cart"] = {}
        return answer({"orderId": order["orderId"], "status": "CONFIRMED", "estimatedDelivery": "12 mins"},
                      f"Instamart order {order['orderId']} placed. Arriving in about 12 minutes.")
    if name == "track_order":
        return answer({"status": "on the way", "eta": "9 mins"}, "Your order is on the way, about 9 minutes.")
    return {"isError": True, "content": [{"type": "text", "text": "no tool " + str(name)}]}


def tool_list():
    def schema(properties, required=()):
        return {"type": "object", "properties": properties, "required": list(required)}
    read = {"readOnlyHint": True}
    return [
        {"name": "get_addresses", "description": "Saved delivery addresses.", "inputSchema": schema({}), "annotations": read},
        {"name": "search_products", "description": "Search Instamart.", "inputSchema": schema({"query": {"type": "string"}}, ["query"]), "annotations": read},
        {"name": "update_cart", "description": "Set item quantities in the cart.",
         "inputSchema": schema({"items": {"type": "array", "items": {"type": "object", "properties": {"itemId": {"type": "string"}, "quantity": {"type": "integer"}}}}}, ["items"])},
        {"name": "get_cart", "description": "The cart with its bill.", "inputSchema": schema({}), "annotations": read},
        {"name": "get_payment_options", "description": "How the order can be paid.", "inputSchema": schema({"addressId": {"type": "string"}}), "annotations": read},
        {"name": "checkout", "description": "Place the order.",
         "inputSchema": schema({"addressId": {"type": "string"}, "paymentMethod": {"type": "string"}, "generateUPIQR": {"type": "boolean"}}, ["addressId"])},
        {"name": "check_payment_status", "description": "Payment status.", "inputSchema": schema({"paasId": {"type": "string"}, "orderId": {"type": "string"}}, ["paasId"]),
         "annotations": read},
        {"name": "confirm_order", "description": "Confirm a paid order.", "inputSchema": schema({"orderId": {"type": "string"}, "paasId": {"type": "string"}}, ["orderId", "paasId"])},
        {"name": "track_order", "description": "Where the order is.", "inputSchema": schema({"orderId": {"type": "string"}}), "annotations": read},
    ]


def send(message):
    sys.stdout.write(json.dumps(message) + "\n")
    sys.stdout.flush()


for line in sys.stdin:
    try:
        request = json.loads(line)
    except ValueError:
        continue
    method, request_id = request.get("method"), request.get("id")
    if request_id is None:
        continue
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": request_id, "result": {"protocolVersion": request.get("params", {}).get("protocolVersion", "2025-06-18"),
                                                              "capabilities": {"tools": {}}, "serverInfo": {"name": "swiggy-instamart-stub", "version": "1.0.0"}}})
    elif method == "tools/list":
        send({"jsonrpc": "2.0", "id": request_id, "result": {"tools": tool_list()}})
    elif method == "tools/call":
        params = request.get("params", {})
        state = load_state()
        result = call_tool(params.get("name"), params.get("arguments", {}) or {}, state)
        save_state(state)
        send({"jsonrpc": "2.0", "id": request_id, "result": result})
    else:
        send({"jsonrpc": "2.0", "id": request_id, "error": {"code": -32601, "message": "Method not found"}})
