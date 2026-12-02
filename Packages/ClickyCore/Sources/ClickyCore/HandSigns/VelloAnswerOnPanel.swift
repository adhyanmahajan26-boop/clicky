//
//  VelloAnswerOnPanel.swift
//  ClickyCore
//
//  For someone who can't hear: when a signed, spelled line goes to Vello's chat or a call with Vello, Vello's answer
//  is shown on the hand sign panel as words, not only spoken or left in a window they may not be looking at. This
//  makes that one line: control lines Vello writes for itself ("[CLICKY: …]") and markdown marks out, one line, cut
//  at a word. Pure Foundation.
//

import Foundation

public enum VelloAnswerOnPanel {
    /// About what the panel's last line can show; the whole answer stays in the chat or the call window.
    public static let mostCharacters = 220

    /// "Vello: <answer>", or nil when nothing readable is left (an answer still empty, or only control lines).
    public static func line(answerText: String, speakerName: String = "Vello") -> String? {
        let readableLines = answerText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !isControlLine($0) }
        let withoutMarkdownMarks = readableLines.joined(separator: " ")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: #"(^|\s)#{1,6}\s"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(^|\s)[-*•]\s"#, with: " ", options: .regularExpression)
        let words = withoutMarkdownMarks.split(whereSeparator: { $0.isWhitespace })
        guard !words.isEmpty else { return nil }
        return "\(speakerName): \(cutAtAWord(words.joined(separator: " ")))"
    }

    /// "[CLICKY: open Safari]", "[TELL: Vello: …]", "[PASS]": lines Vello writes for the app, never meant to be read.
    static func isControlLine(_ line: String) -> Bool {
        line.range(of: #"^\[[A-Z]+(:.*)?\]$"#, options: .regularExpression) != nil
    }

    static func cutAtAWord(_ text: String) -> String {
        guard text.count > mostCharacters else { return text }
        let firstPart = String(text.prefix(mostCharacters))
        let upToTheLastWord = firstPart.range(of: " ", options: .backwards).map { String(firstPart[..<$0.lowerBound]) } ?? firstPart
        return upToTheLastWord + "…"
    }
}
