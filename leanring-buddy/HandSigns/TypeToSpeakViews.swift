//
//  TypeToSpeakViews.swift
//  leanring-buddy
//
//  Type to speak, on Settings › Accessibility: for someone who can't speak. They type a line and press Return (or
//  Say), and Vello says it out loud the way Speak for me says a sign's phrase (HandSignController.speakTypedWords);
//  phrases they use often are saved below to say again with one click (ClickyCore SpokenPhraseBook, saved in
//  `v5.handSigns.typeToSpeak.phrases`). Accessibility mode doesn't need to be on; while the hand sign panel is up it
//  shows the words big as well, so the person across the desk can read them too.
//

import ClickyCore
import SwiftUI

struct TypeToSpeakSettingsSection: View {
    @ObservedObject var controller: HandSignController
    @State private var typedText = ""
    /// The last line said, so Save still has something to keep after Return cleared the field.
    @State private var lastSaidText = ""
    @State private var phraseBook = HandSignController.spokenPhraseBook
    @State private var noteUnderTheField = ""
    @FocusState private var typingFieldIsFocused: Bool

    var body: some View {
        TheoSection(title: "Type to speak",
                    hint: "For when you can't speak: Vello says what you type out loud. Works with Accessibility mode off; while the hand sign panel is up, it shows the words big too.") {
            SettingRow(title: "Say it out loud",
                       detail: noteUnderTheField.isEmpty ? "Type, then press Return. Save keeps a phrase below to say again with one click." : noteUnderTheField) {
                HStack(spacing: 8) {
                    TextField("Type what to say", text: $typedText)
                        .theoField(focused: typingFieldIsFocused).frame(width: 220)
                        .focused($typingFieldIsFocused)
                        .onSubmit { sayTypedText() }
                        .accessibilityLabel("Words for Vello to say out loud")
                    Button("Say") { sayTypedText() }
                        .pointerCursor()
                        .help("Say these words out loud (Return)")
                    Button("Save") { saveTypedOrLastSaidText() }
                        .pointerCursor()
                        .help("Keep this phrase below, to say again with one click")
                }
            }
            ForEach(phraseBook.phrases, id: \.self) { phrase in
                RowDivider()
                savedPhraseRow(phrase)
            }
        }
    }

    private func savedPhraseRow(_ phrase: String) -> some View {
        HStack(spacing: 12) {
            Text(phrase).font(TheoType.body).foregroundColor(DS.Colors.textPrimary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Say") { say(phrase) }
                .pointerCursor()
                .help("Say \"\(phrase)\" out loud")
                .accessibilityLabel("Say \(phrase)")
            Button("Remove") { remove(phrase) }
                .pointerCursor()
                .help("Take this phrase off the list")
                .accessibilityLabel("Remove \(phrase)")
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func sayTypedText() {
        guard say(typedText) else { return }
        lastSaidText = typedText
        typedText = ""
        typingFieldIsFocused = true
    }

    /// Says it and says so under the field, or why it couldn't.
    @discardableResult
    private func say(_ words: String) -> Bool {
        guard TypedSpeech.wordsToSay(words) != nil else {
            noteUnderTheField = "Type something first."
            return false
        }
        let didSay = controller.speakTypedWords(words)
        noteUnderTheField = didSay ? "Said: \(TypedSpeech.wordsToSay(words) ?? words)" : "Vello hasn't started yet, so nothing was said."
        return didSay
    }

    private func saveTypedOrLastSaidText() {
        let phraseToSave = TypedSpeech.wordsToSay(typedText) != nil ? typedText : lastSaidText
        switch phraseBook.save(phraseToSave) {
        case .saved:
            HandSignController.spokenPhraseBook = phraseBook
            noteUnderTheField = "Saved."
            if phraseToSave == typedText { typedText = "" }
        case .nothingToSave:
            noteUnderTheField = "Type a phrase to save first."
        case .alreadySaved:
            noteUnderTheField = "That phrase is already saved."
        case .bookIsFull:
            noteUnderTheField = "There are \(SpokenPhraseBook.mostPhrases) saved phrases already. Remove one first."
        }
    }

    private func remove(_ phrase: String) {
        phraseBook.remove(phrase)
        HandSignController.spokenPhraseBook = phraseBook
        noteUnderTheField = "Removed \"\(phrase)\"."
    }
}
