import Testing
@testable import ClickyCore

struct SarvamVoiceRecoveryTests {
    @Test func aDroppedConnectionReconnectsOnceThenOnlyThatReplyGoesToTheMacVoice() {
        #expect(SarvamVoiceRecovery.onDrop(reconnectedThisReply: false) == .reconnectAndResend)
        #expect(SarvamVoiceRecovery.onDrop(reconnectedThisReply: true) == .macVoiceForThisReply)
    }

    @Test func theClonedVoiceHandsOverBeforeTheReplyGivesUp() {
        #expect(SarvamVoiceRecovery.cloneSilentSeconds < SarvamVoiceRecovery.firstAudioWaitSeconds)
    }

    @Test func aPersonaVoiceChangeWaitsForTheReplyToFinish() {
        #expect(!SarvamVoiceRecovery.changesVoiceNow(replyIsGoing: true))
        #expect(SarvamVoiceRecovery.changesVoiceNow(replyIsGoing: false))
    }
}
