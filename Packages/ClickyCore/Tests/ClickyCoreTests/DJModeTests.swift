import Foundation
import Testing
@testable import ClickyCore

struct DJIntentParserTests {
    let names = ["Chotta Tirri"]

    @Test func playAndQueueInHinglishAndEnglish() {
        #expect(DJIntentParser.parse("Chotta Tirri, kesariya bajao", botNames: names) == .play("kesariya"))
        #expect(DJIntentParser.parse("Chotta Tirri play Arijit Singh", botNames: names) == .play("arijit singh"))
        #expect(DJIntentParser.parse("Tirri bhai zara tum hi ho laga do", botNames: names) == .play("tum hi ho"))
        #expect(DJIntentParser.parse("Chotta Tirri, Believer queue mein daal", botNames: names) == .queue("believer"))
        #expect(DJIntentParser.parse("Chotta Tirri add to queue Shape of You", botNames: names) == .queue("shape of you"))
    }

    @Test func controls() {
        #expect(DJIntentParser.parse("Chotta Tirri ruko", botNames: names) == .pause)
        #expect(DJIntentParser.parse("Chotta Tirri gaana band karo", botNames: names) == .pause)
        #expect(DJIntentParser.parse("Chotta Tirri agla gaana bajao", botNames: names) == .next)
        #expect(DJIntentParser.parse("Chotta Tirri skip this", botNames: names) == .next)
        #expect(DJIntentParser.parse("Chotta Tirri pichla wala", botNames: names) == .previous)
        #expect(DJIntentParser.parse("Chotta Tirri volume kam karo", botNames: names) == .volumeDown)
        #expect(DJIntentParser.parse("Chotta Tirri volume badhao yaar", botNames: names) == .volumeUp)
        #expect(DJIntentParser.parse("Chotta Tirri kya chal raha hai abhi", botNames: names) == .nowPlaying)
        #expect(DJIntentParser.parse("Chotta Tirri bajao", botNames: names) == .resume)
        #expect(DJIntentParser.parse("Chotta Tirri DJ band", botNames: names) == .stop)
    }

    @Test func ordinaryTalkIsNotACommand() {
        #expect(DJIntentParser.parse("Chotta Tirri, tu kaisa hai bhai?", botNames: names) == nil)
        #expect(DJIntentParser.parse("Chotta Tirri, Modi ke baare mein kya bolega?", botNames: names) == nil)
    }
}

struct DJBrainTagTests {
    @Test func tagsAreReadAndNeverSaid() {
        #expect(DJBrainTag.parse(#"[DJ:play "Kesariya"]"#) == .play("Kesariya"))
        #expect(DJBrainTag.parse("[DJ:next]") == .next)
        #expect(DJBrainTag.parse("[DJ:volumeDown]") == .volumeDown)
        #expect(DJBrainTag.parse("[DJ:dance]") == nil)
        #expect(DJBrainTag.isTag("[DJ:dance]"))
        #expect(!DJBrainTag.isTag("Chal, gaana laga raha hun"))
        #expect(DJCommand(action: "play", query: "") == .resume)
    }
}

struct DJQueueTests {
    @Test func cooldownFullAndOrder() {
        var queue = DJQueue(maxLength: 2, cooldownSeconds: 60)
        let a = DJTrack(uri: "spotify:track:a", title: "A", artist: "x", requestedBy: "Rahul")
        let b = DJTrack(uri: "spotify:track:b", title: "B", artist: "x", requestedBy: "Rahul")
        let c = DJTrack(uri: "spotify:track:c", title: "C", artist: "x", requestedBy: "Priya")
        let d = DJTrack(uri: "spotify:track:d", title: "D", artist: "x", requestedBy: "")
        #expect(queue.add(a, now: 0) == .added(position: 1))
        #expect(queue.add(b, now: 10) == .coolingDown(secondsLeft: 50))
        #expect(queue.add(c, now: 11) == .added(position: 2))
        #expect(queue.add(d, now: 12) == .full)
        queue.move(from: 1, to: 0)
        #expect(queue.items.map(\.title) == ["C", "A"])
        queue.remove(at: 0)
        #expect(queue.popNext()?.title == "A")
        #expect(queue.popNext() == nil)
        #expect(queue.canRequest("rahul", now: 61))
    }
}

struct DJPermissionTests {
    @Test func whoMayAsk() {
        #expect(DJPermission.anyone.allows(speaker: nil, hosts: [], ownerNames: []))
        #expect(DJPermission.hosts.allows(speaker: "Addy", hosts: ["Rahul"], ownerNames: ["Addy"]))
        #expect(DJPermission.hosts.allows(speaker: "Rahul", hosts: ["Rahul"], ownerNames: ["Addy"]))
        #expect(!DJPermission.hosts.allows(speaker: "Priya", hosts: ["Rahul"], ownerNames: ["Addy"]))
        #expect(!DJPermission.owner.allows(speaker: "Rahul", hosts: ["Rahul"], ownerNames: ["Addy"]))
        #expect(!DJPermission.owner.allows(speaker: nil, hosts: [], ownerNames: ["Addy"]))
    }
}

struct DJDuckingAndGuardTests {
    @Test func fadesDownAndUpInThreeHundredMilliseconds() {
        var ducking = DJDucking(duckLevel: 0.2, fadeSeconds: 0.3)
        #expect(abs(ducking.step(botSpeaking: true, seconds: 0.15) - 0.6) < 0.001)
        #expect(abs(ducking.step(botSpeaking: true, seconds: 0.15) - 0.2) < 0.001)
        #expect(abs(ducking.step(botSpeaking: true, seconds: 1) - 0.2) < 0.001)
        #expect(abs(ducking.step(botSpeaking: false, seconds: 0.3) - 1) < 0.001)
    }

    @Test func lyricsAreNotATurn() {
        #expect(DJLyricGuard.ignores(musicPlaying: true, isAddressed: false, talkOverMusic: false))
        #expect(!DJLyricGuard.ignores(musicPlaying: true, isAddressed: true, talkOverMusic: false))
        #expect(!DJLyricGuard.ignores(musicPlaying: false, isAddressed: false, talkOverMusic: false))
        #expect(!DJLyricGuard.ignores(musicPlaying: true, isAddressed: false, talkOverMusic: true))
    }
}
