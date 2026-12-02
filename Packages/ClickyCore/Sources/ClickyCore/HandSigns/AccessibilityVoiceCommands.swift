//
//  AccessibilityVoiceCommands.swift
//  ClickyCore
//
//  Saying it instead of clicking it, for someone who can't use their hands: "start sign to text", "turn on spell to
//  text", "switch to speak for me", "stop hand signs". Matched on the whole thing said (after filler words like "hey",
//  "please"), like HandsFreeVoiceCommand, so a question that merely mentions sign language still goes to Pointer
//  Assistant. A command always needs its verb ("start", "turn on", "switch to", "stop"...), so a mode's name said on
//  its own is never taken as one. Pure Foundation.
//

import Foundation

public enum AccessibilityVoiceCommand: Equatable, Sendable {
    /// Turn Accessibility mode on in this mode (nil keeps the mode already chosen).
    case turnOn(mode: HandSignMode?)
    /// Turn Accessibility mode off: the camera and the hand sign panel go.
    case turnOff

    /// The words for each mode, as people say them.
    static let modeWords: [(words: [String], mode: HandSignMode?)] = [
        (["sign to text", "sign language", "sign reading", "signs to text", "sign reader"], .signs),
        (["spell to text", "finger spelling", "fingerspelling", "spelling to text"], .spell),
        (["speak for me"], .speakForMe),
        (["hand shortcuts", "hand shortcut"], .control),
        (["accessibility mode", "accessibility", "hand signs", "hand sign", "the camera for signs"], nil)
    ]

    static let turnOnVerbs = ["start", "turn on", "switch on", "begin", "use", "switch to", "change to"]
    static let turnOnEndings = ["on"]
    static let turnOffVerbs = ["stop", "turn off", "switch off", "close", "end", "exit", "quit"]
    static let turnOffEndings = ["off"]

    static let fillerWords: Set<String> = [
        "hey", "vello", "clicky", "pointer", "assistant", "okay", "ok", "please", "now", "um", "uh", "so", "alright",
        "can", "you", "could", "would", "the", "mode"
    ]

    public static func parse(_ utterance: String) -> AccessibilityVoiceCommand? {
        let normalizedUtterance = normalized(utterance)
        guard !normalizedUtterance.isEmpty else { return nil }
        for (wordsForMode, mode) in modeWords {
            for modeName in wordsForMode.map(normalized) where !modeName.isEmpty {
                if matches(normalizedUtterance, modeName: modeName, verbs: turnOnVerbs, endings: turnOnEndings) {
                    return .turnOn(mode: mode)
                }
                if matches(normalizedUtterance, modeName: modeName, verbs: turnOffVerbs, endings: turnOffEndings) {
                    // "stop sign to text" ends Accessibility mode altogether: the camera is the thing to stop.
                    return .turnOff
                }
            }
        }
        return nil
    }

    /// "<verb> <mode>" or "<mode> <ending>", nothing else.
    private static func matches(_ utterance: String, modeName: String, verbs: [String], endings: [String]) -> Bool {
        verbs.contains { utterance == "\($0) \(modeName)" } || endings.contains { utterance == "\(modeName) \($0)" }
    }

    /// Lower case, letters and digits only, filler words out. "Hey Vello, please turn on Sign-to-Text!" becomes
    /// "turn on sign to text".
    static func normalized(_ text: String) -> String {
        let lettersAndSpaces = String(text.lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
            .unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
        return lettersAndSpaces.split(separator: " ").map(String.init)
            .filter { !fillerWords.contains($0) }
            .joined(separator: " ")
    }
}
