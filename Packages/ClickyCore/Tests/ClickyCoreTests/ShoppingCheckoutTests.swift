import Foundation
import Testing
@testable import ClickyCore

struct ShoppingCheckoutTests {
    private func json(_ text: String) -> Any { try! JSONSerialization.jsonObject(with: Data(text.utf8)) }

    @Test func aCheckoutBlockComesOutOfTheWordsAndNamesTheStore() {
        let reply = """
        Your cart is ready: milk ×2 and bread, ₹186 to Home.
        ```checkout
        {"store": "swiggy-instamart", "addressId": "addr-home-1", "address": "Home, 12th Main, Indiranagar",
         "items": [{"name": "Amul Taaza Toned Milk 1 L", "quantity": 2, "price": 68}, {"name": "Bread", "quantity": 1, "price": "₹50"}],
         "total": 186}
        ```
        """
        let taken = ShoppingCheckout.extract(from: reply)
        #expect(taken.text == "Your cart is ready: milk ×2 and bread, ₹186 to Home.")
        let request = try! #require(taken.request)
        #expect(request.shoppingStore == .swiggyInstamart)
        #expect(request.addressID == "addr-home-1")
        #expect(request.items.count == 2)
        #expect(request.items[0].quantity == 2)
        #expect(request.items[1].price == 50)
        #expect(request.total == 186)
        #expect(request.note == nil)
    }

    @Test func aBlockForAStoreVelloCantOrderFromIsTakenOutAndNotOffered() {
        let taken = ShoppingCheckout.extract(from: "Done.\n```checkout\n{\"store\": \"blinkit\", \"addressId\": \"x\"}\n```")
        #expect(taken.text == "Done.")
        #expect(taken.request == nil)
        #expect(ShoppingCheckout.extract(from: "```checkout\n{\"store\": \"swiggy-food\"}\n```").request == nil, "an address is needed")
        #expect(ShoppingCheckout.extract(from: "```checkoutish\n{}\n```").text == "```checkoutish\n{}\n```")
        // Never closed: still taken out of the words.
        #expect(ShoppingCheckout.extract(from: "Here.\n```checkout\n{\"store\": ").text == "Here.")
    }

    @Test func storesAreFoundByIdNameOrPlainWords() {
        #expect(ShoppingStore.named("swiggy-food") == .swiggyFood)
        #expect(ShoppingStore.named("Swiggy Instamart") == .swiggyInstamart)
        #expect(ShoppingStore.named("instamart") == .swiggyInstamart)
        #expect(ShoppingStore.named("Swiggy") == .swiggyFood)
        #expect(ShoppingStore.named("blinkit") == nil)
        #expect(ShoppingStore.swiggyInstamart.spendingTools == ["checkout", "confirm_order"])
        #expect(ShoppingStore.swiggyFood.spendingTools == ["place_food_order", "confirm_order"])
        // The hub counts each of these as spending, so no bot ever runs one.
        for store in ShoppingStore.all {
            for tool in store.spendingTools { #expect(HubToolEffect.spendsMoney(toolName: tool), "\(tool)") }
            #expect(!HubToolEffect.spendsMoney(toolName: store.paymentStatusTool))
            #expect(!HubToolEffect.spendsMoney(toolName: store.cartTool))
        }
    }

    @Test func theOrderIsAlwaysUPIAndAsksForAQROnlyWhenTheCartSaysTo() {
        let request = ShoppingCheckoutRequest(store: "swiggy-food", addressID: "a1", address: "Home", items: [], total: nil, note: "less spicy")
        let plain = ShoppingCheckout.placeOrderArguments(for: request, cartAnswer: json(#"{"data": {"toPay": 300}}"#))
        #expect(plain["paymentMethod"] as? String == "UPI")
        #expect(plain["addressId"] as? String == "a1")
        #expect(plain["generateUPIQR"] == nil)
        #expect(plain["noteToRestaurant"] as? String == "less spicy")
        let withQR = ShoppingCheckout.placeOrderArguments(for: request, cartAnswer: json(#"{"data": {"payment": {"generateUPIQR": true}}}"#))
        #expect(withQR["generateUPIQR"] as? Bool == true)
    }

    @Test func theBillIsReadFromTheStoresOwnAnswer() {
        #expect(ShoppingCheckout.amountToPay(inCartAnswer: json(#"{"items": [{"price": 68}], "itemTotal": 186, "toPay": 211}"#)) == 211)
        #expect(ShoppingCheckout.amountToPay(inCartAnswer: json(#"{"bill": {"grandTotal": "₹1,204.50"}}"#)) == 1204.5)
        #expect(ShoppingCheckout.amountToPay(inCartAnswer: json(#"{"ok": true}"#)) == nil)
    }

    @Test func aUPICheckoutIsReadAsWaitingForPayment() {
        let result = json("""
        {"content": [{"type": "text", "text": "Order IM-1 is waiting for your UPI payment."}],
         "structuredContent": {"success": true, "data": {"orderId": "IM-1", "transactionId": "T1", "paasId": "P1",
           "upiIntentUrl": "upi://pay?pa=swiggy@hdfcbank&pn=Swiggy&am=211.00&cu=INR&tr=P1", "bridgeUrl": "https://pay.swiggy.com/b/P1",
           "isQrFlow": true, "pollingIntervalInMs": 500, "maxTimeToPollForInMs": 300000, "paymentMethod": "UPI",
           "status": "PENDING_PAYMENT", "cartTotal": 211, "addressId": "a1", "lat": 12.97, "lng": 77.64}}}
        """)
        let payload = try! #require(ShoppingCheckout.payload(ofToolResult: result))
        let order = ShoppingPlacedOrder.read(payload)
        #expect(order.isWaitingForPayment)
        #expect(!order.isPlacedAlready)
        #expect(order.paymentID == "P1")
        #expect(order.amount == 211)
        #expect(order.pollingIntervalSeconds == ShoppingPaymentWatch.shortestInterval, "never quicker than the shortest interval")
        #expect(order.pollForAtMostSeconds == 300)
        let arguments = order.paymentStatusArguments()
        #expect(arguments["paasId"] as? String == "P1")
        #expect(arguments["orderId"] as? String == "IM-1")
        #expect(arguments["lat"] as? Double == 12.97)
        #expect(ShoppingCheckout.text(ofToolResult: result) == "Order IM-1 is waiting for your UPI payment.")
        let instamartConfirm = order.confirmOrderArguments(for: .swiggyInstamart)
        #expect(instamartConfirm["paasId"] as? String == "P1" && instamartConfirm["addressId"] == nil)
        let foodConfirm = order.confirmOrderArguments(for: .swiggyFood)
        #expect(foodConfirm["addressId"] as? String == "a1" && foodConfirm["lng"] as? Double == 77.64 && foodConfirm["paasId"] == nil)
    }

    @Test func aLinkThatIsntUPIOrAPageThatIsntHTTPSIsNotShown() {
        let order = ShoppingPlacedOrder.read(json(#"{"paasId": "P", "upiIntentUrl": "javascript:alert(1)", "bridgeUrl": "http://x.test/b", "status": "PENDING_PAYMENT"}"#) as! [String: Any])
        #expect(order.upiLink == nil)
        #expect(order.paymentPageURL == nil)
        #expect(order.isWaitingForPayment, "still waiting: the store's app can take the payment")
        let cash = ShoppingPlacedOrder.read(json(#"{"orderId": "F-9", "status": "CONFIRMED", "normalizedStatus": "success"}"#) as! [String: Any])
        #expect(cash.isPlacedAlready)
    }

    @Test func theWatchFollowsSwiggysOutcomes() {
        let order = ShoppingPlacedOrder.read(json(#"{"paasId": "P", "status": "PENDING_PAYMENT", "pollingIntervalInMs": 4000, "maxTimeToPollForInMs": 120000}"#) as! [String: Any])
        let pending = ShoppingPaymentState.read(json(#"{"paasId": "P", "status": "pending", "terminal": false, "isTerminalSuccess": false, "isTerminalFailure": false}"#) as! [String: Any])
        #expect(ShoppingPaymentWatch.next(after: pending, secondsWaited: 10, order: order) == .lookAgain(afterSeconds: 4))
        #expect(ShoppingPaymentWatch.next(after: pending, secondsWaited: 121, order: order) == .gaveUp)
        let paid = ShoppingPaymentState.read(json(#"{"status": "success", "terminal": true, "isTerminalSuccess": true, "isTerminalFailure": false}"#) as! [String: Any])
        #expect(ShoppingPaymentWatch.next(after: paid, secondsWaited: 30, order: order) == .confirm)
        let paidAndConfirmed = ShoppingPaymentState.read(json(#"{"status": "success", "terminal": true, "isTerminalSuccess": true, "isTerminalFailure": false, "confirmed": true}"#) as! [String: Any])
        #expect(ShoppingPaymentWatch.next(after: paidAndConfirmed, secondsWaited: 30, order: order) == .placed)
        let changed = ShoppingPaymentState.read(json(#"{"status": "cart_changed", "terminal": true, "isTerminalSuccess": false, "isTerminalFailure": true}"#) as! [String: Any])
        #expect(ShoppingPaymentWatch.next(after: changed, secondsWaited: 30, order: order) == .failed(status: "cart_changed"))
        #expect(ShoppingPaymentWatch.failureWords(status: "cart_changed", store: "Swiggy Instamart").contains("cart changed"))
    }

    @Test func upiLinksShowWhoTheyPayAndHowMuch() {
        let link = try! #require(UPIPaymentLink.parse("upi://pay?pa=swiggy@hdfcbank&pn=Swiggy%20Instamart&am=211.00&cu=INR"))
        #expect(link.payee == "swiggy@hdfcbank")
        #expect(link.payeeName == "Swiggy Instamart")
        #expect(link.amount == 211)
        #expect(UPIPaymentLink.parse("https://pay.example/x") == nil)
        #expect(UPIPaymentLink.parse("upi://pay?pn=Nobody&am=1") == nil, "a payee is needed")
    }

    @Test func theCardRoundTripsAndRupeesReadNaturally() {
        let request = ShoppingCheckoutRequest(store: "swiggy-instamart", addressID: "a1", address: "Home", items: [.init(name: "Milk", quantity: 2, price: 68)], total: 136, note: nil)
        let card = ShoppingCheckoutCard.Card(id: "c1", bot: "theo", request: request, fromOwner: true)
        #expect(ShoppingCheckoutCard.card(from: ShoppingCheckoutCard.card(card)) == card)
        #expect(ShoppingCheckoutCard.card(from: "suggestion|{}") == nil)
        #expect(ShoppingCheckoutCard.rupees(186) == "₹186")
        #expect(ShoppingCheckoutCard.rupees(1204.5) == "₹1204.50")
    }

    @Test func botsAreToldTheyCantOrderOrPayAndHowToHandItOver() {
        let howTo = ShoppingHowTo.text(owner: "Sam", connectedStores: [.swiggyInstamart])
        #expect(howTo.contains("```checkout"))
        #expect(howTo.contains("never place an order or pay"))
        #expect(howTo.contains("UPI PIN"))
        #expect(howTo.contains("Blinkit"))
        #expect(!howTo.contains("Addy"))
        let none = ShoppingHowTo.text(owner: "Sam", connectedStores: [])
        #expect(!none.contains("```checkout"))
    }
}
