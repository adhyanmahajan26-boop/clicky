//
//  SignStandInBrain.swift
//  ClickyCore
//
//  A stand-in for Vello's brain, for tests and the test profile only (`handSigns {action: signsTrial}`): no model,
//  nothing paid, nothing sent anywhere. It turns a signed line's glosses into the step list a real brain would answer
//  with (the same JSON `ActionDSL.parse` reads), so a signed line can be followed from the camera reader to Vello's
//  action steps and their safety tiers in a dry run. Pure Foundation.
//

import Foundation

public struct SignStandInReply: Equatable, Sendable {
    /// What it says back, in short written words.
    public let text: String
    /// The step list, as the JSON a brain sends (`ActionDSL.parse`).
    public let stepsJSON: String
}

public enum SignStandInBrain {
    /// Sign glosses with no meaning for a command ("ME WANT OPEN SAFARI" is "open safari").
    private static let fillerWords: Set<String> = ["me", "i", "my", "want", "please", "you", "can", "now", "the", "a"]

    /// "open safari" opens the app; "search …" or "find …" searches; "send …" or "type …" types it into the field in
    /// front and presses Return (a step that waits for the person); anything else is searched for.
    public static func reply(to signedWords: String) -> SignStandInReply {
        let words = signedWords.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !fillerWords.contains($0) }
        let verb = words.first ?? ""
        let rest = words.dropFirst().joined(separator: " ")
        let step: [String: Any]
        let text: String
        switch verb {
        case "open", "go" where !rest.isEmpty:
            let appName = rest.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
            step = ["do": "open_app", "name": appName]
            text = "Opening \(appName)."
        case "search", "find" where !rest.isEmpty:
            step = ["do": "search", "query": rest]
            text = "Searching for \(rest)."
        case "send", "type" where !rest.isEmpty:
            step = ["do": "type", "text": rest, "enter": true]
            text = "Typing \"\(rest)\" and sending it."
        default:
            let query = words.joined(separator: " ")
            step = ["do": "search", "query": query.isEmpty ? signedWords : query]
            text = "Searching for \(query.isEmpty ? signedWords : query)."
        }
        let plan: [String: Any] = ["goal": signedWords, "steps": [step], "done": true]
        let data = (try? JSONSerialization.data(withJSONObject: plan, options: [.sortedKeys])) ?? Data("{}".utf8)
        return SignStandInReply(text: text, stepsJSON: String(decoding: data, as: UTF8.self))
    }
}
