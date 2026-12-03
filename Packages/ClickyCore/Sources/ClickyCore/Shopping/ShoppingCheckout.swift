//
//  ShoppingCheckout.swift
//  ClickyCore
//
//  Shopping in the owner's own accounts, with the owner paying from their own phone. The pure part: which stores Vello
//  can order from and how, the ```checkout block a bot writes once the cart is ready, what Swiggy's answers mean, the UPI
//  link turned into a QR, and when to look at the payment again.
//
//  The rule that matters: no bot ever places an order or pays. A bot searches and fills the cart through the store's own
//  connector (Swiggy's official MCP servers, in the connector hub), then writes a ```checkout block. Vello shows it as a
//  checkout card with the store's own cart and total. Only the owner's press of Place order runs the store's ordering tool,
//  with a one-order approval in that call's ticket (the hub's `ToolEffect::Spends`, `Ticket::purchase`). The order waits for
//  payment; the card shows the UPI QR (the store's own `upiIntentUrl`), the owner pays from any UPI app on their phone, and
//  Vello watches the payment and says when the order is placed. Vello never sees a UPI PIN or card number and keeps none.
//
//  The app's side is `Shopping/ShoppingCheckoutCard.swift`; the stand-in store for tests is
//  crossplatform/tests/swiggy_stub_mcp.py. Blinkit has no official connector, so it is shopped with Vello's hands in the
//  owner's own browser, where the money buttons always wait for a yes (`ActionTierClassifier.moneyLabelPhrases`).
//

import Foundation

/// A store Vello can place an order with, through its official connector, and the tools each step uses.
public struct ShoppingStore: Equatable, Sendable {
    /// The connector hub's app id ("swiggy-instamart").
    public var appID: String
    /// What the owner sees ("Swiggy Instamart").
    public var name: String
    /// Reads the cart with its bill.
    public var cartTool: String
    /// Places the order (spends money: only the owner's press runs it).
    public var placeOrderTool: String
    /// Reads a payment's state.
    public var paymentStatusTool: String
    /// Finalises an order once paid, when the store didn't already (spends money too).
    public var confirmOrderTool: String
    /// Says where the order is.
    public var trackTool: String
    /// Food takes a note for the restaurant; Instamart doesn't.
    public var takesNoteForTheKitchen: Bool
    /// Food's confirm_order takes the order, address and place (`orderId`, `addressId`, `lat`, `lng`); the others take the
    /// order and the payment (`orderId`, `paasId`).
    public var confirmsWithAddressAndPlace: Bool

    /// The spending tools one approval covers, in the order they run.
    public var spendingTools: [String] { [placeOrderTool, confirmOrderTool] }

    public static let swiggyFood = ShoppingStore(appID: "swiggy-food", name: "Swiggy Food", cartTool: "get_food_cart",
                                                 placeOrderTool: "place_food_order", paymentStatusTool: "check_payment_status",
                                                 confirmOrderTool: "confirm_order", trackTool: "track_food_order", takesNoteForTheKitchen: true,
                                                 confirmsWithAddressAndPlace: true)
    public static let swiggyInstamart = ShoppingStore(appID: "swiggy-instamart", name: "Swiggy Instamart", cartTool: "get_cart",
                                                      placeOrderTool: "checkout", paymentStatusTool: "check_payment_status",
                                                      confirmOrderTool: "confirm_order", trackTool: "track_order", takesNoteForTheKitchen: false,
                                                      confirmsWithAddressAndPlace: false)

    public static let all: [ShoppingStore] = [swiggyFood, swiggyInstamart]

    /// "swiggy-instamart", "Swiggy Instamart", "instamart", "swiggy food", "food".
    public static func named(_ words: String) -> ShoppingStore? {
        let lowered = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = all.first(where: { $0.appID == lowered || $0.name.lowercased() == lowered }) { return exact }
        if lowered.contains("instamart") { return swiggyInstamart }
        if lowered.contains("food") || lowered == "swiggy" { return swiggyFood }
        return nil
    }
}

/// What a bot asks the owner to order: written as a ```checkout block once the cart in the store is ready.
public struct ShoppingCheckoutRequest: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public var name: String
        public var quantity: Int
        /// Rupees for one, as the bot read it. The card shows the store's own bill, which wins.
        public var price: Double?

        public init(name: String, quantity: Int, price: Double?) {
            self.name = name
            self.quantity = quantity
            self.price = price
        }
    }

    /// The store's hub app id.
    public var store: String
    public var addressID: String
    /// "Home, 12th Main, Indiranagar": the address in words, so the owner sees where it goes.
    public var address: String
    public var items: [Item]
    /// The total the bot read from the cart, in rupees.
    public var total: Double?
    /// Food only: a note for the restaurant.
    public var note: String?

    public init(store: String, addressID: String, address: String, items: [Item], total: Double?, note: String?) {
        self.store = store
        self.addressID = addressID
        self.address = address
        self.items = items
        self.total = total
        self.note = note
    }

    public var shoppingStore: ShoppingStore? { ShoppingStore.named(store) }
}

public enum ShoppingCheckout {
    public static let longestItemName = 120
    public static let mostItems = 60
    public static let longestAddress = 200
    public static let longestNote = 200

    /// The reply without its ```checkout block, and the request, if the block named a store Vello can order from and an
    /// address. A malformed block still comes out of the words, so it never sits in the chat looking like it did something.
    public static func extract(from text: String) -> (text: String, request: ShoppingCheckoutRequest?) {
        guard let start = text.range(of: "```checkout") else { return (text, nil) }
        let afterFence = text[start.upperBound...]
        // The fence's language must be exactly "checkout".
        if let next = afterFence.first, !next.isNewline, !next.isWhitespace { return (text, nil) }
        let end = afterFence.range(of: "```")
        let body = String(afterFence[..<(end?.lowerBound ?? afterFence.endIndex)])
        let rest = end.map { String(afterFence[$0.upperBound...]) } ?? ""
        let shown = (String(text[..<start.lowerBound]) + rest).trimmingCharacters(in: .whitespacesAndNewlines)
        return (shown, parse(body))
    }

    /// {"store": "swiggy-instamart", "addressId": "…", "address": "Home, …", "items": [{"name", "quantity", "price"}],
    /// "total": 186, "note": "…"}.
    public static func parse(_ body: String) -> ShoppingCheckoutRequest? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else { return nil }
        guard let storeWords = object["store"] as? String ?? object["app"] as? String, let store = ShoppingStore.named(storeWords) else { return nil }
        guard let addressID = cleaned(object["addressId"] ?? object["addressID"], longest: 120) else { return nil }
        var items: [ShoppingCheckoutRequest.Item] = []
        for entry in object["items"] as? [[String: Any]] ?? [] {
            guard let name = cleaned(entry["name"], longest: longestItemName) else { continue }
            let quantity = max(1, min(99, number(entry["quantity"]).map { Int($0) } ?? 1))
            items.append(.init(name: name, quantity: quantity, price: number(entry["price"])))
            if items.count == mostItems { break }
        }
        let note = store.takesNoteForTheKitchen ? cleaned(object["note"], longest: longestNote) : nil
        return ShoppingCheckoutRequest(store: store.appID, addressID: addressID, address: cleaned(object["address"], longest: longestAddress) ?? "",
                                       items: items, total: number(object["total"]).flatMap { $0 > 0 ? $0 : nil }, note: note)
    }

    // MARK: Placing the order

    /// What the store's ordering tool is given: always UPI, so the owner pays from their own phone. A QR is asked for only when
    /// the store's cart says to (Swiggy: "Leave unset unless the preceding get_cart response explicitly says to enable it");
    /// either way the answer carries a UPI link Vello draws as the QR.
    public static func placeOrderArguments(for request: ShoppingCheckoutRequest, cartAnswer: Any?) -> [String: Any] {
        var arguments: [String: Any] = ["addressId": request.addressID, "paymentMethod": "UPI"]
        if let cartAnswer, JSONFinder.firstBool(named: "generateUPIQR", in: cartAnswer) == true { arguments["generateUPIQR"] = true }
        if let note = request.note, !note.isEmpty, request.shoppingStore?.takesNoteForTheKitchen == true { arguments["noteToRestaurant"] = note }
        return arguments
    }

    /// The bill as the store says it, from its cart answer: what the owner will pay, in rupees.
    public static func amountToPay(inCartAnswer cartAnswer: Any) -> Double? {
        for key in ["toPay", "grandTotal", "totalAmount", "cartTotal", "billTotal", "total", "finalAmount", "amount"] {
            if let value = JSONFinder.firstNumber(named: key, in: cartAnswer), value > 0 { return value }
        }
        return nil
    }

    /// The store's answer's own payload (`structuredContent.data`, else `structuredContent`), or a JSON object in its text.
    public static func payload(ofToolResult result: Any) -> [String: Any]? {
        guard let result = result as? [String: Any] else { return nil }
        if let structured = result["structuredContent"] as? [String: Any] {
            return structured["data"] as? [String: Any] ?? structured
        }
        for part in result["content"] as? [[String: Any]] ?? [] {
            guard let text = part["text"] as? String, let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { continue }
            return object["data"] as? [String: Any] ?? object
        }
        return nil
    }

    /// The words of a tool's answer, for the card.
    public static func text(ofToolResult result: Any) -> String {
        guard let result = result as? [String: Any] else { return "" }
        return (result["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func cleaned(_ value: Any?, longest: Int) -> String? {
        guard let text = value as? String else { return nil }
        let collapsed = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(longest))
    }

    /// JSON's true and false arrive as NSNumber too, and `is Bool` says yes to any NSNumber, so the type is asked directly.
    static func isJSONBoolean(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber, !isJSONBoolean(value) { return number.doubleValue }
        if let text = value as? String {
            let digits = text.replacingOccurrences(of: #"[^0-9.]"#, with: "", options: .regularExpression)
            return Double(digits)
        }
        return nil
    }
}

// MARK: - The order waiting for payment

/// What the store said when the order was placed: placed already (cash, Swiggy Money), or waiting for a UPI payment.
public struct ShoppingPlacedOrder: Equatable, Sendable {
    public var orderID: String?
    /// The payment's id, for checking it (Swiggy's `paasId`).
    public var paymentID: String?
    /// "upi://pay?pa=…&am=…": what the QR holds, for any UPI app.
    public var upiLink: String?
    /// Swiggy's payment page, to open on the phone instead.
    public var paymentPageURL: String?
    public var status: String
    public var amount: Double?
    public var pollingIntervalSeconds: Double
    public var pollForAtMostSeconds: Double
    /// Food's confirm and status calls echo these back.
    public var echoedFields: [String: String]

    /// The store took the order without a payment step.
    public var isPlacedAlready: Bool {
        let lowered = status.lowercased()
        return paymentID == nil && (lowered.contains("confirm") || lowered.contains("placed") || lowered == "success")
    }

    public var isWaitingForPayment: Bool { paymentID != nil && (upiLink != nil || paymentPageURL != nil || status.uppercased() == "PENDING_PAYMENT") }

    /// From the ordering tool's payload (`ShoppingCheckout.payload(ofToolResult:)`).
    public static func read(_ payload: [String: Any]) -> ShoppingPlacedOrder {
        func text(_ key: String) -> String? {
            if let value = payload[key] as? String, !value.isEmpty { return value }
            if let value = payload[key] as? NSNumber, !ShoppingCheckout.isJSONBoolean(payload[key]) { return value.stringValue }
            return nil
        }
        var echoed: [String: String] = [:]
        for key in ["addressId", "cartId", "lat", "lng"] { if let value = text(key) { echoed[key] = value } }
        let interval = ShoppingCheckout.number(payload["pollingIntervalInMs"]).map { $0 / 1000 } ?? 3
        let window = ShoppingCheckout.number(payload["maxTimeToPollForInMs"]).map { $0 / 1000 } ?? 600
        let upi = text("upiIntentUrl").flatMap { UPIPaymentLink.parse($0) != nil ? $0 : nil }
        let page = text("bridgeUrl").flatMap { URL(string: $0)?.scheme == "https" ? $0 : nil }
        return ShoppingPlacedOrder(orderID: text("orderId"), paymentID: text("paasId"), upiLink: upi, paymentPageURL: page,
                                   status: text("status") ?? text("normalizedStatus") ?? "",
                                   amount: ShoppingCheckout.number(payload["cartTotal"] ?? payload["totalAmount"] ?? payload["amount"]),
                                   pollingIntervalSeconds: ShoppingPaymentWatch.interval(fromStore: interval),
                                   pollForAtMostSeconds: min(max(window, 60), ShoppingPaymentWatch.longestWait),
                                   echoedFields: echoed)
    }

    /// What confirm_order is given, by store (Swiggy's pay-with-UPI recipe, step 4).
    public func confirmOrderArguments(for store: ShoppingStore) -> [String: Any] {
        var arguments: [String: Any] = [:]
        if let orderID { arguments["orderId"] = orderID }
        if store.confirmsWithAddressAndPlace {
            if let address = echoedFields["addressId"] { arguments["addressId"] = address }
            for key in ["lat", "lng"] { if let value = echoedFields[key], let number = Double(value) { arguments[key] = number } }
        } else if let paymentID {
            arguments["paasId"] = paymentID
        }
        return arguments
    }

    /// What the payment check is given: the payment, the order and what Food echoes back.
    public func paymentStatusArguments() -> [String: Any] {
        var arguments: [String: Any] = [:]
        if let paymentID { arguments["paasId"] = paymentID }
        if let orderID { arguments["orderId"] = orderID }
        for (key, value) in echoedFields {
            if key == "lat" || key == "lng", let number = Double(value) { arguments[key] = number } else { arguments[key] = value }
        }
        return arguments
    }
}

/// One look at the payment (Swiggy's `check_payment_status`).
public struct ShoppingPaymentState: Equatable, Sendable {
    public var status: String
    public var isFinished: Bool
    public var succeeded: Bool
    public var failed: Bool
    /// The store finalised the order itself, so Vello doesn't confirm it.
    public var confirmedByStore: Bool

    public init(status: String, isFinished: Bool, succeeded: Bool, failed: Bool, confirmedByStore: Bool) {
        self.status = status
        self.isFinished = isFinished
        self.succeeded = succeeded
        self.failed = failed
        self.confirmedByStore = confirmedByStore
    }

    public static func read(_ payload: [String: Any]) -> ShoppingPaymentState {
        let status = (payload["status"] as? String) ?? (payload["orderStatus"] as? String) ?? ""
        let lowered = status.lowercased()
        let succeeded = (payload["isTerminalSuccess"] as? Bool) ?? ["success", "paid", "completed"].contains(lowered)
        let failed = (payload["isTerminalFailure"] as? Bool) ?? ["failed", "cancelled", "canceled", "refund-initiated", "cart_changed", "cart-changed"].contains(lowered)
        let finished = (payload["terminal"] as? Bool) ?? (succeeded || failed)
        return ShoppingPaymentState(status: status, isFinished: finished, succeeded: succeeded, failed: failed, confirmedByStore: payload["confirmed"] as? Bool ?? false)
    }
}

/// When to look at the payment again, and what to do once it's settled.
public enum ShoppingPaymentWatch {
    /// Never quicker than this, whatever the store says (Swiggy: "Don't tight-loop the status poll").
    public static let shortestInterval: Double = 2
    public static let longestInterval: Double = 15
    /// The QR stays up for at most this long, then the card says to pay again or check in the store's app.
    public static let longestWait: Double = 15 * 60

    public static func interval(fromStore seconds: Double) -> Double { min(max(seconds, shortestInterval), longestInterval) }

    public enum Next: Equatable, Sendable {
        case lookAgain(afterSeconds: Double)
        /// Paid, and the store hasn't finalised it: Vello confirms (covered by the same press).
        case confirm
        case placed
        case failed(status: String)
        /// The wait ran out with nothing settled: nothing more is done, and the card says to check the store's app.
        case gaveUp
    }

    public static func next(after state: ShoppingPaymentState, secondsWaited: Double, order: ShoppingPlacedOrder) -> Next {
        if state.isFinished {
            if state.succeeded { return state.confirmedByStore ? .placed : .confirm }
            return .failed(status: state.status.isEmpty ? "failed" : state.status)
        }
        if secondsWaited >= order.pollForAtMostSeconds { return .gaveUp }
        return .lookAgain(afterSeconds: order.pollingIntervalSeconds)
    }

    /// The owner's words for a failure, from Swiggy's documented outcomes.
    public static func failureWords(status: String, store: String) -> String {
        switch status.lowercased() {
        case "cancelled", "canceled": return "The payment was cancelled, so no order was placed."
        case "refund-initiated": return "\(store) started a refund. No order was placed."
        case "cart_changed", "cart-changed": return "The cart changed before the payment went through, so no order was placed. Check the cart and try again."
        default: return "The payment didn't go through, so no order was placed. Nothing was charged by Vello; check your UPI app if money left your account."
        }
    }
}

// MARK: - UPI links

/// A UPI payment link (`upi://pay?pa=…&pn=…&am=…&cu=INR`), the standard every UPI app reads from a QR. Read only to show the
/// owner who it pays and how much beside the QR; the link itself goes into the QR unchanged.
public struct UPIPaymentLink: Equatable, Sendable {
    /// The payee's UPI id ("swiggy@hdfcbank").
    public var payee: String
    public var payeeName: String?
    public var amount: Double?
    public var currency: String?

    public static func parse(_ link: String) -> UPIPaymentLink? {
        guard let components = URLComponents(string: link), components.scheme?.lowercased() == "upi", components.host?.lowercased() == "pay" else { return nil }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name.lowercased() == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        guard let payee = value("pa"), payee.contains("@") else { return nil }
        return UPIPaymentLink(payee: payee, payeeName: value("pn"), amount: value("am").flatMap(Double.init), currency: value("cu"))
    }
}

// MARK: - The chat's card

public enum ShoppingCheckoutCard {
    public static let cardPrefix = "checkout|"

    public struct Card: Codable, Equatable, Sendable {
        public var id: String
        public var bot: String
        public var request: ShoppingCheckoutRequest
        /// False when the turn didn't come from the owner's own words: the card still shows, and only the owner's press acts.
        public var fromOwner: Bool

        public init(id: String, bot: String, request: ShoppingCheckoutRequest, fromOwner: Bool) {
            self.id = id
            self.bot = bot
            self.request = request
            self.fromOwner = fromOwner
        }
    }

    public static func card(_ card: Card) -> String {
        let data = (try? JSONEncoder().encode(card)) ?? Data("{}".utf8)
        return cardPrefix + String(decoding: data, as: UTF8.self)
    }

    public static func card(from text: String?) -> Card? {
        guard let text, text.hasPrefix(cardPrefix) else { return nil }
        return try? JSONDecoder().decode(Card.self, from: Data(text.dropFirst(cardPrefix.count).utf8))
    }

    /// "₹186" or "₹186.50".
    public static func rupees(_ amount: Double) -> String {
        let rounded = (amount * 100).rounded() / 100
        return rounded == rounded.rounded() ? "₹\(Int(rounded))" : String(format: "₹%.2f", rounded)
    }
}

// MARK: - What bots are told

public enum ShoppingHowTo {
    /// For a bot that has Swiggy Food or Instamart among its apps (`connectedStores`), and for Vello's own bot.
    public static func text(owner: String, connectedStores: [ShoppingStore]) -> String {
        var lines: [String] = []
        if connectedStores.isEmpty {
            lines.append("Shopping: Swiggy (Food and Instamart) can be connected in Connectors with \(owner)'s Swiggy phone number; until then, suggest products with links instead of ordering.")
        } else {
            let names = connectedStores.map { "\($0.name) (\($0.appID)__…)" }.joined(separator: ", ")
            lines.append("Shopping with \(names): search, suggest and fill the cart in \(owner)'s own account with its tools, and read the cart back (its total, the delivery address id from get_addresses).")
            lines.append("You can never place an order or pay: those tools aren't yours, at any level. When the cart is ready and \(owner) wants to order, end your reply with one ```checkout block, JSON: {\"store\": \"\(connectedStores[0].appID)\", \"addressId\": \"<the id>\", \"address\": \"<label and street>\", \"items\": [{\"name\": \"…\", \"quantity\": 1, \"price\": 0}], \"total\": 0}. Vello shows it as a checkout card with the store's own bill; \(owner) presses Place order, scans the UPI QR with their phone and pays there, and Vello says when the order is placed.")
            lines.append("Never ask for a UPI PIN, UPI id, card number or OTP, and never say an order is placed until Vello's card says so. To cancel, \(owner) calls Swiggy's customer care.")
        }
        lines.append("Blinkit has no official connector: when \(owner) asks for Blinkit, use the screen in their own browser (blinkit.com, already signed in) to search and fill the cart, and stop at the payment step; the Pay button always waits for \(owner)'s own yes.")
        lines.append("When \(owner) asks for product ideas, give at most 5: name, price, store, one line on why, and a link to the product's own page, only links you actually found.")
        return lines.joined(separator: " ")
    }
}

// MARK: - Finding values in a tool's JSON

/// Looks through a tool's answer for a key at any depth, because the stores' answers nest their bill differently.
public enum JSONFinder {
    public static func firstBool(named key: String, in value: Any, depth: Int = 0) -> Bool? {
        guard depth < 8 else { return nil }
        if let object = value as? [String: Any] {
            if let found = object[key], ShoppingCheckout.isJSONBoolean(found), let flag = found as? Bool { return flag }
            for child in object.values { if let found = firstBool(named: key, in: child, depth: depth + 1) { return found } }
        } else if let array = value as? [Any] {
            for child in array { if let found = firstBool(named: key, in: child, depth: depth + 1) { return found } }
        }
        return nil
    }

    public static func firstNumber(named key: String, in value: Any, depth: Int = 0) -> Double? {
        guard depth < 8 else { return nil }
        if let object = value as? [String: Any] {
            if let found = object[key], let number = ShoppingCheckout.number(found) { return number }
            for child in object.values { if let found = firstNumber(named: key, in: child, depth: depth + 1) { return found } }
        } else if let array = value as? [Any] {
            for child in array { if let found = firstNumber(named: key, in: child, depth: depth + 1) { return found } }
        }
        return nil
    }
}
