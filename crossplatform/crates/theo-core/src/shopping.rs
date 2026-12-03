//! Shopping on Windows and Linux, for now: a bot's ```checkout block (a cart ready to order, the Mac's
//! `ShoppingCheckout.extract`) comes out of the words, and the chat says that placing it with a UPI QR is on the Mac for now.
//! No bot can place an order or pay here either: the hub never lets a bot run a spending tool (`effect_allowed` in hub.rs,
//! the hub's `ToolEffect::Spends`). The checkout card itself is the Mac's (`Shopping/ShoppingCheckoutCard.swift`).

use serde_json::Value;

/// The store's name for a ```checkout block, when it names one Vello orders from.
fn store_name(store: &str) -> Option<&'static str> {
    let lowered = store.trim().to_lowercase();
    if lowered.contains("instamart") {
        Some("Swiggy Instamart")
    } else if lowered.contains("food") || lowered == "swiggy" {
        Some("Swiggy Food")
    } else {
        None
    }
}

/// The reply without its ```checkout block, with one line in its place when the block named a store Vello orders from.
pub fn extract(text: &str) -> (String, bool) {
    let Some(start) = text.find("```checkout") else { return (text.to_string(), false) };
    let after = &text[start + "```checkout".len()..];
    if after.chars().next().map(|c| !c.is_whitespace()).unwrap_or(false) {
        return (text.to_string(), false);
    }
    let (body, rest) = match after.find("```") {
        Some(end) => (&after[..end], &after[end + 3..]),
        None => (after, ""),
    };
    let store = serde_json::from_str::<Value>(body.trim()).ok().and_then(|object| object.get("store").and_then(|v| v.as_str()).and_then(store_name));
    let mut shown = format!("{}{}", &text[..start], rest).trim().to_string();
    if let Some(store) = store {
        shown.push_str(&format!(
            "\n\n_(The {store} cart is ready. Placing it and paying by UPI happens in Vello on a Mac for now, or finish it in the Swiggy app.)_"
        ));
    }
    (shown.trim().to_string(), true)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_checkout_block_comes_out_and_says_where_to_finish() {
        let (shown, found) = extract("Cart ready.\n```checkout\n{\"store\": \"swiggy-instamart\", \"addressId\": \"a\"}\n```");
        assert!(found);
        assert!(shown.starts_with("Cart ready."));
        assert!(!shown.contains("addressId"));
        assert!(shown.contains("Swiggy Instamart cart is ready"));
        let (unclosed, _) = extract("Here.\n```checkout\n{\"store\":");
        assert_eq!(unclosed, "Here.");
        assert_eq!(extract("```checkoutish\n{}\n```").1, false);
    }
}
