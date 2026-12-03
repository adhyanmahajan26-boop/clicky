//
//  ShoppingCheckoutCard.swift
//  leanring-buddy
//
//  The checkout card: a bot filled a cart in the owner's own Swiggy account and wrote a ```checkout block, and this is where
//  the owner decides. The card reads the store's own cart and bill (never just the bot's word for it), and only the owner's
//  press of Place order places the order: Vello writes a ticket that approves this one order (`ConnectorHub.issuePurchaseTicket`)
//  and the hub runs the store's ordering tool once under it. Bots can't run that tool at any level (the hub's `spends`).
//
//  The order always asks for UPI. The store answers with a UPI link, which the card draws as a QR: the owner scans it with any
//  UPI app on their phone and pays there, with their own PIN. Vello never sees a PIN, a UPI id or a card number, and keeps
//  none. Meanwhile it looks at the payment every few seconds (never quicker than the store asks), confirms the order once paid
//  if the store didn't, and says "Order placed" on the card, in the chat and as an alert. A wait that runs out does nothing
//  more and says to check the store's app.
//
//  What happened to each card is kept (`v5.shopping.outcomes`), so a card whose order was started never offers Place order
//  again, even after a restart. Rules: ClickyCore `Shopping/ShoppingCheckout.swift`. Test commands: `uiPixel {action:
//  checkout | checkoutPress | checkoutStop | checkoutState}` (Diagnostics/ShoppingTestCommands.swift).
//

import AppKit
import ClickyCore
import Combine
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

// MARK: - After a bot's turn

extension BotsStore {
    /// Posts the checkout card. A turn that didn't come from the owner's own words still gets the card (nothing happens without
    /// their press), and says so.
    func postCheckout(_ request: ShoppingCheckoutRequest, from bot: NativeBot, conversationID: String, ownerTurn: Bool, exchangeID: String?) {
        guard let store = request.shoppingStore else { return }
        let card = ShoppingCheckoutCard.Card(id: UUID().uuidString, bot: bot.id, request: request, fromOwner: ownerTurn)
        var message = BotChatMessage(author: Self.noteAuthor, text: "\(bot.name) has a \(store.name) cart ready to order.", exchangeID: exchangeID)
        message.card = ShoppingCheckoutCard.card(card)
        post(message, to: conversationID)
    }
}

// MARK: - Each card's checkout

@MainActor
final class ShoppingCheckouts: ObservableObject {
    static let shared = ShoppingCheckouts()

    enum Stage: Equatable {
        /// Reading the store's own cart and bill.
        case checkingCart
        /// The store's bill, ready for the owner's press. `billWords`: the store's own words about the cart.
        case ready(amount: Double?, billWords: String)
        /// The store couldn't be reached or the cart couldn't be read.
        case unavailable(String)
        case placing
        case waitingForPayment(ShoppingPlacedOrder)
        case confirming
        case placed(String)
        case failed(String)
        /// Done with, one way or another, before or after a restart: these words, and no Place order.
        case closed(String)
    }

    @Published private(set) var stages: [String: Stage] = [:]
    private var cartAnswers: [String: Any] = [:]
    private var watchers: [String: Task<Void, Never>] = [:]
    private var purchaseTickets: [String: URL] = [:]
    /// What each card's store calls were, newest last, for the test profile's state reader.
    private(set) var log: [String: [String]] = [:]

    private static let outcomesKey = "v5.shopping.outcomes"

    func stage(for card: ShoppingCheckoutCard.Card) -> Stage {
        if let stage = stages[card.id] { return stage }
        if let outcome = Self.outcome(for: card.id) { return .closed(outcome) }
        return .checkingCart
    }

    // MARK: Kept outcomes

    private static func outcome(for cardID: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: outcomesKey) as? [String: String])?[cardID]
    }

    private static func keepOutcome(_ words: String, for cardID: String) {
        var all = UserDefaults.standard.dictionary(forKey: outcomesKey) as? [String: String] ?? [:]
        all[cardID] = words
        // The newest 300 are plenty: older cards have long scrolled away.
        if all.count > 300 { all = Dictionary(uniqueKeysWithValues: all.sorted { $0.key < $1.key }.suffix(300).map { ($0.key, $0.value) }) }
        UserDefaults.standard.set(all, forKey: outcomesKey)
    }

    private func note(_ line: String, for cardID: String) {
        log[cardID, default: []].append(line)
    }

    // MARK: The cart

    /// Reads the store's own cart for the card, once it shows (and again on Try again).
    func checkCart(_ card: ShoppingCheckoutCard.Card) {
        guard Self.outcome(for: card.id) == nil else { return }
        switch stages[card.id] {
        case .placing, .waitingForPayment, .confirming, .placed: return
        default: break
        }
        guard let store = card.request.shoppingStore else {
            stages[card.id] = .unavailable("Vello can't order from that store.")
            return
        }
        stages[card.id] = .checkingCart
        Task {
            let outcome = await readCart(card, store: store)
            // The owner may have pressed something in the meantime.
            guard stages[card.id] == .checkingCart else { return }
            stages[card.id] = outcome
        }
    }

    private func readCart(_ card: ShoppingCheckoutCard.Card, store: ShoppingStore) async -> Stage {
        guard ConnectorHub.isAvailable else { return .unavailable(ConnectorHub.helperMissingWords) }
        let apps = (try? await ConnectorHub.list()) ?? []
        guard let app = apps.first(where: { $0.id == store.appID }), app.enabled else {
            return .unavailable("\(store.name) isn't in Connectors on this Mac. Add it there and sign in with your Swiggy phone number.")
        }
        guard let ticket = try? ConnectorHub.issueTicket(botID: "vello-checkout", apps: [store.appID: .read], ownerAsked: true, expiresIn: 120) else {
            return .unavailable("Vello couldn't open \(store.name) for the cart.")
        }
        defer { ConnectorHub.revokeTicket(ticket) }
        do {
            // Only arguments the tool takes: Food's cart may want the address, Instamart's takes none.
            let tools = (try? await ConnectorHub.tools(appID: store.appID)) ?? []
            var arguments: [String: Any] = [:]
            if let cartTool = tools.first(where: { $0.name == store.cartTool }), Self.schema(cartTool.inputSchemaJSON, takes: "addressId") {
                arguments["addressId"] = card.request.addressID
            }
            note("call \(store.cartTool)", for: card.id)
            let result = try await ConnectorHub.call(appID: store.appID, tool: store.cartTool, argumentsJSON: Self.json(arguments), ticket: ticket)
            let answer = (try? JSONSerialization.jsonObject(with: result.resultJSON)) ?? [:]
            if result.isError { return .unavailable(result.text.isEmpty ? "\(store.name) couldn't read the cart." : result.text) }
            let payload = ShoppingCheckout.payload(ofToolResult: answer) ?? [:]
            cartAnswers[card.id] = payload
            let words = ShoppingCheckout.text(ofToolResult: answer)
            return .ready(amount: ShoppingCheckout.amountToPay(inCartAnswer: payload), billWords: String(words.prefix(600)))
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    // MARK: The owner's press

    /// Place order: the one place an order is ever placed. Only a press on the card calls this (and the test profile's driver,
    /// against a stand-in store).
    func placeOrder(_ card: ShoppingCheckoutCard.Card, bot: NativeBot?, conversationID: String) {
        guard case .ready = stages[card.id], Self.outcome(for: card.id) == nil, let store = card.request.shoppingStore else { return }
        stages[card.id] = .placing
        // Kept before anything goes out, so a restart can never offer this card's Place order again.
        Self.keepOutcome("Order started. If you didn't see it placed, check the \(store.name) app.", for: card.id)
        let longestWait = ShoppingPaymentWatch.longestWait
        let ticket: URL
        do {
            ticket = try ConnectorHub.issuePurchaseTicket(appID: store.appID, spendingTools: store.spendingTools, approvalID: card.id,
                                                          expiresIn: longestWait + 180)
        } catch {
            finish(card, .failed("Vello couldn't prepare the order: \(error.localizedDescription)"), keep: "Not ordered.")
            return
        }
        purchaseTickets[card.id] = ticket
        let arguments = ShoppingCheckout.placeOrderArguments(for: card.request, cartAnswer: cartAnswers[card.id])
        watchers[card.id] = Task {
            do {
                note("call \(store.placeOrderTool)", for: card.id)
                let result = try await ConnectorHub.call(appID: store.appID, tool: store.placeOrderTool, argumentsJSON: Self.json(arguments), ticket: ticket)
                let answer = (try? JSONSerialization.jsonObject(with: result.resultJSON)) ?? [:]
                if result.isError {
                    finish(card, .failed(result.text.isEmpty ? "\(store.name) didn't take the order." : result.text), keep: "Not ordered: \(store.name) didn't take it.")
                    return
                }
                let placed = ShoppingPlacedOrder.read(ShoppingCheckout.payload(ofToolResult: answer) ?? [:])
                if placed.isPlacedAlready {
                    orderPlaced(card, store: store, bot: bot, conversationID: conversationID, words: ShoppingCheckout.text(ofToolResult: answer))
                } else if placed.isWaitingForPayment {
                    stages[card.id] = .waitingForPayment(placed)
                    if let bot {
                        let amount = (placed.amount ?? card.request.total).map { ShoppingCheckoutCard.rupees($0) + " " } ?? ""
                        BotAlerts.shared.needs(bot: bot, title: "Pay \(amount)by UPI", line: "Scan the QR on the checkout card in Vello with your phone's UPI app.")
                    }
                    await watchPayment(card, store: store, order: placed, ticket: ticket, bot: bot, conversationID: conversationID)
                } else {
                    let words = ShoppingCheckout.text(ofToolResult: answer)
                    finish(card, .failed(words.isEmpty ? "\(store.name) answered in a way Vello doesn't know. Check the \(store.name) app." : words),
                           keep: "Check the \(store.name) app for this order.")
                }
            } catch {
                finish(card, .failed("\(store.name) couldn't be reached: \(error.localizedDescription) Check the \(store.name) app before trying again."),
                       keep: "Check the \(store.name) app for this order.")
            }
        }
    }

    /// Not now, before ordering.
    func notNow(_ card: ShoppingCheckoutCard.Card) {
        guard Self.outcome(for: card.id) == nil else { return }
        switch stages[card.id] {
        case .placing, .waitingForPayment, .confirming: return
        default: break
        }
        finish(card, .closed("Not ordered."), keep: "Not ordered.")
    }

    /// Stop waiting for the payment. The order isn't cancelled (only Swiggy's customer care does that), and an unpaid order
    /// isn't placed.
    func stopWaiting(_ card: ShoppingCheckoutCard.Card) {
        guard case .waitingForPayment = stages[card.id] else { return }
        let store = card.request.shoppingStore?.name ?? "the store"
        watchers[card.id]?.cancel()
        finish(card, .closed("Vello stopped watching the payment. If you paid, the order shows in the \(store) app."),
               keep: "Vello stopped watching the payment. If you paid, the order shows in the \(store) app.")
    }

    // MARK: Watching the payment

    private func watchPayment(_ card: ShoppingCheckoutCard.Card, store: ShoppingStore, order: ShoppingPlacedOrder, ticket: URL,
                              bot: NativeBot?, conversationID: String) async {
        let started = Date()
        var lookAfter = order.pollingIntervalSeconds
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(lookAfter * 1_000_000_000))
            if Task.isCancelled { return }
            let state: ShoppingPaymentState
            do {
                note("call \(store.paymentStatusTool)", for: card.id)
                let result = try await ConnectorHub.call(appID: store.appID, tool: store.paymentStatusTool,
                                                         argumentsJSON: Self.json(order.paymentStatusArguments()), ticket: ticket)
                let answer = (try? JSONSerialization.jsonObject(with: result.resultJSON)) ?? [:]
                state = ShoppingPaymentState.read(ShoppingCheckout.payload(ofToolResult: answer) ?? [:])
            } catch {
                // A missed look isn't the end: look again, until the wait runs out.
                state = ShoppingPaymentState(status: "", isFinished: false, succeeded: false, failed: false, confirmedByStore: false)
            }
            switch ShoppingPaymentWatch.next(after: state, secondsWaited: Date().timeIntervalSince(started), order: order) {
            case .lookAgain(let seconds):
                lookAfter = seconds
            case .placed:
                orderPlaced(card, store: store, bot: bot, conversationID: conversationID, words: "")
                return
            case .confirm:
                stages[card.id] = .confirming
                note("call \(store.confirmOrderTool)", for: card.id)
                let confirmed = try? await ConnectorHub.call(appID: store.appID, tool: store.confirmOrderTool,
                                                             argumentsJSON: Self.json(order.confirmOrderArguments(for: store)), ticket: ticket)
                if let confirmed, !confirmed.isError {
                    let answer = (try? JSONSerialization.jsonObject(with: confirmed.resultJSON)) ?? [:]
                    orderPlaced(card, store: store, bot: bot, conversationID: conversationID, words: ShoppingCheckout.text(ofToolResult: answer))
                } else {
                    finish(card, .failed("Your payment went through, but \(store.name) didn't confirm the order to Vello. Check the \(store.name) app; if it isn't there, call Swiggy's customer care on 080-67466729."),
                           keep: "Paid. Check the \(store.name) app for the order.")
                }
                return
            case .failed(let status):
                finish(card, .failed(ShoppingPaymentWatch.failureWords(status: status, store: store.name)), keep: "Not ordered: the payment didn't go through.")
                return
            case .gaveUp:
                finish(card, .closed("No payment came through in time, so Vello stopped watching. If you paid, the order shows in the \(store.name) app."),
                       keep: "No payment came through in time.")
                return
            }
        }
    }

    private func orderPlaced(_ card: ShoppingCheckoutCard.Card, store: ShoppingStore, bot: NativeBot?, conversationID: String, words: String) {
        let line = words.isEmpty ? "Your \(store.name) order is placed." : words
        finish(card, .placed(line), keep: "Order placed. \(line)")
        BotsStore.shared.post(BotChatMessage(author: BotsStore.noteAuthor, text: "Order placed with \(store.name). \(words)".trimmingCharacters(in: .whitespaces)), to: conversationID)
        if let bot { BotAlerts.shared.done(bot: bot, title: "Order placed", line: line) }
    }

    private func finish(_ card: ShoppingCheckoutCard.Card, _ stage: Stage, keep: String) {
        stages[card.id] = stage
        Self.keepOutcome(keep, for: card.id)
        watchers[card.id] = nil
        ConnectorHub.revokeTicket(purchaseTickets.removeValue(forKey: card.id))
    }

    // MARK: Helpers

    private static func json(_ arguments: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])) ?? Data("{}".utf8)
    }

    private static func schema(_ schemaJSON: Data, takes property: String) -> Bool {
        guard let schema = try? JSONSerialization.jsonObject(with: schemaJSON) as? [String: Any],
              let properties = schema["properties"] as? [String: Any] else { return false }
        return properties[property] != nil
    }

    /// A QR of the store's UPI link, sharp at any size (each module a block of pixels).
    static func qrImage(for link: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let representation = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        return image
    }
}

// MARK: - The card

/// "<Bot> · Swiggy Instamart": the store's bill and where it goes, Place order (the one filled button) and Not now; then the
/// UPI QR while the payment is awaited; then "Order placed".
struct ShoppingCheckoutCardView: View {
    let card: ShoppingCheckoutCard.Card
    let conversationID: String
    @ObservedObject private var store = BotsStore.shared
    @ObservedObject private var checkouts = ShoppingCheckouts.shared

    private var shop: ShoppingStore? { card.request.shoppingStore }
    private var storeName: String { shop?.name ?? card.request.store }
    private var bot: NativeBot? { store.bot(card.bot) }

    var body: some View {
        content
            .padding(.leading, 36)
            .onAppear { if checkouts.stages[card.id] == nil { checkouts.checkCart(card) } }
    }

    private var lead: PixelCardLead {
        if let bot { return .bot(bot, pixelState) }
        return .app(symbol: "cart", state: nil)
    }

    private var pixelState: PixelState {
        switch checkouts.stage(for: card) {
        case .checkingCart, .placing, .confirming: return .working
        case .ready, .waitingForPayment: return .needs
        case .placed: return .done
        case .failed, .unavailable: return .failed
        case .closed: return .idle
        }
    }

    @ViewBuilder private var content: some View {
        switch checkouts.stage(for: card) {
        case .checkingCart:
            PixelCard(tone: .working, lead: lead, name: "Checkout", context: storeName, question: "Checking your cart with \(storeName)…",
                      detail: itemsWords)
        case .ready(let amount, let billWords):
            PixelCard(tone: .needs, lead: lead, name: "Checkout", context: storeName, question: readyQuestion(amount),
                      buttons: [PixelCardButton(title: placeTitle(amount), primary: true) { checkouts.placeOrder(card, bot: bot, conversationID: conversationID) },
                                PixelCardButton(title: "Not now") { checkouts.notNow(card) }],
                      foot: footWords) {
                VStack(alignment: .leading, spacing: 6) {
                    if let items = itemsWords { Text(items).font(.system(size: 13)).foregroundColor(DS.Colors.textSecondary).fixedSize(horizontal: false, vertical: true) }
                    if !card.request.address.isEmpty {
                        Label("To " + card.request.address, systemImage: "mappin.and.ellipse").font(.system(size: 12)).foregroundColor(DS.Colors.textSecondary)
                    }
                    if !billWords.isEmpty {
                        Text("\(storeName) says: " + billWords).font(.system(size: 12)).foregroundColor(DS.Colors.textTertiary)
                            .lineLimit(5).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if let differs = totalsDiffer(storeAmount: amount) {
                        Label(differs, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundColor(DS.Colors.textSecondary)
                    }
                }
            }
        case .unavailable(let words):
            PixelCard(tone: .failed, lead: lead, name: "Checkout", context: storeName, question: "Vello couldn't read the cart", detail: words,
                      buttons: [PixelCardButton(title: "Try again", primary: true) { checkouts.checkCart(card) },
                                PixelCardButton(title: "Not now") { checkouts.notNow(card) }])
        case .placing:
            PixelCard(tone: .working, lead: lead, name: "Checkout", context: storeName, question: "Placing the order with \(storeName)…",
                      detail: "It waits for your UPI payment before it's placed.")
        case .waitingForPayment(let order):
            PixelCard(tone: .needs, lead: lead, name: "Pay by UPI", context: storeName, question: payQuestion(order),
                      buttons: [PixelCardButton(title: "Stop waiting") { checkouts.stopWaiting(card) }],
                      foot: "Pay in your own UPI app; Vello never sees your PIN. Waiting for the payment… Vello checks every few seconds.") {
                UPIPaymentPanel(order: order)
            }
        case .confirming:
            PixelCard(tone: .working, lead: lead, name: "Checkout", context: storeName, question: "Payment received. Confirming the order…")
        case .placed(let words):
            PixelCard(tone: .ok, lead: lead, name: "Order placed", context: storeName, question: "Your \(storeName) order is placed", detail: words)
        case .failed(let words):
            PixelCard(tone: .failed, lead: lead, name: "Checkout", context: storeName, question: "No order was placed", detail: words)
        case .closed(let words):
            PixelFoldedLine(tone: .quiet, did: words, about: storeName + (card.request.total.map { " · " + ShoppingCheckoutCard.rupees($0) } ?? ""))
        }
    }

    private var itemsWords: String? {
        guard !card.request.items.isEmpty else { return nil }
        return card.request.items.prefix(12).map { item in
            "\(item.quantity) × \(item.name)" + (item.price.map { " · " + ShoppingCheckoutCard.rupees($0) } ?? "")
        }.joined(separator: "\n") + (card.request.items.count > 12 ? "\n…and \(card.request.items.count - 12) more" : "")
    }

    private func readyQuestion(_ amount: Double?) -> String {
        if let amount = amount ?? card.request.total { return "Order from \(storeName) for \(ShoppingCheckoutCard.rupees(amount))?" }
        return "Order from \(storeName)?"
    }

    private func placeTitle(_ amount: Double?) -> String {
        if let amount { return "Place order · pay \(ShoppingCheckoutCard.rupees(amount)) by UPI" }
        return "Place order · pay by UPI"
    }

    private var footWords: String {
        let only = "Only your press places the order. You pay from your phone's UPI app; Vello never sees your PIN."
        return card.fromOwner ? only : "Suggested on a turn you didn't start. " + only
    }

    /// The bot's total and the store's bill disagree: the card says so, and the store's is the one used.
    private func totalsDiffer(storeAmount: Double?) -> String? {
        guard let storeAmount, let botTotal = card.request.total, abs(storeAmount - botTotal) >= 1 else { return nil }
        return "\(bot?.name ?? "The bot") said \(ShoppingCheckoutCard.rupees(botTotal)); \(storeName)'s bill is \(ShoppingCheckoutCard.rupees(storeAmount))."
    }

    private func payQuestion(_ order: ShoppingPlacedOrder) -> String {
        if let amount = order.amount ?? card.request.total { return "Scan to pay \(ShoppingCheckoutCard.rupees(amount))" }
        return "Scan to pay"
    }
}

/// The QR, who it pays and how much (read from the store's own link), and the store's payment page as a second way.
private struct UPIPaymentPanel: View {
    let order: ShoppingPlacedOrder

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if let link = order.upiLink, let image = ShoppingCheckouts.qrImage(for: link) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 176, height: 176)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white))
                    .accessibilityLabel("UPI payment QR code")
            }
            VStack(alignment: .leading, spacing: 6) {
                if let link = order.upiLink.flatMap(UPIPaymentLink.parse) {
                    Text("Pays " + (link.payeeName ?? link.payee)).font(.system(size: 13, weight: .semibold)).foregroundColor(DS.Colors.textPrimary)
                    Text(link.payee).font(.system(size: 12, design: .monospaced)).foregroundColor(DS.Colors.textTertiary).textSelection(.enabled)
                    if let amount = link.amount { Text(ShoppingCheckoutCard.rupees(amount)).font(.system(size: 22, weight: .semibold)).foregroundColor(DS.Colors.textPrimary) }
                }
                Text("Open any UPI app on your phone (GPay, PhonePe, Paytm, BHIM…), scan, and pay there.")
                    .font(.system(size: 12)).foregroundColor(DS.Colors.textSecondary).fixedSize(horizontal: false, vertical: true)
                if let page = order.paymentPageURL.flatMap(URL.init(string:)) {
                    Button("Open the payment page") { TheoOpen.url(page) }
                        .buttonStyle(.theo(.ghost, .small)).pointerCursor()
                        .help("Swiggy's own payment page, for paying another way.")
                }
                if let orderID = order.orderID {
                    Text("Order " + orderID).font(.system(size: 11, design: .monospaced)).foregroundColor(DS.Colors.textTertiary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
