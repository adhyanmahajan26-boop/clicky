import Foundation
import Testing
@testable import ClickyCore

/// Where someone lands when they turn on Accessibility mode without having chosen anything: Sign to text, sending to
/// Vello on a call when Pointer Assistant is on. A saved choice always wins.
struct HandSignStartingChoicesTests {
    // MARK: Mode

    @Test func nobodyWhoNeverChoseStartsInAFixedShapeMode() {
        #expect(HandSignMode.startingMode(savedRawValue: nil) == .signs)
    }

    @Test func aSavedModeAlwaysWins() {
        for mode in HandSignMode.allCases {
            #expect(HandSignMode.startingMode(savedRawValue: mode.rawValue) == mode)
        }
        // Hand shortcuts chosen on purpose (saved as "control" before it had that name) stays chosen.
        #expect(HandSignMode.startingMode(savedRawValue: "control") == .control)
    }

    @Test func anUnknownSavedModeCountsAsNoChoice() {
        #expect(HandSignMode.startingMode(savedRawValue: "") == .signs)
        #expect(HandSignMode.startingMode(savedRawValue: "Control") == .signs)
        #expect(HandSignMode.startingMode(savedRawValue: "somethingNewer") == .signs)
    }

    // MARK: Sign to text's destination

    @Test func signToTextSendsToVelloOnACallWhenPointerAssistantIsOn() {
        #expect(SpelledTextDestination.signsStartingDestination(savedRawValue: nil, pointerAssistantIsOn: true) == .pointerAssistant)
        #expect(SpelledTextDestination.pointerAssistant.displayName == "Vello on a call (uses your screen)")
    }

    @Test func signToTextSendsToVellosChatWhenPointerAssistantIsOff() {
        #expect(SpelledTextDestination.signsStartingDestination(savedRawValue: nil, pointerAssistantIsOn: false) == .vello)
    }

    @Test func aSavedSignToTextDestinationAlwaysWins() {
        for destination in SpelledTextDestination.allCases {
            #expect(SpelledTextDestination.signsStartingDestination(savedRawValue: destination.rawValue, pointerAssistantIsOn: true) == destination)
            #expect(SpelledTextDestination.signsStartingDestination(savedRawValue: destination.rawValue, pointerAssistantIsOn: false) == destination)
        }
    }

    @Test func anUnknownSavedDestinationCountsAsNoChoice() {
        #expect(SpelledTextDestination.signsStartingDestination(savedRawValue: "nowhere", pointerAssistantIsOn: true) == .pointerAssistant)
        #expect(SpelledTextDestination.signsStartingDestination(savedRawValue: "", pointerAssistantIsOn: false) == .vello)
    }
}
