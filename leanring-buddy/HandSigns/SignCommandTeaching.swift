//
//  SignCommandTeaching.swift
//  leanring-buddy
//
//  Sign to text: signs a person teaches Vello. "Teach Vello your commands" (the first-run tips, and Settings ›
//  Accessibility) walks through 20 starter commands, each signed 3 times; each example's description and motion are
//  kept (ClickyCore SignTaughtSigns.swift) in this profile's data folder, one file per sign language
//  (`~/Library/Application Support/Theo/SignTaught/asl.json`), never sent anywhere. Live reading then matches every
//  stretch against them alongside the shipped words: a clear taught sign is read, a close call is an unsure reading
//  with its 3 best guesses.
//
//  Most of the feature lives here so HandSignController and HandSignPanel only gain a few calls.
//

import ClickyCore
import Combine
import SwiftUI

// MARK: - On disk

enum SignTaughtSignFiles {
    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Theo/SignTaught", isDirectory: true)
    }

    static func fileURL(for language: SignLanguage) -> URL {
        folder.appendingPathComponent("\(language.rawValue).json")
    }

    static func load(language: SignLanguage) -> SignTaughtSignStore {
        guard let data = try? Data(contentsOf: fileURL(for: language)),
              let store = try? SignTaughtSignStore.decoded(from: data),
              store.language == language
        else { return SignTaughtSignStore(language: language) }
        return store
    }

    static func save(_ store: SignTaughtSignStore) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try store.encoded().write(to: fileURL(for: store.language), options: .atomic)
        } catch {
            NSLog("Vello: couldn't save taught signs: \(error)")
        }
    }
}

// MARK: - The teacher

final class SignCommandTeacher: ObservableObject {
    /// What the Settings row says the matcher does, from the measurement (Tools/signs/studio/teach/teach2.py).
    static let measuredLine = "Measured on signs the model never learned, signed in the language you have set: with Indian signs set, 5 signs taught 3 times each were read right 98 times in 100 (92 when taught once); with American signs set, 20 signs taught once, 68 in 100. Signs from the other language read worse (about 48 to 86 in 100). At most 6 in 100 signs you never taught were taken for one. With fewer than 10 signs taught, Vello also checks that a sign is close enough to the one you taught, which keeps signs you never taught under 10 in 100 (with 3 signs taught, about 8 in 10 of them are then read right)."

    @Published private(set) var storesByLanguage: [SignLanguage: SignTaughtSignStore] = [:]
    @Published private(set) var session: SignCommandTeachingSession?
    @Published private(set) var teachingLanguage: SignLanguage?
    /// The panel's line under the word: what happened to the last example.
    @Published private(set) var exampleLine = ""

    /// The walk-through is open (also once finished, until closed).
    var isTeaching: Bool { session != nil }
    /// Examples are being taken now.
    var isTakingExamples: Bool { session.map { !$0.isFinished } ?? false }

    init() {
        for language in SignLanguage.allCases {
            storesByLanguage[language] = SignTaughtSignFiles.load(language: language)
        }
    }

    func store(for language: SignLanguage) -> SignTaughtSignStore {
        storesByLanguage[language] ?? SignTaughtSignStore(language: language)
    }

    /// What live reading matches against; nil while taking examples (a sign being taught isn't read) or with none.
    func readingMatcher(for language: SignLanguage) -> SignTaughtSignMatcher? {
        guard !isTakingExamples else { return nil }
        let store = store(for: language)
        return store.isEmpty ? nil : SignTaughtSignMatcher(store: store)
    }

    func start(language: SignLanguage) {
        teachingLanguage = language
        session = SignCommandTeachingSession()
        exampleLine = "Rest your hands between signs."
    }

    func skipWord() {
        session?.skipWord()
        exampleLine = ""
    }

    func stop() {
        session = nil
        teachingLanguage = nil
        exampleLine = ""
    }

    /// While taking examples, keeps the stretch as an example of the current word and returns an outcome that puts
    /// nothing on the line (the reader still needs one per stretch, in order). Nil when not teaching: read as usual.
    func takeExampleIfTeaching(_ outcome: SignStretchOutcome, language: SignLanguage) -> SignStretchOutcome? {
        guard isTakingExamples, var session, let word = session.currentWord else { return nil }
        if outcome.couldNotRead == nil, language == teachingLanguage, let query = outcome.taughtSignQuery {
            var store = store(for: language)
            if store.add(label: word, query: query) {
                storesByLanguage[language] = store
                SignTaughtSignFiles.save(store)
                session.exampleTaken()
                self.session = session
                exampleLine = session.isFinished ? "" : "Got it. Again, or the next word when asked."
            } else {
                exampleLine = "Couldn't keep that one. Try again."
            }
        } else if language != teachingLanguage {
            exampleLine = "The sign language changed: close and start again."
        } else {
            exampleLine = outcome.couldNotRead.map { "Couldn't keep that one: \($0)." } ?? "Couldn't keep that one: the \(language.rawValue.uppercased()) word model isn't loaded."
        }
        return SignStretchOutcome(
            readerIdentifier: outcome.readerIdentifier, sequenceNumber: outcome.sequenceNumber,
            startTime: outcome.startTime, endTime: outcome.endTime, token: nil, wordGuesses: [], spelling: nil,
            framesRead: outcome.framesRead, couldNotRead: "kept as a taught example"
        )
    }

    /// A reading the person corrected (guess and ask): the stretch becomes one more example of what they meant.
    func addCorrection(label: String, query: SignTaughtSignQuery, language: SignLanguage) {
        var store = store(for: language)
        guard store.add(label: label, query: query, fromCorrection: true) else { return }
        storesByLanguage[language] = store
        SignTaughtSignFiles.save(store)
    }

    func forget(label: String, language: SignLanguage) {
        var store = store(for: language)
        store.remove(label: label)
        storesByLanguage[language] = store
        SignTaughtSignFiles.save(store)
    }
}

// MARK: - The controller's side

extension HandSignController {
    /// "Teach Vello your commands": Sign to text on, the camera on, and the walk-through on the panel.
    func startCommandTeaching() {
        if mode != .signs { mode = .signs }
        if !isRunning { setEnabled(true) }
        prepareSignReading()
        commandTeacher.start(language: signLanguage)
    }
}

// MARK: - On the panel

/// The Sign to text area, or the walk-through in its place while teaching.
struct SignCommandTeachingSwitch<ReadingArea: View>: View {
    @ObservedObject var teacher: SignCommandTeacher
    let readingArea: ReadingArea

    var body: some View {
        if teacher.isTeaching {
            SignCommandTeachingCard(teacher: teacher)
        } else {
            readingArea
        }
    }
}

struct SignCommandTeachingCard: View {
    @ObservedObject var teacher: SignCommandTeacher

    var body: some View {
        let session = teacher.session ?? SignCommandTeachingSession()
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("Teaching your commands · \(session.wordCountLine)")
                    .font(.system(size: 10.5, weight: .medium)).foregroundColor(.white.opacity(0.6)).lineLimit(1)
                Spacer(minLength: 4)
                if !session.isFinished {
                    smallButton("Skip", help: "Leave this word out") { teacher.skipWord() }
                }
                smallButton(session.isFinished ? "Done" : "Stop", help: "Close teaching (signs taught so far are kept)") { teacher.stop() }
            }
            Text(session.currentWord.map { "\u{201C}\($0)\u{201D}" } ?? "All done")
                .font(.system(size: 20, weight: .bold, design: .rounded)).foregroundColor(.white).lineLimit(1)
            Text(session.instruction)
                .font(.system(size: 11, weight: .medium)).foregroundColor(.white.opacity(0.8))
                .lineLimit(1).minimumScaleFactor(0.8)
            ProgressView(value: session.progress)
                .progressViewStyle(.linear).tint(.white)
                .accessibilityLabel("Teaching progress")
            if !teacher.exampleLine.isEmpty {
                Text(teacher.exampleLine)
                    .font(.system(size: 10.5)).foregroundColor(.white.opacity(0.6)).lineLimit(1)
            }
            // With few signs taught Vello holds a sign to a stricter closeness check (SignTaughtSignBars), so it reads
            // fewer of them until more are taught.
            Text(Self.surerWithMoreLine)
                .font(.system(size: 10)).foregroundColor(.white.opacity(0.5)).lineLimit(2)
        }
    }

    static let surerWithMoreLine = "Showing each sign 3 times, and teaching more signs, makes Vello surer of them."

    private func smallButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundColor(.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.14)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).pointerCursor()
        .help(help)
    }
}

// MARK: - In Settings › Accessibility

/// The taught signs for the chosen sign language, each with Delete, a button to teach the starter commands, and
/// what the matcher measured.
struct SignTaughtCommandsSettingsRows: View {
    @ObservedObject var controller: HandSignController
    @ObservedObject var teacher: SignCommandTeacher

    var body: some View {
        let store = teacher.store(for: controller.signLanguage)
        SettingRow(title: "Sign to text: your own signs (\(store.taughtSignCount))", detail: SignCommandTeacher.measuredLine) {
            Button("Teach Vello your commands") { controller.startCommandTeaching() }
                .buttonStyle(.bordered)
                .pointerCursor()
                .help("Walks through 20 commands on the hand sign panel, 3 signs each")
        }
        ForEach(store.labels, id: \.self) { label in
            RowDivider()
            SettingRow(title: "\u{201C}\(label)\u{201D}", detail: Self.examplesLine(store.exampleCount(for: label))) {
                Button("Delete") { teacher.forget(label: label, language: controller.signLanguage) }
                    .buttonStyle(.bordered)
                    .pointerCursor()
                    .help("Forget this sign and its examples")
                    .accessibilityLabel("Delete the sign for \(label)")
            }
        }
    }

    static func examplesLine(_ count: Int) -> String {
        count == 1 ? "1 example" : "\(count) examples"
    }
}
