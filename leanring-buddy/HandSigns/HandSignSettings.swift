//
//  HandSignSettings.swift
//  leanring-buddy
//
//  Settings › Accessibility (Addy's "disability mode": for people who sign, or who can't use their voice or hands
//  the usual way): the Accessibility mode switch (`v5.handSigns.enabled`, as before it moved here from Pointer
//  Assistant's page), what signs do, the camera picture, Spell to text
//  (which alphabet, where the text goes, and teaching it new signs), Sign to text (which sign language,
//  where the line goes, when it sends by itself, and what it can read), and each sign's phrase (what
//  "Speak for me" says), which the owner can rewrite.
//

import ClickyCore
import SwiftUI

/// The Accessibility page. Pointer Assistant's page keeps one line pointing here.
struct AccessibilitySettingsContent: View {
    private var manager: CompanionManager? { CompanionManager.current }

    var body: some View {
        if let manager {
            VStack(alignment: .leading, spacing: 22) {
                HandSignSettingsSection(controller: manager.handSignController)
                TypeToSpeakSettingsSection(controller: manager.handSignController)
            }
        } else {
            Text("Accessibility settings appear once Vello has started.").font(TheoType.body).foregroundColor(DS.Colors.textSecondary)
        }
    }
}

struct HandSignSettingsSection: View {
    @ObservedObject var controller: HandSignController
    @State private var phrases = HandSignController.phrases
    @State private var signToTeach = ""
    @AppStorage(SignGuessAsker.answersWithHeadKey) private var answersWithHead = true
    @AppStorage(SignGuessAsker.brainWordsTheGuessKey) private var brainWordsTheGuess = true

    var body: some View {
        TheoSection(title: "Hand signs", hint: "On this Mac only: the camera picture is read by Apple's hand tracking and never saved or sent. The camera stops while the screen is locked.") {
            SettingRow(title: "Accessibility mode", detail: controller.problem ?? "Reads hand signs on the camera. Opens the camera and a small panel; hold a sign still for about a second.") {
                // Follows the controller, so the panel's close button and "stop hand signs" said aloud show here too.
                Toggle("Accessibility mode", isOn: Binding(get: { controller.isSwitchedOn }, set: { value in
                    controller.setEnabled(value)
                })).toggleStyle(.switch).labelsHidden()
                .pointerCursor()
            }
            RowDivider()
            SettingRow(title: "What signs do", detail: controller.mode.detail) {
                // Four modes with long names: a menu rather than segments.
                Picker("What signs do", selection: $controller.mode) {
                    ForEach(HandSignMode.allCases, id: \.self) { mode in Text(Self.experimentalName(mode.displayName, mode.isExperimental)).tag(mode) }
                }
                .labelsHidden().frame(width: 260)
                .pointerCursor()
            }
            RowDivider()
            SettingRow(title: "Show the camera picture", detail: "Off: the panel only shows the sign it sees.") {
                Toggle("Show the camera picture", isOn: $controller.showsCameraPicture).toggleStyle(.switch).labelsHidden()
                .pointerCursor()
            }
            RowDivider()
            SettingRow(title: "Spell to text: alphabet", detail: controller.alphabet.detail) {
                Picker("Alphabet", selection: $controller.alphabet) {
                    ForEach(FingerspellingAlphabet.allCases, id: \.self) { alphabet in Text(Self.experimentalName(alphabet.displayName, alphabet.isExperimental)).tag(alphabet) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 330)
                .pointerCursor()
            }
            RowDivider()
            SettingRow(title: "Spell to text: send to", detail: controller.destination.detail) {
                Picker("Spell to text: send to", selection: $controller.destination) {
                    ForEach(SpelledTextDestination.allCases, id: \.self) { destination in Text(Self.destinationName(destination)).tag(destination) }
                }
                .labelsHidden().frame(width: 220)
                .pointerCursor()
            }
            RowDivider()
            SettingRow(title: "Sign to text (Experimental): what it reads", detail: Self.signsHonestLine(for: controller.signLanguage)) {
                EmptyView()
            }
            RowDivider()
            SettingRow(title: "Sign to text: sign language", detail: signModelsWords) {
                Picker("Sign language", selection: $controller.signLanguage) {
                    ForEach(SignLanguage.allCases, id: \.self) { language in Text(language.displayName).tag(language) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 240)
                .pointerCursor()
            }
            if SignAskBeforeSending.hasLevels(for: controller.signLanguage) {
                RowDivider()
                SettingRow(title: "Ask before sending", detail: Self.askBeforeSendingDetail(controller.signsAskBeforeSending)) {
                    Picker("Ask before sending", selection: $controller.signsAskBeforeSending) {
                        ForEach(SignAskBeforeSending.allCases, id: \.self) { level in Text(Self.askBeforeSendingName(level)).tag(level) }
                    }
                    .labelsHidden().frame(width: 300)
                    .pointerCursor()
                    .accessibilityLabel("Ask before sending")
                    .accessibilityValue(Self.askBeforeSendingName(controller.signsAskBeforeSending))
                }
            }
            RowDivider()
            SettingRow(title: "Sign to text: send to", detail: controller.signsDestination.detail) {
                Picker("Sign to text: send to", selection: $controller.signsDestination) {
                    ForEach(SpelledTextDestination.allCases, id: \.self) { destination in Text(Self.destinationName(destination)).tag(destination) }
                }
                .labelsHidden().frame(width: 220)
                .pointerCursor()
            }
            RowDivider()
            SettingRow(title: "Sign to text: send by itself",
                       detail: "Once your hands have rested this long with words waiting. Off: only Send sends.") {
                Stepper(value: $controller.signsAutoSendSeconds, in: 0...10, step: 0.5) {
                    Text(controller.signsAutoSendSeconds <= 0 ? "Off" : String(format: "After %.1f s", controller.signsAutoSendSeconds))
                        .font(TheoType.body).foregroundColor(DS.Colors.textSecondary)
                        .frame(minWidth: 80, alignment: .trailing)
                }
                .pointerCursor()
                .help("How long your hands rest before the line sends by itself")
                .accessibilityLabel("Sign to text: send by itself")
                .accessibilityValue(controller.signsAutoSendSeconds <= 0 ? "Off" : String(format: "After %.1f seconds", controller.signsAutoSendSeconds))
            }
            RowDivider()
            SettingRow(title: "Answer with a nod or a shake",
                       detail: "When Vello asks what you signed: nod for yes, shake your head for no. A nod never approves sending, buying or deleting: those keep a thumbs up, a click or a key.") {
                Toggle("Answer with a nod or a shake", isOn: $answersWithHead).toggleStyle(.switch).labelsHidden()
                .pointerCursor()
            }
            RowDivider()
            SettingRow(title: "Let Vello word its guess",
                       detail: "When it isn't sure what you signed, Vello's helper brain turns the reader's guesses into one short line to ask you, like \"press that\" for push and that. It may only use words from the guesses, and nothing is sent until you say yes. Off: the reader's own guess is asked.") {
                Toggle("Let Vello word its guess", isOn: $brainWordsTheGuess).toggleStyle(.switch).labelsHidden()
                .pointerCursor()
            }
            RowDivider()
            HandQuickCommandsSettingsRows(runner: controller.quickCommands)
            RowDivider()
            SignTaughtCommandsSettingsRows(controller: controller, teacher: controller.commandTeacher)
            RowDivider()
            teachRow
            ForEach(controller.taughtSigns.signs, id: \.label) { taughtSign in
                RowDivider()
                taughtSignRow(taughtSign)
            }
            ForEach(HandSign.allCases, id: \.self) { sign in
                RowDivider()
                signRow(sign)
            }
        }
    }

    /// What Sign to text can and can't do, said plainly.
    /// "Pointer Assistant (off)" while that product is off: Spell to text and Sign to text can't send there then.
    static func destinationName(_ destination: SpelledTextDestination) -> String {
        destination == .pointerAssistant && !TheoProducts.isOn(.clicky) ? "\(destination.displayName) (off)" : destination.displayName
    }

    /// What Sign to text can read in each language, measured on signers the models never saw (docs/SIGN-LANGUAGE.md).
    static func signsHonestLine(for language: SignLanguage) -> String {
        switch language {
        case .isl:
            return "Reads 261 ISL signs and short runs of them. For new people signing the same signs it gets about 7 in 10 right, but on dictionary videos of other signers only about 1 in 6; signs from other regions often differ. When it isn't sure it asks before sending. Signs you teach it read much better."
        case .asl:
            return "Reads 562 ASL signs and finger-spelling. On people it never saw, filmed on phones, it answers a little under half of signs and is right on about 9 in 10 of those; on dictionary videos of other signers only about 1 in 8. About 9 in 10 finger-spelled letters are right. When it isn't sure it asks before sending. Signs you teach it read much better."
        }
    }

    /// "Sign to text (Experimental)": the word beside the names of what has only been shown on a few signers.
    /// The two levels of Sign to text's "Ask before sending", in plain words.
    static func askBeforeSendingName(_ level: SignAskBeforeSending) -> String {
        switch level {
        case .wheneverUnsure: return "Whenever Vello isn't sure (fewest mistakes)"
        case .lessOften: return "Less often (a few lines may go out wrong)"
        }
    }

    static func askBeforeSendingDetail(_ level: SignAskBeforeSending) -> String {
        switch level {
        case .wheneverUnsure:
            return "Vello asks before most lines and you answer with a nod, a thumbs up or a click. Measured on people Vello never saw: no wrong lines were sent."
        case .lessOften:
            return "Vello sends more lines on its own. Measured on people Vello never saw: about 8 in 100 lines went out wrong."
        }
    }

    static func experimentalName(_ name: String, _ isExperimental: Bool) -> String {
        isExperimental ? "\(name) (Experimental)" : name
    }

    /// Which models Sign to text found for the chosen language, or what's missing.
    private var signModelsWords: String {
        // Said plainly, before anything loads: a language this build has no models for.
        if !SignModelFolders.hasModels(for: controller.signLanguage) { return controller.signLanguage.notInThisBuildLine }
        if let modelsProblem = controller.signModelsProblem { return modelsProblem }
        guard let signModelsLoad = controller.signModelsLoad, signModelsLoad.language == controller.signLanguage else {
            return "Its models load when Sign to text is turned on."
        }
        let modelWords = [signModelsLoad.wordModelSummary, signModelsLoad.spellingModelSummary].compactMap { $0 }
        let sentenceWords = signModelsLoad.sentenceModelSummary.map { " Runs of signs without a rest are read by \($0)." } ?? ""
        return "Ready: \(modelWords.joined(separator: "; ")).\(sentenceWords)"
    }

    /// Teach a letter or word: write it, press Teach, and hold the sign to the camera for two seconds.
    private var teachRow: some View {
        SettingRow(title: "Teach a sign",
                   detail: controller.teachingLine.isEmpty
                       ? "For ISL letters, words, or a letter it misreads on your hand. One hand or two, held still."
                       : controller.teachingLine) {
            HStack(spacing: 8) {
                TextField("Letter or word", text: $signToTeach)
                    .theoField().frame(width: 140)
                    .onSubmit { controller.startTeaching(label: signToTeach) }
                    .accessibilityLabel("Letter or word to teach")
                Button(controller.teachingLabel == nil ? "Teach" : "Stop") {
                    if controller.teachingLabel == nil {
                        controller.startTeaching(label: signToTeach)
                    } else {
                        controller.stopTeaching()
                    }
                }
                .pointerCursor()
                .help("Hold the sign to the camera; it takes \(TaughtSignBook.examplesWhenTeaching) looks")
            }
        }
    }

    private func taughtSignRow(_ taughtSign: TaughtSign) -> some View {
        HStack(spacing: 12) {
            Text(taughtSign.label.count == 1 ? taughtSign.label.uppercased() : "★")
                .font(.system(size: 16, weight: .bold)).frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(taughtSign.label).font(TheoType.body).foregroundColor(DS.Colors.textPrimary)
                Text("\(taughtSign.handCount == 2 ? "Two hands" : "One hand"), shown \(taughtSign.examples.count) times")
                    .font(TheoType.caption).foregroundColor(DS.Colors.textTertiary)
            }
            Spacer(minLength: 12)
            Button("Forget") { controller.forgetTaughtSign(label: taughtSign.label) }
                .pointerCursor()
                .help("Forget this taught sign")
                .accessibilityLabel("Forget the taught sign \(taughtSign.label)")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func signRow(_ sign: HandSign) -> some View {
        HStack(spacing: 12) {
            Text(sign.emoji).font(.system(size: 20)).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(sign.displayName).font(TheoType.body).foregroundColor(DS.Colors.textPrimary)
                Text(controlModeWords(for: sign)).font(TheoType.caption).foregroundColor(DS.Colors.textTertiary)
            }
            Spacer(minLength: 12)
            TextField(sign.defaultPhrase, text: Binding(get: { phrases[sign] ?? sign.defaultPhrase }, set: { value in
                phrases[sign] = value
                HandSignController.phrases = phrases
            }))
            .theoField().frame(width: 200)
            .help("What Speak for me says for this sign. Leave it empty to say nothing.")
            .accessibilityLabel("What Speak for me says for \(sign.displayName)")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    /// What the sign does in Hand shortcuts (`.control`), beside its phrase.
    private func controlModeWords(for sign: HandSign) -> String {
        switch HandSignActions.action(for: sign, mode: .control, phrases: phrases) {
        case .startListening: return "Hand shortcuts: starts a call with Vello, talk to it"
        case .stopEverything: return "Hand shortcuts: stop, like Esc"
        case .answer(let yes): return yes ? "Hand shortcuts: yes to what it's asking" : "Hand shortcuts: no to what it's asking"
        case .ask: return "Hand shortcuts: asks what's on your screen"
        case .speak: return "Hand shortcuts and Speak for me: says the phrase"
        case .nothing: return "Says nothing"
        }
    }
}
