import Testing
@testable import ClickyCore

struct SpaceListenModeTests {
    @Test func whileListeningOnlyItsNameGetsAnAnswer() {
        #expect(SpaceListenMode.turn(isOn: true, isAddressed: false) == .keep)
        #expect(SpaceListenMode.turn(isOn: true, isAddressed: true) == .answer)
        #expect(SpaceListenMode.turn(isOn: false, isAddressed: false) == .answer)
    }

    @Test func onlyTheBossSwitchesIt() {
        #expect(SpaceListenMode.switchAsked("Chotta Tirri, sirf suno", fromTheBoss: true) == true)
        #expect(SpaceListenMode.switchAsked("listen mode", fromTheBoss: true) == true)
        #expect(SpaceListenMode.switchAsked("talk normally", fromTheBoss: true) == false)
        #expect(SpaceListenMode.switchAsked("sirf suno", fromTheBoss: false) == nil)
        #expect(SpaceListenMode.switchAsked("aaj ka match kaisa tha", fromTheBoss: true) == nil)
    }

    @Test func itKeepsTheLatestLinesForTheCatchUp() {
        let lines = (0..<40).map { CallGroupMode.HeardLine(isOwner: false, text: "line \($0)", speaker: "Rahul") }
        let kept = SpaceListenMode.keeping([], adding: lines)
        #expect(kept.count == SpaceListenMode.keptLines)
        #expect(kept.first?.text == "line 10" && kept.last?.text == "line 39")
        #expect(!SpaceListenMode.acknowledgement(on: true, speaksHindi: true).isEmpty)
    }
}
