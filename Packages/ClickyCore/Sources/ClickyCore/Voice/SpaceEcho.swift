//
//  SpaceEcho.swift
//  ClickyCore
//
//  The bot's own voice coming back through the Space (30 Nov): the bot's browser hears the Space, and the bot's voice
//  returns in it a few hundred milliseconds later (someone's phone playing it, X's own audio). The talk-over rule took it
//  for someone else and stopped the bot about 2 s into nearly every reply ("breaking" with nobody talking).
//  This tells the bot's echo from another voice by loudness shape: the Space's audio over the last moment rises and
//  falls with what the bot played a little earlier. Someone else talking, alone or over the echo, breaks that.
//

import Foundation

public struct SpaceEchoDetector: Sendable {
    /// One loudness value per 50 ms slot of the bot's played voice, by when it plays.
    private var played: [Int: Double] = [:]
    /// The Space's audio heard, one value per 50 ms slot.
    private var heard: [Int: Double] = [:]
    public static let slotSeconds = 0.05
    /// How far back the bot's voice may come back (the Space's delay).
    public static let longestDelaySeconds = 1.0
    /// How much of the Space's audio is compared.
    public static let windowSeconds = 1.5
    /// How alike the shapes must be to call it the echo.
    public static let echoCorrelation = 0.6
    /// Below this the voice counts as silent.
    static let voicedDecibels = -50.0

    public init() {}

    static func slot(_ seconds: Double) -> Int { Int((seconds / slotSeconds).rounded(.down)) }

    /// The bot's voice: levels per 50 ms from `start` (when it plays, in seconds on the same clock as `heard`).
    public mutating func played(levels: [Double], startingAt start: Double) {
        let first = Self.slot(start)
        for (index, level) in levels.enumerated() { played[first + index] = max(played[first + index] ?? -100, level) }
        trim(before: start - 10)
    }

    /// The voice was stopped: nothing it had queued after `time` plays.
    public mutating func stopped(at time: Double) {
        let cut = Self.slot(time)
        played = played.filter { $0.key <= cut }
    }

    public mutating func heard(level: Double, at time: Double) {
        heard[Self.slot(time)] = level
        trim(before: time - 10)
    }

    private mutating func trim(before time: Double) {
        let cut = Self.slot(time)
        if played.count > 400 { played = played.filter { $0.key >= cut } }
        if heard.count > 400 { heard = heard.filter { $0.key >= cut } }
    }

    /// Whether the Space's audio just now is the bot's own voice coming back.
    public func isEcho(at time: Double) -> Bool {
        let end = Self.slot(time)
        let count = Int(Self.windowSeconds / Self.slotSeconds)
        let heardWindow = (0..<count).map { heard[end - count + 1 + $0] ?? -100 }
        guard heardWindow.contains(where: { $0 > Self.voicedDecibels }) else { return false }
        let lags = Int(Self.longestDelaySeconds / Self.slotSeconds)
        var best = -1.0
        for lag in 0...lags {
            let playedWindow = (0..<count).map { played[end - count + 1 + $0 - lag] ?? -100 }
            // The bot must have been talking in that stretch for its echo to be in it.
            guard playedWindow.filter({ $0 > Self.voicedDecibels }).count >= count / 3 else { continue }
            best = max(best, Self.correlation(heardWindow, playedWindow))
        }
        return best >= Self.echoCorrelation
    }

    /// The talk-over count for one more 50 ms block: grows while the bot talks and someone else is speaking, and goes
    /// back to zero when the Space is quiet, the bot isn't talking, or what's heard is the bot's own echo. Held still on
    /// echo, the odd block between echoes added up over a long reply and stopped it (offline test, 1 Dec).
    public static func talkOverSeconds(after previous: Double, botIsTalking: Bool, someoneIsSpeaking: Bool, isEcho: Bool) -> Double {
        guard botIsTalking, someoneIsSpeaking, !isEcho else { return 0 }
        return previous + slotSeconds
    }

    static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let n = Double(a.count)
        guard n > 2 else { return 0 }
        let ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
        var num = 0.0, da = 0.0, db = 0.0
        for i in 0..<a.count {
            let x = a[i] - ma, y = b[i] - mb
            num += x * y; da += x * x; db += y * y
        }
        guard da > 0, db > 0 else { return 0 }
        return num / (da * db).squareRoot()
    }
}
