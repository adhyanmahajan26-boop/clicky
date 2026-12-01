import Foundation
import Testing
@testable import ClickyCore

/// The mode names say plainly which mode is the sign reader and which are a few fixed hand shapes, so nobody turns on
/// Speak for me or Hand shortcuts thinking Vello will read their signing.
struct HandSignModeNamesTests {
    @Test func modeNamesSayWhichIsTheSignReader() {
        #expect(HandSignMode.signs.displayName == "Sign to text")
        #expect(HandSignMode.spell.displayName == "Spell to text")
        #expect(HandSignMode.speakForMe.displayName == "Speak for me")
        #expect(HandSignMode.control.displayName == "Hand shortcuts")
        #expect(HandSignMode.control.shortName == "Shortcuts")
        #expect(HandSignMode.signs.detail.contains("reads your signs"))
        // The two fixed-shape modes say so, and Speak for me says it isn't the sign reader.
        #expect(HandSignMode.speakForMe.detail.contains("fixed hand shapes"))
        #expect(HandSignMode.speakForMe.detail.contains("Not a sign reader"))
        #expect(HandSignMode.control.detail.contains("fixed hand shapes"))
    }

    @Test func everyModeHasANameAShortNameAndOneLine() {
        for mode in HandSignMode.allCases {
            #expect(!mode.displayName.isEmpty && !mode.shortName.isEmpty && !mode.detail.isEmpty)
            #expect(!mode.detail.contains("\n"))
            // Words a person sees say Vello or Pointer Assistant, never the old names.
            #expect(!mode.displayName.contains("Theo") && !mode.detail.contains("Theo") && !mode.detail.contains("Clicky"))
        }
    }
}
