//
//  CodingThreadStream.swift
//  ClickyCore
//
//  A call speaks Vello's answer as it streams in: a [THREAD: …] line must never be spoken, wherever the chunks split it.
//

import Foundation

public struct CodingThreadStream: Sendable {
    private var held = ""
    private static let head = Array("[THREAD:")
    private static let maximumHeld = 2_400

    public init() {}

    /// What can be spoken now, and any whole [THREAD:] lines that closed.
    public mutating func feed(_ delta: String) -> (speech: String, orders: [CodingThreadOrder]) {
        held += delta
        return drain(isFinal: false)
    }

    /// The end of the answer: what's left is spoken unless it's an unfinished tag, which is dropped.
    public mutating func finish() -> (speech: String, orders: [CodingThreadOrder]) { drain(isFinal: true) }

    private mutating func drain(isFinal: Bool) -> (speech: String, orders: [CodingThreadOrder]) {
        var speech = ""
        var orders: [CodingThreadOrder] = []
        while !held.isEmpty {
            guard let open = held.firstIndex(of: "[") else {
                speech += held
                held = ""
                break
            }
            speech += held[..<open]
            held = String(held[open...])
            switch Self.shape(held) {
            case .notATag:
                speech += "["
                held.removeFirst()
            case .maybe:
                if isFinal { held = "" }
                return (speech, orders)
            case .tag:
                if let end = CodingThreadTag.closingBracket(in: held, from: held.index(after: held.startIndex)) {
                    let whole = String(held[...end])
                    if let order = CodingThreadTag.extract(from: whole).order { orders.append(order) }
                    held = String(held[held.index(after: end)...])
                } else {
                    if isFinal || held.count > Self.maximumHeld { held = "" }
                    return (speech, orders)
                }
            }
        }
        return (speech, orders)
    }

    private enum Shape { case notATag, maybe, tag }

    /// "[THREAD:" (any case, spaces allowed after "[" and before ":"), a start of it, or something else.
    private static func shape(_ text: String) -> Shape {
        var letters: [Character] = []
        for character in text.dropFirst() {
            if character == " " && (letters.isEmpty || letters.count == 6) { continue }
            letters.append(Character(character.uppercased()))
            if letters.count == head.count - 1 { break }
        }
        let wanted = Array(head.dropFirst())
        for (index, letter) in letters.enumerated() where wanted[index] != letter { return .notATag }
        return letters.count == wanted.count ? .tag : .maybe
    }
}
