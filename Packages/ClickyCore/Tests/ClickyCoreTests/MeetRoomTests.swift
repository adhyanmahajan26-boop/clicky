import Foundation
import Testing
@testable import ClickyCore

struct MeetRoomTests {
    // MARK: Links

    @Test func readsMeetLinksAndCodes() {
        #expect(MeetLink.url(from: "meet.google.com/abc-defg-hij")?.absoluteString == "https://meet.google.com/abc-defg-hij")
        #expect(MeetLink.url(from: " https://meet.google.com/abc-defg-hij?authuser=1 ") != nil)
        #expect(MeetLink.url(from: "ABC-DEFG-HIJ")?.absoluteString == "https://meet.google.com/abc-defg-hij")
        #expect(MeetLink.url(from: "https://zoom.us/j/123") == nil)
        #expect(MeetLink.url(from: "https://meet.google.com/") == nil)
        #expect(MeetLink.firstURL(in: "join my meet at meet.google.com/abc-defg-hij, thanks")?.absoluteString == "https://meet.google.com/abc-defg-hij")
        #expect(MeetLink.code(of: URL(string: "https://meet.google.com/abc-defg-hij")!) == "abc-defg-hij")
    }

    @Test func joinsOnlyWhenAsked() {
        #expect(MeetJoinIntent.link(inOwnerWords: "join this meet meet.google.com/abc-defg-hij")?.absoluteString == "https://meet.google.com/abc-defg-hij")
        #expect(MeetJoinIntent.link(inOwnerWords: "Vello, hop into abc-defg-hij with me") != nil)
        #expect(MeetJoinIntent.link(inOwnerWords: "what's meet.google.com/abc-defg-hij about?") == nil)
        #expect(MeetJoinIntent.link(inOwnerWords: "join the standup later") == nil)
    }

    // MARK: The page

    private func button(_ label: String) -> MeetAXNode { MeetAXNode(role: "AXButton", description: label) }
    private func text(_ words: String) -> MeetAXNode { MeetAXNode(role: "AXStaticText", value: words) }

    @Test func tellsTheStatesApart() {
        let ready = MeetAXNode(role: "AXWebArea", children: [text("Ready to join?"), button("Turn off camera (⌘ + e)"), button("Join now")])
        #expect(MeetPage.state(of: ready) == .readyToJoin)
        #expect(MeetPage.joinButton(in: ready) == [2])
        #expect(MeetPage.cameraOffButton(in: ready) == [1])

        let asking = MeetAXNode(role: "AXWebArea", children: [text("Asking to be let in…"), button("Cancel")])
        #expect(MeetPage.state(of: asking) == .waitingToBeLetIn)

        let inCall = MeetAXNode(role: "AXWebArea", children: [
            MeetAXNode(role: "AXGroup", children: [button("Turn on captions (c)"), button("Leave call")]),
        ])
        #expect(MeetPage.state(of: inCall) == .inCall)
        #expect(MeetPage.captionsOnButton(in: inCall) == [0, 0])
        #expect(!MeetPage.captionsAreOn(in: inCall))

        let left = MeetAXNode(role: "AXWebArea", children: [text("You left the meeting"), button("Rejoin"), button("Return to home screen")])
        #expect(MeetPage.state(of: left) == .ended)

        let signIn = MeetAXNode(role: "AXWebArea", children: [text("Meeting"), button("Sign in")])
        #expect(MeetPage.state(of: signIn) == .signInNeeded)
        #expect(MeetPage.state(of: nil) == .notFound)
    }

    @Test func readsCaptionsWithNames() {
        let captions = MeetAXNode(role: "AXGroup", subrole: "AXLandmarkRegion", description: "Captions", children: [
            MeetAXNode(role: "AXGroup", children: [MeetAXNode(role: "AXImage", description: "Riya Shah"), text("Riya Shah"), text("Can we ship on Friday?")]),
            MeetAXNode(role: "AXGroup", children: [text("Addy"), text("Yes, if the tests pass."), text("Vello will check.")]),
        ])
        let page = MeetAXNode(role: "AXWebArea", children: [button("Leave call"), captions])
        let blocks = MeetPage.captions(in: page, knownNames: ["Riya Shah", "Addy"])
        #expect(blocks == [MeetCaptionBlock(speaker: "Riya Shah", text: "Can we ship on Friday?"),
                           MeetCaptionBlock(speaker: "Addy", text: "Yes, if the tests pass. Vello will check.")])
        // Without the people list, names are told by how they look.
        let guessed = MeetPage.captions(in: page)
        #expect(guessed.first?.speaker == "Riya Shah")
        #expect(guessed.last?.speaker == "Addy")
    }

    @Test func readsThePeopleList() {
        let list = MeetAXNode(role: "AXList", description: "Participants", children: [
            MeetAXNode(role: "AXGroup", children: [text("Addy Mahajan (You)")]),
            MeetAXNode(role: "AXGroup", children: [text("Riya Shah"), text("Meeting host")]),
            MeetAXNode(role: "AXGroup", children: [text("Vello Bot")]),
            MeetAXNode(role: "AXGroup", children: [text("Sam")]),
        ])
        let page = MeetAXNode(role: "AXWebArea", children: [list])
        #expect(MeetPage.participants(in: page, selfName: "Vello Bot") == ["Riya Shah", "Sam"])
    }

    @Test func namesTheOwnerAndVello() {
        #expect(MeetNames.isOwner("Addy Mahajan", ownerNames: ["Addy"]))
        #expect(MeetNames.isOwner("addy", ownerNames: ["Addy Mahajan"]))
        #expect(!MeetNames.isOwner("Riya Shah", ownerNames: ["Addy"]))
        #expect(!MeetNames.isOwner("You", ownerNames: ["You"]))
        #expect(MeetNames.isVello("You", selfName: "Vello Bot"))
        #expect(MeetNames.isVello("vello bot", selfName: "Vello Bot"))
    }

    // MARK: Transcript

    @Test func captionsBecomeATranscript() {
        var transcript = MeetCaptionTranscript()
        let start = Date(timeIntervalSince1970: 1_000)
        transcript.ingest([MeetCaptionBlock(speaker: "Riya", text: "Can we")], at: start)
        transcript.ingest([MeetCaptionBlock(speaker: "Riya", text: "Can we ship on Friday?")], at: start.addingTimeInterval(1))
        // Meet rewrote the first word.
        transcript.ingest([MeetCaptionBlock(speaker: "Riya", text: "Could we ship on Friday?")], at: start.addingTimeInterval(2))
        let finished = transcript.ingest([MeetCaptionBlock(speaker: "Riya", text: "Could we ship on Friday?"),
                                          MeetCaptionBlock(speaker: "Addy", text: "Yes.")], at: start.addingTimeInterval(3))
        #expect(finished.isEmpty)
        #expect(transcript.entries.count == 2)
        // Riya's block leaves the screen: her line is final.
        let afterScroll = transcript.ingest([MeetCaptionBlock(speaker: "Addy", text: "Yes, if the tests pass.")], at: start.addingTimeInterval(4))
        #expect(afterScroll.map(\.text) == ["Could we ship on Friday?"])
        // Addy's settles after a few quiet seconds.
        let settled = transcript.ingest([MeetCaptionBlock(speaker: "Addy", text: "Yes, if the tests pass.")], at: start.addingTimeInterval(9))
        #expect(settled.map(\.speaker) == ["Addy"])
        #expect(transcript.lines() == ["Riya: Could we ship on Friday?", "Addy: Yes, if the tests pass."])
        // The same block still on screen after it's final adds nothing.
        transcript.ingest([MeetCaptionBlock(speaker: "Addy", text: "Yes, if the tests pass.")], at: start.addingTimeInterval(10))
        #expect(transcript.entries.count == 2)
    }

    @Test func aLongLineWhoseStartScrolledAwayKeepsItsWords() {
        let merged = MeetCaptionTranscript.merged("we should move the launch to next week because the build", with: "because the build is not ready yet")
        #expect(merged == "we should move the launch to next week because the build is not ready yet")
    }

    @Test func namesWhatTheEarsHeard() {
        let now = Date(timeIntervalSince1970: 2_000)
        let entries = [
            MeetTranscriptEntry(speaker: "Riya", text: "Can we ship on Friday?", startedAt: now, lastChangedAt: now.addingTimeInterval(-3)),
            MeetTranscriptEntry(speaker: "Addy", text: "Vello what do you think about the release", startedAt: now, lastChangedAt: now.addingTimeInterval(-1)),
            MeetTranscriptEntry(speaker: "You", text: "I think Friday works", startedAt: now, lastChangedAt: now),
        ]
        #expect(MeetSpeakerMatch.speaker(for: "vello what do you think about the release", entries: entries, selfName: "Vello", now: now) == "Addy")
        #expect(MeetSpeakerMatch.speaker(for: "can we ship friday", entries: entries, selfName: "Vello", now: now) == "Riya")
        #expect(MeetSpeakerMatch.speaker(for: "i think friday works", entries: Array(entries.suffix(1)), selfName: "Vello", now: now) == nil)
    }

    // MARK: Commands, prompt, notes

    @Test func readsMeetCommands() {
        #expect(MeetCommand.parse("share whiteboard") == .shareWhiteboard)
        #expect(MeetCommand.parse("share screen") == .shareScreen)
        #expect(MeetCommand.parse("stop sharing") == .stopSharing)
        #expect(MeetCommand.parse("notes") == .notesMode)
        #expect(MeetCommand.parse("talk") == .participateMode)
        #expect(MeetCommand.parse("leave") == .leave)
        #expect(MeetCommand.parse("send it") == nil)
    }

    @Test func theMessageNamesPeopleAndTheOwner() {
        let lines = [CallGroupMode.HeardLine(isOwner: false, text: "Can we ship?", speaker: "Riya"),
                     CallGroupMode.HeardLine(isOwner: true, text: "Vello, check the sessions.", speaker: "Addy")]
        let message = MeetPrompt.message(lines: lines, owner: "Addy", participants: ["Riya", "Addy"], isAddressed: true, passesInARow: 0)
        #expect(message.contains("Riya: Can we ship?"))
        #expect(message.contains("Addy: Vello, check the sessions."))
        #expect(message.contains("In the call: Riya, Addy"))
        #expect(MeetPrompt.hasTheOwner(lines))
        #expect(!MeetPrompt.hasTheOwner(Array(lines.prefix(1))))
        let section = MeetPrompt.section(owner: "Addy", botName: "Vello", selfName: "Vello Bot", mode: .notes)
        #expect(section.contains("Only Addy gives you work"))
        #expect(section.contains("[MEET: share whiteboard]"))
        #expect(section.contains("only taking notes"))
    }

    @Test func notesHaveEverySection() {
        let date = Date(timeIntervalSince1970: 1_796_371_200)
        let prompt = MeetNotes.summaryPrompt(transcriptLines: ["Riya: ship Friday?", "Addy: yes"], participants: ["Riya"], owner: "Addy", botName: "Vello")
        for heading in ["## Summary", "## Who said what", "## Decisions", "## The plan"] { #expect(prompt.contains(heading)) }
        let file = MeetNotes.markdown(title: "Meet abc", date: date, participants: ["Riya"], summary: nil, transcriptLines: ["Riya: ship Friday?"])
        #expect(file.contains("# Meet abc"))
        #expect(file.contains("No summary"))
        #expect(file.contains("- Riya: ship Friday?"))
        #expect(MeetNotes.fileName(code: "abc-defg-hij", date: date).hasPrefix("Meet abc-defg-hij "))
    }

    @Test func checklistSaysWhatsMissing() {
        let items = MeetChecklist.items(browserName: "Brave", browserInstalled: true, virtualMicFound: false, hearingAllowed: nil,
                                        accessibilityAllowed: true, accountName: "")
        #expect(items.filter(\.isDone).count == 2)
        #expect(items.contains { $0.title.contains("BlackHole") && !$0.isDone })
    }

    @Test func theBotsBrowserIsNeverEverydayChrome() {
        #expect(!BotBrowserChoice.isAllowed(bundleID: "com.google.Chrome"))
        #expect(BotBrowserChoice.isAllowed(bundleID: "com.brave.Browser"))
        #expect(BotBrowserChoice.processBelongs(processBundleID: "com.brave.Browser.helper", processPath: nil, browserBundleID: "com.brave.Browser", browserAppPath: nil))
        #expect(VirtualMicChoice.defaultDeviceUID(among: [("a", "MacBook Speakers"), ("b", "BlackHole 2ch")]) == "b")
    }
}
