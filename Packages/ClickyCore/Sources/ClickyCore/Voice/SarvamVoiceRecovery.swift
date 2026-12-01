//
//  SarvamVoiceRecovery.swift
//  ClickyCore
//
//  What the Space's Sarvam voice does when something goes wrong mid-reply (2 Dec). A dropped connection ("Connection
//  reset by peer" right after a persona switch) used to throw Sarvam's voice out for the rest of the call and speak in
//  the Mac's voice; the bot sounded shut down until the next call.
//

import Foundation

public enum SarvamVoiceRecovery {
    public enum OnDrop: Equatable, Sendable {
        /// Open a new connection and say the lines not yet heard again.
        case reconnectAndResend
        /// This reply in the Mac's voice; Sarvam's again from the next one.
        case macVoiceForThisReply
    }

    /// The first drop in a reply reconnects; a second one in the same reply gives that reply to the Mac's voice.
    public static func onDrop(reconnectedThisReply: Bool) -> OnDrop {
        reconnectedThisReply ? .macVoiceForThisReply : .reconnectAndResend
    }

    /// A cloned voice with no sound this long hands the reply to the stock speaker, before the reply's own wait for a
    /// first sound closes it (`firstAudioWaitSeconds`): with the order the other way round the reply was never said.
    public static let cloneSilentSeconds: Double = 3
    public static let firstAudioWaitSeconds: Double = 4

    /// A persona's voice changes only between replies: changed mid-reply, the rest of the reply went to a connection
    /// set up for the other voice.
    public static func changesVoiceNow(replyIsGoing: Bool) -> Bool { !replyIsGoing }
}
