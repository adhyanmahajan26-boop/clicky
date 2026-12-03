# Shopping with Vello

Vello shops in your own accounts and you pay from your own phone. It never places an order or pays by itself.

## What works

- **Swiggy Instamart and Swiggy Food**, through Swiggy's official connector. Add them in Connectors and sign in with your
  Swiggy phone number (an OTP in the browser). Then give them to Vello (or any bot) in its settings.
- Ask in words: "get me milk, bread and eggs from Instamart", "order a paneer biryani from somewhere good nearby". The bot
  searches, suggests, fills the cart in your account and shows a **checkout card**.
- The card reads Swiggy's own cart and bill, and shows where it goes. **Place order · pay ₹… by UPI** is the only button that
  orders anything, and only your press does it.
- The order waits for payment. The card shows a **UPI QR** with who it pays and how much: scan it with any UPI app on your
  phone (GPay, PhonePe, Paytm, BHIM) and pay there with your own PIN. "Open the payment page" is Swiggy's own page, as a second way.
- Vello checks the payment every few seconds and says **Order placed** on the card, in the chat and as an alert. If the
  payment fails or no payment comes in 15 minutes, nothing is ordered and the card says so.
- **Blinkit** has no official connector. Ask Vello on a call or in chat with the screen on, and it shops on blinkit.com in your
  own browser (signed in there), and stops at the payment: the Pay button always waits for your yes.
- **Product ideas**: ask for suggestions and bots answer with up to five products, prices and links to the products' own pages.

## What Vello never does

- Place an order or pay without your press of Place order (bots can't run Swiggy's ordering tools at any level).
- Ask for or keep a UPI PIN, UPI id, card number or OTP.
- Cancel an order: Swiggy's customer care does that (080-67466729).

## How it works inside

See CLAUDE.md "Shopping" and crossplatform/docs/CONNECTORS.md "Spending tools". Tests: `swift test --filter Shopping`,
`cargo test -p theo-connectors`, and `Tools/tests/shopping.py --app <Vello.app> --out <folder>` (a stand-in Instamart, no money).
