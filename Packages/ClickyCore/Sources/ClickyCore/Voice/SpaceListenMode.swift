//
//  SpaceListenMode.swift
//  ClickyCore
//
//  Listen mode for the bot in an X Space on its own account (2 Dec, the owner asked for it back): it hears everything,
//  says nothing unless it's called by name, and when the mode ends it catches up with all it heard. Switched on and off
//  by its boss in the Space ("Chotta Tirri, sirf suno", "talk normally") or from the dashboard; nobody else switches it.
//

import Foundation

public enum SpaceListenMode {
    public enum Turn: Equatable, Sendable {
        /// Kept for later; nothing goes to the brain.
        case keep
        /// Answered now, with what was kept.
        case answer
    }

    /// The most lines kept while listening: the latest ones, so a long stretch doesn't make one huge turn.
    public static let keptLines = 30

    /// While listening only a turn that calls the bot by name is answered.
    public static func turn(isOn: Bool, isAddressed: Bool) -> Turn {
        !isOn || isAddressed ? .answer : .keep
    }

    /// A switch asked for in the Space: the on/off the words ask for, when the boss says them; nil for anything else or
    /// anyone else.
    public static func switchAsked(_ words: String, fromTheBoss: Bool) -> Bool? {
        guard fromTheBoss, let command = CallListenMode.command(in: words) else { return nil }
        return command == .start
    }

    /// What's kept, with the latest lines added and only the newest `keptLines` left.
    public static func keeping(_ kept: [CallGroupMode.HeardLine], adding new: [CallGroupMode.HeardLine]) -> [CallGroupMode.HeardLine] {
        Array((kept + new).suffix(keptLines))
    }

    /// Said in the Space when the boss switches it.
    public static func acknowledgement(on: Bool, speaksHindi: Bool) -> String {
        switch (on, speaksHindi) {
        case (true, true): return "Theek hai, ab main bas sunta hoon. Naam lo toh bolunga."
        case (true, false): return "Okay, I'll just listen. Call my name when you want me."
        case (false, true): return "Theek hai, main wapas baat karne ke liye taiyaar hoon."
        case (false, false): return "Okay, I'm back to talking."
        }
    }
}
