import Foundation
import Testing
@testable import ClickyCore

struct SpaceEchoTests {
    /// A speech-like loudness shape: syllables of 100–250 ms with short dips, deterministic.
    static func speech(seconds: Double, seed: UInt64) -> [Double] {
        var state = seed
        func next() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 33) / Double(1 << 31) }
        var levels: [Double] = []
        while Double(levels.count) * SpaceEchoDetector.slotSeconds < seconds {
            let syllable = 2 + Int(next() * 3)
            let loud = -30 + next() * 15
            levels += Array(repeating: loud, count: syllable)
            levels += Array(repeating: -60 - next() * 10, count: 1 + Int(next() * 2))
        }
        return Array(levels.prefix(Int(seconds / SpaceEchoDetector.slotSeconds)))
    }

    /// The talk-over rule as the app runs it, per 50 ms of the Space's audio while the bot talks: true when it would stop
    /// the bot, and when. `suppressEcho`: the fix.
    static func firstStop(botVoice: [Double], spaceAudio: [Double], suppressEcho: Bool, yieldSeconds: Double = 2) -> Double? {
        var detector = SpaceEchoDetector()
        detector.played(levels: botVoice, startingAt: 0)
        var gate = VoiceActivityGate(endSeconds: 0.55)
        var talkOver = 0.0
        for (index, level) in spaceAudio.enumerated() {
            let time = Double(index) * SpaceEchoDetector.slotSeconds
            detector.heard(level: level, at: time)
            _ = gate.feed(levelDecibels: level, seconds: SpaceEchoDetector.slotSeconds)
            let botTalking = index < botVoice.count
            talkOver = SpaceEchoDetector.talkOverSeconds(after: talkOver, botIsTalking: botTalking, someoneIsSpeaking: gate.isSpeaking,
                                                         isEcho: suppressEcho && detector.isEcho(at: time))
            if botTalking, SpaceFloor.yields(otherVoiceSeconds: talkOver, after: yieldSeconds) { return time }
        }
        return nil
    }

    static func echo(of voice: [Double], delaySeconds: Double, downDecibels: Double, total: Int) -> [Double] {
        let delay = Int(delaySeconds / SpaceEchoDetector.slotSeconds)
        return (0..<total).map { index in
            let source = index - delay
            return source >= 0 && source < voice.count ? voice[source] - downDecibels : -100
        }
    }

    @Test func theBotsOwnVoiceComingBackStoppedItAboutTwoSecondsInAndNoLongerDoes() {
        let voice = Self.speech(seconds: 8, seed: 7)
        for delay in [0.2, 0.4, 0.6] {
            let space = Self.echo(of: voice, delaySeconds: delay, downDecibels: 12, total: voice.count + 20)
            let before = Self.firstStop(botVoice: voice, spaceAudio: space, suppressEcho: false)
            #expect(before != nil && before! < 3.5, "delay \(delay): stopped at \(String(describing: before))")
            #expect(Self.firstStop(botVoice: voice, spaceAudio: space, suppressEcho: true) == nil, "delay \(delay)")
        }
    }

    @Test func someoneReallyTalkingOverItStillStopsIt() {
        let voice = Self.speech(seconds: 8, seed: 7)
        let other = Self.speech(seconds: 8, seed: 99)
        // Someone else alone.
        #expect(Self.firstStop(botVoice: voice, spaceAudio: other, suppressEcho: true) != nil)
        // Someone else louder over the bot's echo.
        let echo = Self.echo(of: voice, delaySeconds: 0.4, downDecibels: 15, total: voice.count)
        let mixed = zip(other, echo).map { a, b in 10 * log10(pow(10, a / 10) + pow(10, b / 10)) }
        #expect(Self.firstStop(botVoice: voice, spaceAudio: mixed, suppressEcho: true) != nil)
    }

    @Test func silenceAndTheBotQuietAreNeverEcho() {
        var detector = SpaceEchoDetector()
        for index in 0..<40 { detector.heard(level: -100, at: Double(index) * 0.05) }
        #expect(!detector.isEcho(at: 1.95))
        // A voice heard while the bot played nothing.
        let other = Self.speech(seconds: 2, seed: 3)
        var quietBot = SpaceEchoDetector()
        for (index, level) in other.enumerated() { quietBot.heard(level: level, at: Double(index) * 0.05) }
        #expect(!quietBot.isEcho(at: 1.95))
        // Stopped: what it had queued after the stop isn't counted.
        var stopped = SpaceEchoDetector()
        stopped.played(levels: Self.speech(seconds: 4, seed: 7), startingAt: 0)
        stopped.stopped(at: 0.5)
        let late = Self.speech(seconds: 4, seed: 7)
        for index in 40..<80 { stopped.heard(level: late[index], at: Double(index) * 0.05) }
        #expect(!stopped.isEcho(at: 3.95))
    }

    @Test func aMisreadOfItsOwnNameIsStillTheBot() {
        #expect(SpaceSpeakerName.isTheBot("Chotta Tiri", handle: "@KPKPKP9828", botName: "Chotta Tirri"))
        #expect(SpaceSpeakerName.isTheBot("Chota Tirri", handle: "", botName: "Chotta Tirri"))
        #expect(!SpaceSpeakerName.isTheBot("Chotta Bheem", handle: "@KPKPKP9828", botName: "Chotta Tirri"))
        #expect(!SpaceSpeakerName.isTheBot("Priya", handle: "@KPKPKP9828", botName: "Chotta Tirri"))
        #expect(!SpaceSpeakerName.isTheBot("Velo", handle: "", botName: "Vello"))
    }

    @Test func aHeldReplyIsKeptForTheNextSpeakerAndExpires() {
        // Someone else asks next: the held reply stays and goes first.
        #expect(SpaceHeldReply.onNewTurn(heldForSeconds: 2, previousSpeaker: "Priya", newSpeaker: "Rahul", secondsFromReleaseToNewTalk: 1) == .keep)
        // The same person carried on: the new turn has all their words, the old reply goes.
        #expect(SpaceHeldReply.onNewTurn(heldForSeconds: 2, previousSpeaker: "Priya", newSpeaker: "priya", secondsFromReleaseToNewTalk: 9) == .sameSpeakerCarriedOn)
        // Nobody named: talk straight after the release is the same person going on; later, someone new.
        #expect(SpaceHeldReply.onNewTurn(heldForSeconds: 2, previousSpeaker: nil, newSpeaker: nil, secondsFromReleaseToNewTalk: 1.5) == .sameSpeakerCarriedOn)
        #expect(SpaceHeldReply.onNewTurn(heldForSeconds: 2, previousSpeaker: nil, newSpeaker: "Rahul", secondsFromReleaseToNewTalk: 5) == .keep)
        // Stale: dropped whoever talks.
        #expect(SpaceHeldReply.onNewTurn(heldForSeconds: 7.5, previousSpeaker: "Priya", newSpeaker: "Rahul", secondsFromReleaseToNewTalk: 1) == .expired)
    }

    @Test func aReplyWaitingForAGapExpiresAfterSevenSeconds() {
        func decide(_ waiting: Double, speaking: Bool) -> SpaceFloor.StartDecision {
            SpaceFloor.startDecision(someoneIsSpeaking: speaking, quietSeconds: speaking ? 0 : 2, secondsWaiting: waiting, talkMovedOn: false,
                                     requiredQuiet: 1, neverDrops: false, minimumQuiet: 1, dropAfterSeconds: SpaceHeldReply.expireAfterSeconds)
        }
        #expect(decide(3, speaking: true) == .wait)
        #expect(decide(3, speaking: false) == .start)
        #expect(decide(7.2, speaking: true) == .drop)
        // The old rule waited for ever.
        #expect(SpaceFloor.startDecision(someoneIsSpeaking: true, quietSeconds: 0, secondsWaiting: 30, talkMovedOn: false, neverDrops: true) == .wait)
    }
}
