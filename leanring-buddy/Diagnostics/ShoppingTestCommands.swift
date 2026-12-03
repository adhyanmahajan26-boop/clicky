//
//  ShoppingTestCommands.swift
//  leanring-buddy
//
//  Test-profile commands (through `uiPixel`) for shopping, so the checkout card can be driven against the stand-in store
//  (crossplatform/tests/swiggy_stub_mcp.py added as the app `swiggy-instamart`) with no model, no Swiggy account and no money:
//  uiPixel {action: "checkout", bot, text, fromOwner?}  a finished reply's text through the real ```checkout parse and card.
//  uiPixel {action: "checkoutPress", bot}               Place order on the newest checkout card, as the owner's press does.
//  uiPixel {action: "checkoutStop", bot}                Stop waiting, or Not now before ordering.
//  uiPixel {action: "checkoutState", bot}               the newest card: its stage, QR link, the store calls made, chat notes.
//  Outside the test profile none of these run.
//

import ClickyCore
import Foundation

@MainActor
enum ShoppingTestCommands {
    static let actions: Set<String> = ["checkout", "checkoutPress", "checkoutStop", "checkoutState"]

    static func run(_ command: [String: Any]) -> Any {
        guard TheoProfile.isTest else { return ["error": "Test profile only."] }
        let store = BotsStore.shared
        guard let value = command["bot"] as? String,
              let bot = store.bot(value) ?? store.bots.first(where: { $0.name.lowercased() == value.lowercased() }) else { return ["error": "No such bot."] }
        let checkouts = ShoppingCheckouts.shared
        switch command["action"] as? String ?? "" {
        case "checkout":
            let taken = ShoppingCheckout.extract(from: command["text"] as? String ?? "")
            guard let request = taken.request else { return ["error": "No checkout block Vello can use.", "said": taken.text] }
            store.postCheckout(request, from: bot, conversationID: bot.id, ownerTurn: command["fromOwner"] as? Bool ?? true, exchangeID: nil)
            guard let card = newestCard(bot.id) else { return ["error": "No card."] }
            checkouts.checkCart(card)
            return ["said": taken.text, "card": card.id]
        case "checkoutPress":
            guard let card = newestCard(bot.id) else { return ["error": "No card."] }
            checkouts.placeOrder(card, bot: bot, conversationID: bot.id)
            return ["pressed": card.id, "stage": words(checkouts.stage(for: card))]
        case "checkoutStop":
            guard let card = newestCard(bot.id) else { return ["error": "No card."] }
            if case .waitingForPayment = checkouts.stage(for: card) { checkouts.stopWaiting(card) } else { checkouts.notNow(card) }
            return ["stage": words(checkouts.stage(for: card))]
        case "checkoutState":
            guard let card = newestCard(bot.id) else { return ["error": "No card."] }
            var state: [String: Any] = ["card": card.id, "stage": words(checkouts.stage(for: card)), "calls": checkouts.log[card.id] ?? [],
                                        "notes": store.conversation(bot.id).messages.suffix(4).map(\.text), "opened": TheoOpen.recorded]
            if case .waitingForPayment(let order) = checkouts.stage(for: card) {
                state["upiLink"] = order.upiLink ?? NSNull()
                state["qrDrawn"] = order.upiLink.flatMap(ShoppingCheckouts.qrImage(for:)) != nil
                state["orderId"] = order.orderID ?? NSNull()
            }
            if case .ready(let amount, _) = checkouts.stage(for: card) { state["amount"] = amount ?? NSNull() }
            return state
        default:
            return ["error": "Unknown shopping action."]
        }
    }

    private static func newestCard(_ botID: String) -> ShoppingCheckoutCard.Card? {
        BotsStore.shared.conversation(botID).messages.reversed().lazy.compactMap { ShoppingCheckoutCard.card(from: $0.card) }.first
    }

    private static func words(_ stage: ShoppingCheckouts.Stage) -> String {
        switch stage {
        case .checkingCart: return "checkingCart"
        case .ready: return "ready"
        case .unavailable(let why): return "unavailable: " + why
        case .placing: return "placing"
        case .waitingForPayment: return "waitingForPayment"
        case .confirming: return "confirming"
        case .placed(let words): return "placed: " + words
        case .failed(let words): return "failed: " + words
        case .closed(let words): return "closed: " + words
        }
    }
}
