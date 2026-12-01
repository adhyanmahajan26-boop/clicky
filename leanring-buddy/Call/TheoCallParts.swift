//
//  TheoCallParts.swift
//  leanring-buddy
//
//  What a call is made of besides the sound: its brain, its ears and its voices.
//
//  The brain is a `ConversationBrain`. On Claude Code it's one `claude -p` process kept open for the whole call. Each turn
//  is one line on its stdin, so after the first turn there is no start-up at all (first words in about a second), and an
//  interrupt stops it at once and keeps the conversation. On any other brain (an API key, Codex, Cursor, OpenCode) it's
//  `OneTurnConversation`: each turn is one streamed request with the earlier turns sent along, so calls and dictation
//  clean-up work without Claude Code. `ConversationBrains.make` picks.
//
//  Ears: Sarvam's realtime socket, then its standard socket if realtime is refused, then Apple on this Mac. Voices: Sarvam's
//  socket, sentence by sentence, then Apple's voices rendered to samples. Either way what plays goes through CallAudio.
//

import AVFoundation
import ClickyCore
import Foundation
import Speech

// MARK: - Brain

/// A conversation a call or dictation's clean-up talks to: words in, a streamed reply out, interruptible.
@MainActor
protocol ConversationBrain: AnyObject {
    /// The brain ended by itself (signed out, crashed).
    var onEnded: ((String) -> Void)? { get set }
    var isRunning: Bool { get }
    /// Gets ready now, so the first turn is quick. Throws when the brain isn't there, with words naming it and its fix.
    func start() throws
    /// Sends one message; the reply streams in. Turns stay in order. `images`: screenshots that go with it (Vello's eyes on
    /// a call), JPEG or PNG blocks; text blocks among them go along as text.
    func send(_ text: String, images: [ClaudeContentBlock], onDelta: @escaping (String) -> Void, onDone: @escaping (Result<String, Error>) -> Void)
    /// Stops the reply in progress; the conversation stays, with what was said so far.
    func interrupt()
    /// Stops the reply in progress and takes the turn out of the conversation altogether: the owner kept talking before
    /// any of the answer was heard, and the turn is about to be asked again with all their words (`CallCutIn`).
    func forgetTheTurnBeingAnswered()
    func stop()
}

extension ConversationBrain {
    /// Words only.
    func send(_ text: String, onDelta: @escaping (String) -> Void, onDone: @escaping (Result<String, Error>) -> Void) {
        send(text, images: [], onDelta: onDelta, onDone: onDone)
    }
}

/// Which conversation a model setting gets.
@MainActor
enum ConversationBrains {
    /// Claude Code's kept-open process when the model is Claude's and Claude Code is here; a turn-by-turn conversation
    /// on any other brain. `keepsHistory` false sends each message on its own (dictation clean-up needs no memory).
    /// `tools`: Claude Code's own tools it may use without asking ("WebSearch"), none by default.
    static func make(model: String, systemPrompt: String, promptFileName: String, effort: String? = nil, keepsHistory: Bool = true,
                     tools: [String] = []) -> ConversationBrain {
        let brainModel = BrainModel(setting: model)
        if brainModel.isClaude {
            return ClaudeConversation(model: brainModel.modelIdentifier, systemPrompt: systemPrompt, promptFileName: promptFileName, effort: effort, tools: tools)
        }
        return OneTurnConversation(model: brainModel, systemPrompt: systemPrompt, keepsHistory: keepsHistory)
    }
}

/// A conversation on a brain without a kept-open process: an API key streams each turn over HTTP, a command-line agent
/// runs one turn per process (BrainCLIRunner). The earlier turns go along with each message.
@MainActor
final class OneTurnConversation: ConversationBrain {
    private struct WaitingTurn {
        let text: String
        let images: [ClaudeContentBlock]
        let onDelta: (String) -> Void
        let onDone: (Result<String, Error>) -> Void
    }

    private let model: BrainModel
    private let systemPrompt: String
    private let keepsHistory: Bool
    private let maxOutputTokens: Int
    /// BrainCLIRunner and APIChat keep the earlier turns of one conversation under this id.
    private let conversationIdentifier = "conversation-\(UUID().uuidString.lowercased())"
    private var isStarted = false
    private var currentTask: Task<Void, Never>?
    private var currentTurnText = ""
    private var currentTurnWasInterrupted = false
    /// The turn being answered is to leave the conversation's memory once its request has ended (`forgetTheTurnBeingAnswered`).
    private var currentTurnIsForgotten = false
    private var waiting: [WaitingTurn] = []
    var onEnded: ((String) -> Void)?

    init(model: BrainModel, systemPrompt: String, keepsHistory: Bool, maxOutputTokens: Int = APIChat.roomForThinkingTokens) {
        self.model = model
        self.systemPrompt = systemPrompt
        self.keepsHistory = keepsHistory
        self.maxOutputTokens = maxOutputTokens
    }

    var isRunning: Bool { isStarted }

    func start() throws {
        guard !isStarted else { return }
        if model.provider == .api {
            guard BrainInventory.apiProviderID(of: model).flatMap({ ProviderInfo.info(for: $0) }) != nil else {
                throw ClaudeConversation.Failure.ended(BrainTrouble.notInstalled(brainName: BrainAvailability.name(of: model.setting), provider: .api))
            }
        } else if BrainCLIRunner.locateExecutable(for: model.provider) == nil {
            throw ClaudeConversation.Failure.ended(BrainTrouble.notInstalled(brainName: model.provider.displayName, provider: model.provider))
        }
        isStarted = true
    }

    func send(_ text: String, images: [ClaudeContentBlock], onDelta: @escaping (String) -> Void, onDone: @escaping (Result<String, Error>) -> Void) {
        do { try start() } catch {
            onDone(.failure(error))
            return
        }
        waiting.append(WaitingTurn(text: text, images: images, onDelta: onDelta, onDone: onDone))
        if currentTask == nil { runNextTurn() }
    }

    private func runNextTurn() {
        guard !waiting.isEmpty else { return }
        let turn = waiting.removeFirst()
        currentTurnText = ""
        currentTurnWasInterrupted = false
        currentTurnIsForgotten = false
        let model = model
        let systemPrompt = systemPrompt
        let sessionIdentifier = keepsHistory ? conversationIdentifier : nil
        let maxOutputTokens = maxOutputTokens
        currentTask = Task { @MainActor [weak self] in
            let result: Result<String, Error>
            do {
                // Room for a thinking model to think before it answers (an OpenAI-style server's own default can stop it first).
                let finished = try await BrainCLIRunner.runTurn(model: model, systemPrompt: systemPrompt, contentBlocks: [.text(turn.text)] + turn.images,
                                                                persistentSessionIdentifier: sessionIdentifier,
                                                                maxOutputTokens: maxOutputTokens,
                                                                onTextChunk: { rawSoFar in
                    guard let self, !self.currentTurnWasInterrupted else { return }
                    // Never the thinking: APIChat already takes it out, and this catches any brain that writes it inline.
                    let soFar = ThinkingText.visible(rawSoFar, isComplete: false)
                    // The runner hands over the whole answer so far: pass on only what's new.
                    let previous = self.currentTurnText
                    guard soFar.unicodeScalars.count > previous.unicodeScalars.count, soFar.hasPrefix(previous) else { return }
                    let delta = String(String.UnicodeScalarView(soFar.unicodeScalars.dropFirst(previous.unicodeScalars.count)))
                    self.currentTurnText = soFar
                    turn.onDelta(delta)
                })
                result = .success(ThinkingText.visible(finished.text, isComplete: true))
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            // A turn being asked again leaves no trace: its request may have finished and saved itself just before.
            if self.currentTurnIsForgotten, let sessionIdentifier {
                BrainCLIRunner.forgetTurn(turnText: turn.text, session: sessionIdentifier, model: model)
            }
            // An interrupted turn ends with what was said so far, like Claude Code's interrupt.
            if self.currentTurnWasInterrupted {
                turn.onDone(.success(self.currentTurnText))
            } else {
                turn.onDone(result)
            }
            self.currentTask = nil
            self.runNextTurn()
        }
    }

    func interrupt() {
        guard let currentTask else { return }
        currentTurnWasInterrupted = true
        currentTask.cancel()
    }

    func forgetTheTurnBeingAnswered() {
        guard currentTask != nil else { return }
        currentTurnIsForgotten = true
        interrupt()
    }

    func stop() {
        isStarted = false
        let dropped = waiting
        waiting = []
        currentTurnWasInterrupted = true
        currentTask?.cancel()
        for turn in dropped { turn.onDone(.failure(ClaudeConversation.Failure.ended("The call ended."))) }
        if keepsHistory { APIChat.History.forget(conversationIdentifier) }
    }
}

/// One Claude conversation in one long-lived process.
@MainActor
final class ClaudeConversation: ConversationBrain {
    private final class Turn {
        let onDelta: (String) -> Void
        let onDone: (Result<String, Error>) -> Void
        var text = ""
        var isCancelled = false
        init(onDelta: @escaping (String) -> Void, onDone: @escaping (Result<String, Error>) -> Void) {
            self.onDelta = onDelta
            self.onDone = onDone
        }
    }

    enum Failure: LocalizedError {
        case notInstalled, ended(String)
        var errorDescription: String? {
            switch self {
            case .notInstalled: return BrainTrouble.notInstalled(brainName: "Claude Code", provider: .claude)
            case .ended(let detail): return detail
            }
        }
    }

    private let model: String
    private let systemPrompt: String
    private let promptFileName: String
    private let effort: String?
    private var process: StandbyCLIProcess?
    private var turns: [Turn] = []
    private var requestCounter = 0
    /// The process ended by itself (signed out, crashed).
    var onEnded: ((String) -> Void)?

    /// `effort` nil keeps the model's own. Thinking is always off: nobody waits for it on a call or while dictating.
    init(model: String, systemPrompt: String, promptFileName: String, effort: String? = nil, tools: [String] = []) {
        self.model = model
        self.systemPrompt = systemPrompt
        self.promptFileName = promptFileName
        self.effort = effort
        self.tools = tools
    }
    private let tools: [String]

    var isRunning: Bool { process?.isRunning == true }

    /// Starts it now and leaves it waiting, so the first turn only has to send the words.
    func start() throws {
        guard !isRunning else { return }
        guard let executable = ClaudeCodeBridge.locateClaudeCodeExecutable() else { throw Failure.notInstalled }
        let promptFile = try ClaudeArgs.writePromptFile(named: promptFileName, contents: systemPrompt)
        let folder = ClaudeArgs.sessionWorkingDirectoryURL
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var arguments = ClaudeArgs(model: model, systemPromptFileURL: promptFile, effortLevel: effort).arguments
        if let settings = arguments.firstIndex(of: "--settings"), arguments.indices.contains(settings + 1) {
            arguments[settings + 1] = #"{"disableAllHooks":true,"alwaysThinkingEnabled":false}"#
        }
        if !tools.isEmpty, let toolsFlag = arguments.firstIndex(of: "--tools"), arguments.indices.contains(toolsFlag + 1) {
            arguments[toolsFlag + 1] = tools.joined(separator: ",")
            arguments += ["--allowedTools", tools.joined(separator: ",")]
        }
        var environment = ClaudeArgs.environment()
        environment["MAX_THINKING_TOKENS"] = "0"
        let spec = CLILaunchSpec(executableURL: executable, arguments: arguments, environment: environment, workingDirectoryURL: folder, systemPromptText: systemPrompt)
        let launched = try StandbyCLIProcess.spawn(spec)
        process = launched
        // A blocking read on its own thread: FileHandle.bytes hands over stream output in lumps, seconds late.
        let handle = launched.standardOutputHandle
        DispatchQueue(label: "theo.claude-conversation").async { [weak self] in
            var reader = LineReader()
            var chunk = [UInt8](repeating: 0, count: 65_536)
            while true {
                let count = read(handle.fileDescriptor, &chunk, chunk.count)
                guard count > 0 else { break }
                let lines = reader.append(Data(chunk[0..<count]))
                guard !lines.isEmpty else { continue }
                DispatchQueue.main.async { MainActor.assumeIsolated { lines.forEach { self?.handle($0) } } }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.processEnded(launched) } }
        }
    }

    /// Sends one message; the reply streams in. Turns stay in order if one is still finishing.
    func send(_ text: String, images: [ClaudeContentBlock], onDelta: @escaping (String) -> Void, onDone: @escaping (Result<String, Error>) -> Void) {
        do { try start() } catch {
            onDone(.failure(error))
            return
        }
        var content: [[String: Any]] = [["type": "text", "text": text]]
        for block in images {
            switch block {
            case .text(let blockText):
                content.append(["type": "text", "text": blockText])
            case .jpegImage(let data):
                content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": data.base64EncodedString()]])
            case .pngImage(let data):
                content.append(["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": data.base64EncodedString()]])
            }
        }
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": content] as [String: Any]]
        guard let process, let data = try? JSONSerialization.data(withJSONObject: message) else {
            onDone(.failure(Failure.ended("Couldn't write the message.")))
            return
        }
        turns.append(Turn(onDelta: onDelta, onDone: onDone))
        do {
            try process.standardInputHandle.write(contentsOf: data + Data("\n".utf8))
        } catch {
            turns.removeLast()
            onDone(.failure(Failure.ended("The brain closed.")))
        }
    }

    /// Stops the reply in progress; the conversation stays, with what was said so far.
    func interrupt() {
        guard let process, let current = turns.first else { return }
        _ = current
        for turn in turns { turn.isCancelled = true }
        requestCounter += 1
        let request: [String: Any] = ["type": "control_request", "request_id": "interrupt-\(requestCounter)", "request": ["subtype": "interrupt"]]
        if let data = try? JSONSerialization.data(withJSONObject: request) {
            try? process.standardInputHandle.write(contentsOf: data + Data("\n".utf8))
        }
    }

    /// Claude Code's kept-open conversation has no way to take a turn back out, so it's interrupted like any other.
    func forgetTheTurnBeingAnswered() {
        interrupt()
    }

    func stop() {
        process?.reap()
        process = nil
        let waiting = turns
        turns = []
        for turn in waiting { turn.onDone(.failure(Failure.ended("The call ended."))) }
    }

    private func handle(_ line: Data) {
        guard let event = CLIStreamEvent.parse(line) else { return }
        switch event {
        case .textDelta(let delta):
            guard let turn = turns.first, !turn.isCancelled else { return }
            turn.text += delta
            turn.onDelta(delta)
        case .result(let text, let isError, _):
            guard !turns.isEmpty else { return }
            let turn = turns.removeFirst()
            if turn.isCancelled {
                turn.onDone(.success(turn.text))
            } else if isError {
                turn.onDone(.failure(Failure.ended(text)))
            } else {
                turn.onDone(.success(turn.text.isEmpty ? text : turn.text))
            }
        default:
            break
        }
    }

    private func processEnded(_ ended: StandbyCLIProcess) {
        guard process === ended else { return }
        process = nil
        let waiting = turns
        turns = []
        for turn in waiting { turn.onDone(.failure(Failure.ended("The brain stopped."))) }
        onEnded?("The brain stopped.")
    }
}

// MARK: - Ears

/// Hears the call. It's fed every mic block; it says when words come.
@MainActor
protocol CallEars: AnyObject {
    var name: String { get }
    var hasOwnEndpointing: Bool { get }
    var onPartial: ((String) -> Void)? { get set }
    var onFinal: ((String) -> Void)? { get set }
    /// It can't go on; the session moves to the next ears.
    var onFailed: ((String) -> Void)? { get set }
    func start()
    func feed(_ block: CallAudioBlock, isSpeech: Bool)
    /// The gate heard the speech end; ears that wait for this give their words.
    func speechEnded()
    func stop()
}

/// Apple on this Mac: one recognition per utterance, opened when the gate hears a voice, with a little audio from before.
@MainActor
final class AppleCallEars: CallEars {
    let name = "Apple"
    let hasOwnEndpointing = false
    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onFailed: ((String) -> Void)?

    private let locale: String
    private let phrases: [String]
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latest = ""
    private var preroll: [CallAudioBlock] = []
    private var hasDelivered = true
    private var finishTimer: Task<Void, Never>?
    private let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(CallAudioBlock.sampleRate), channels: 1, interleaved: true)!
    private static let prerollBlocks = 8
    /// How long the last words may take after the voice stops.
    private static let finishSeconds = 0.45

    init(locale: String, phrases: [String]) {
        self.locale = locale
        self.phrases = phrases
    }

    func start() {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            onFailed?("Speech recognition isn't allowed.")
            return
        }
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)) ?? SFSpeechRecognizer()
        if recognizer?.isAvailable != true { onFailed?("No speech recognizer for \(locale).") }
    }

    private func beginUtterance() {
        guard let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.contextualStrings = phrases
        request.addsPunctuation = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        self.request = request
        latest = ""
        hasDelivered = false
        let thisRequest = request
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in
                guard let self, self.request === thisRequest else { return }
                if let text, !text.isEmpty {
                    self.latest = text
                    self.onPartial?(text)
                }
                if isFinal || failed { self.deliver() }
            }
        }
        for block in preroll { append(block) }
        preroll = []
    }

    private func append(_ block: CallAudioBlock) {
        let frames = AVAudioFrameCount(block.pcm16.count / 2)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames), let channel = buffer.int16ChannelData?[0] else { return }
        block.pcm16.withUnsafeBytes { raw in
            if let base = raw.bindMemory(to: Int16.self).baseAddress { channel.update(from: base, count: Int(frames)) }
        }
        buffer.frameLength = frames
        request?.append(buffer)
    }

    func feed(_ block: CallAudioBlock, isSpeech: Bool) {
        if request == nil {
            if isSpeech { beginUtterance(); append(block); return }
            preroll.append(block)
            if preroll.count > Self.prerollBlocks { preroll.removeFirst() }
            return
        }
        append(block)
    }

    func speechEnded() {
        request?.endAudio()
        finishTimer?.cancel()
        finishTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.finishSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.deliver()
        }
    }

    private func deliver() {
        guard !hasDelivered else { return }
        hasDelivered = true
        finishTimer?.cancel()
        task?.cancel()
        task = nil
        request = nil
        onFinal?(latest.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func stop() {
        finishTimer?.cancel()
        task?.cancel()
        task = nil
        request = nil
        hasDelivered = true
    }
}

/// A call's line in the log (~/Library/Logs/Clicky/theo.log), with the time it happened, so a call can be read back turn
/// by turn: the log's lines had no times, and how long an answer took could only be guessed (Air, 24 Nov). Called from
/// the audio thread too, so it keeps no shared state.
nonisolated func callLog(_ text: String) {
    var now = timeval()
    gettimeofday(&now, nil)
    var secondsSince1970 = now.tv_sec
    var localTime = tm()
    localtime_r(&secondsSince1970, &localTime)
    let stamp = String(format: "%02d:%02d:%02d.%03d", localTime.tm_hour, localTime.tm_min, localTime.tm_sec, Int(now.tv_usec) / 1000)
    print("\(stamp) \(text)")
}

/// Sarvam's sockets: realtime first (partial words), the standard one if realtime refuses.
@MainActor
final class SarvamCallEars: CallEars {
    private(set) var name = "Sarvam"
    private(set) var hasOwnEndpointing = true
    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onFailed: ((String) -> Void)?

    private let apiKey: String
    private let languageCode: String
    private var socket: SarvamSocket?
    private var usingRealtime = true
    private var hasBegun = false
    private var pendingAudio = Data()
    /// Words came in before the gate said the voice stopped.
    private var waitingFinal: Task<Void, Never>?
    private var latestPartial = ""
    /// The last partial was handed over as a final because the server's own final didn't come in time. When the server's
    /// final for that same stretch comes after all, often in another script (Devanagari, then "college", "football" in
    /// Latin), it's left out: handed over too, every stretch reached the turn twice (Air, 24 Nov).
    private var partialHandedOverAsFinalAt: Date?
    private var wordsInPartialHandedOver = 0
    private static let lateFinalSeconds = 8.0
    private var isStopped = false
    private static let sendBytes = 3200
    /// In a Space: the socket closes after a minute of silence and opens again on sound (ClickyCore `SpaceListeningIdle`),
    /// so a Space that's over or muted isn't paid for.
    var closesWhenIdle = false
    private var idle = SpaceListeningIdle()
    /// When this session's socket was opened, for Sarvam's 30-minute limit and for the reconnect backoff.
    private var sessionStartedAt = Date()
    /// The last 1.5 s of audio, sent first to a new session so no words fall in the gap.
    private var recentAudio = Data()
    private static let recentAudioBytes = 48_000
    /// How long the current socket has been up.
    var livedSeconds: Double { Date().timeIntervalSince(sessionStartedAt) }

    /// `languageCode`: a Sarvam code, or "auto".
    init(apiKey: String, languageCode: String) {
        self.apiKey = apiKey
        self.languageCode = languageCode
    }

    func start() {
        connectRealtime()
    }

    private func connectRealtime() {
        guard let url = SarvamWire.realtimeSTTURL(languageCode: languageCode) else { return onFailed?("Bad address.") ?? () }
        usingRealtime = true
        name = "Sarvam realtime"
        hasBegun = false
        sessionStartedAt = Date()
        let socket = SarvamSocket(request: SarvamWire.socketRequest(url, apiKey: apiKey))
        socket.onText = { [weak self] text in self?.handle(SarvamWire.parseRealtimeSTT(text)) }
        socket.onClose = { [weak self] reason in self?.closed(reason) }
        self.socket = socket
        socket.open()
    }

    private func connectStandard() {
        guard let url = SarvamWire.standardSTTURL(languageCode: languageCode == "auto" ? "unknown" : languageCode) else { return onFailed?("Bad address.") ?? () }
        usingRealtime = false
        name = "Sarvam"
        hasBegun = true
        let socket = SarvamSocket(request: SarvamWire.socketRequest(url, apiKey: apiKey))
        socket.onText = { [weak self] text in self?.handle(SarvamWire.parseStandardSTT(text)) }
        socket.onClose = { [weak self] reason in self?.closed(reason) }
        self.socket = socket
        socket.open()
    }

    private func closed(_ reason: String?) {
        guard !isStopped else { return }
        // Realtime refused or never began: the standard socket has no beta to be let into.
        if usingRealtime && !hasBegun {
            callLog("📞 Sarvam realtime didn't open (\(reason ?? "closed")), trying the standard socket")
            connectStandard()
            return
        }
        onFailed?(reason ?? "Sarvam's listening closed.")
    }

    private func handle(_ event: SarvamWire.STTEvent) {
        switch event {
        case .began:
            hasBegun = true
        case .partial(let text):
            latestPartial = text
            if !text.isEmpty {
                // New speech: a final from here on is for it.
                partialHandedOverAsFinalAt = nil
                onPartial?(text)
            }
        case .final(let text, _):
            waitingFinal?.cancel()
            waitingFinal = nil
            latestPartial = ""
            // A final with clearly more words than the partial had is kept: the partial was cut short.
            if let handedOverAt = partialHandedOverAsFinalAt, Date().timeIntervalSince(handedOverAt) < Self.lateFinalSeconds,
               text.split(separator: " ").count <= wordsInPartialHandedOver + 2 {
                partialHandedOverAsFinalAt = nil
                callLog("📞 Sarvam's late final for a stretch already handed over, left out (\(text.split(separator: " ").count) words)")
                return
            }
            partialHandedOverAsFinalAt = nil
            onFinal?(text.trimmingCharacters(in: .whitespacesAndNewlines))
        case .error(let message, let fatal):
            callLog("📞 Sarvam listening: \(message)")
            if fatal {
                if usingRealtime && !hasBegun {
                    socket?.close()
                    connectStandard()
                } else {
                    socket?.close()
                    onFailed?(message)
                }
            }
        case .speechStarted, .speechEnded, .other:
            break
        }
    }

    func feed(_ block: CallAudioBlock, isSpeech: Bool) {
        if closesWhenIdle {
            switch idle.feed(pcm: block.pcm16, levelDecibels: Double(block.levelDecibels), now: Date().timeIntervalSince1970) {
            case .send:
                break
            case .skip:
                return
            case .close:
                callLog("📞 Sarvam listening paused: a minute of silence")
                pendingAudio.removeAll()
                let closing = socket
                socket = nil
                closing?.onClose = nil
                closing?.close()
                return
            case .reopen(let leadIn):
                callLog("📞 Sarvam listening opened again: sound")
                hasBegun = false
                usingRealtime = true
                connectRealtime()
                var offset = 0
                while offset < leadIn.count {
                    let chunk = leadIn.subdata(in: offset..<min(offset + Self.sendBytes, leadIn.count))
                    socket?.send(SarvamWire.realtimeAudio(chunk))
                    offset += Self.sendBytes
                }
                return
            }
        }
        recentAudio.append(block.pcm16)
        if recentAudio.count > Self.recentAudioBytes { recentAudio.removeFirst(recentAudio.count - Self.recentAudioBytes) }
        if usingRealtime, socket != nil, SarvamSessionRollover.shouldRollOver(sessionSeconds: livedSeconds, someoneIsSpeaking: isSpeech) {
            rollOver()
            return
        }
        pendingAudio.append(block.pcm16)
        guard pendingAudio.count >= Self.sendBytes else { return }
        socket?.send(usingRealtime ? SarvamWire.realtimeAudio(pendingAudio) : SarvamWire.standardAudio(pendingAudio))
        pendingAudio.removeAll(keepingCapacity: true)
    }

    /// A new session before Sarvam's 30-minute limit: the last moments go to it first, and the old one is kept 3 s for any
    /// words it still owes, then closed.
    private func rollOver() {
        let old = socket
        old?.onClose = nil
        callLog("📞 Sarvam listening: a new session before the 30-minute limit")
        pendingAudio.removeAll()
        connectRealtime()
        var offset = 0
        while offset < recentAudio.count {
            socket?.send(SarvamWire.realtimeAudio(recentAudio.subdata(in: offset..<min(offset + Self.sendBytes, recentAudio.count))))
            offset += Self.sendBytes
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            old?.close()
        }
    }

    func speechEnded() {
        // The server ends the turn by itself. If nothing comes, the partial words count; the standard socket gets a nudge.
        if !usingRealtime { socket?.send(SarvamWire.standardFlush) }
        waitingFinal?.cancel()
        waitingFinal = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, let self else { return }
            let words = self.latestPartial
            self.latestPartial = ""
            if !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.partialHandedOverAsFinalAt = Date()
                self.wordsInPartialHandedOver = words.split(separator: " ").count
            }
            self.onFinal?(words.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    func stop() {
        isStopped = true
        waitingFinal?.cancel()
        socket?.close()
        socket = nil
    }
}

// MARK: - Voices

/// Speaks the call's answers. Text comes in as it's written.
@MainActor
protocol CallVoice: AnyObject {
    var name: String { get }
    /// The first sound of this turn is on its way to the speaker.
    var onFirstAudio: (() -> Void)? { get set }
    /// Everything of this turn has played.
    var onFinished: (() -> Void)? { get set }
    /// It can't go on; what's left goes to the next voice.
    var onFailed: ((String, [String]) -> Void)? { get set }
    func prepare()
    func speak(_ text: String)
    func endOfTurn()
    func stopNow()
    func shutDown()
}

/// Sarvam's socket: each piece goes in with a flush, and audio comes back chunk by chunk.
@MainActor
final class SarvamCallVoice: CallVoice {
    let name = "Sarvam"
    var onFirstAudio: (() -> Void)?
    var onFinished: (() -> Void)?
    var onFailed: ((String, [String]) -> Void)?

    private let audio: CallAudio
    private let apiKey: String
    private var speaker: String
    private var languageCode: String
    private var pace: Double
    /// A cloned voice (a persona's): spoken over `/voices/clone/ws`, opened only when there's something to say. If it
    /// fails before any sound, the voice goes back to `speaker` for good and says the same words.
    private(set) var cloneVoiceID: String?
    /// The persona's cloned voice, kept while one reply goes to the stock speaker: back from the next reply.
    private var wantedCloneVoiceID: String?
    /// This reply's audio from the cloned voice, for the log, and the wait for its first sound.
    private var cloneBytesThisTurn = 0
    private var cloneFirstSoundWait: Task<Void, Never>?
    static let cloneFirstSoundSeconds: Double = SarvamVoiceRecovery.cloneSilentSeconds
    /// A reconnect was tried in this reply (`SarvamVoiceRecovery.onDrop`).
    private var reconnectedThisReply = false
    /// A persona's voice asked for mid-reply, applied when the reply is done.
    private var pendingVoice: (speaker: String, cloneVoiceID: String?, languageCode: String, pace: Double)?
    private var codec = "linear16"
    private var socket: SarvamSocket?
    private var decoder = CallAudioDecoder(sampleRate: 24000)
    private var isTurnActive = false
    private var turnEnded = false
    private var gotAudio = false
    private var piecesSent = 0
    private var piecesDone = 0
    private var unspoken: [String] = []
    private var quietTimer: Task<Void, Never>?

    init(audio: CallAudio, apiKey: String, speaker: String, languageCode: String, pace: Double) {
        self.audio = audio
        self.apiKey = apiKey
        self.speaker = speaker
        self.languageCode = languageCode
        self.pace = pace
    }

    /// Ready ahead of the first line. A cloned voice isn't opened ahead: it opens with the first line it says.
    func prepare() {
        guard cloneVoiceID == nil else { return }
        open()
    }

    private func open() {
        guard !isShutDown, socket == nil else { return }
        let clone = cloneVoiceID
        guard let url = clone == nil ? SarvamWire.ttsURL() : SarvamWire.cloneTTSURL() else { return }
        let socket = SarvamSocket(request: SarvamWire.socketRequest(url, apiKey: apiKey))
        socket.onText = { [weak self] text in self?.handle(SarvamWire.parseTTS(text)) }
        socket.onClose = { [weak self] reason in self?.closed(reason) }
        self.socket = socket
        decoder = CallAudioDecoder(sampleRate: 24000)
        socket.open(pingMessage: SarvamWire.ttsPing)
        if let clone {
            socket.send(SarvamWire.cloneTTSConfig(voiceID: clone, languageCode: languageCode, pace: pace, codec: codec))
        } else {
            socket.send(SarvamWire.ttsConfig(speaker: speaker, languageCode: languageCode, pace: pace, codec: codec))
        }
    }

    /// A persona's voice: from its next line. A socket already open for the old voice is closed (none mid-turn).
    func setVoice(speaker: String, cloneVoiceID: String?, languageCode: String, pace: Double) {
        guard SarvamVoiceRecovery.changesVoiceNow(replyIsGoing: isTurnActive) else {
            pendingVoice = (speaker, cloneVoiceID, languageCode, pace)
            callLog("📞 Sarvam voice: the new persona's voice starts after this reply")
            return
        }
        pendingVoice = nil
        let changed = speaker != self.speaker || cloneVoiceID != self.cloneVoiceID || languageCode != self.languageCode || pace != self.pace
        self.speaker = speaker
        self.cloneVoiceID = cloneVoiceID
        self.wantedCloneVoiceID = cloneVoiceID
        self.languageCode = languageCode
        self.pace = pace
        guard changed, !isTurnActive else { return }
        socket?.onClose = nil
        socket?.close()
        socket = nil
        prepare()
    }

    /// The cloned voice didn't work before making a sound: the stock speaker says this reply's words; the cloned voice is
    /// tried again from the next reply.
    private func fallBackFromClone(_ message: String) -> Bool {
        guard cloneVoiceID != nil, !gotAudio, !isShutDown else { return false }
        callLog("📞 Sarvam voice: ⚠️ the cloned voice failed (\(message)), this reply in \(speaker)")
        cloneFirstSoundWait?.cancel()
        cloneVoiceID = nil
        resetClonedLines()
        let pieces = unspoken
        socket?.onClose = nil
        socket?.close()
        socket = nil
        open()
        for piece in pieces {
            socket?.send(SarvamWire.ttsText(piece))
            socket?.send(SarvamWire.ttsFlush)
        }
        // The reply's wait for a first sound starts again for the stock speaker.
        if turnEnded { armQuietTimer() }
        return true
    }

    func speak(_ text: String) {
        // Sarvam refuses a piece with no letters at all ("…", an emoji, a lone number) with "Text must contain at least one
        // character from the allowed languages", and that refusal used to end its voice for the rest of the turn.
        guard text.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }) else { return }
        if !isTurnActive, wantedCloneVoiceID != nil, cloneVoiceID == nil {
            // Last reply went to the stock speaker: this one tries the cloned voice again.
            cloneVoiceID = wantedCloneVoiceID
            socket?.onClose = nil
            socket?.close()
            socket = nil
        }
        open()
        if !isTurnActive {
            isTurnActive = true
            turnEnded = false
            gotAudio = false
            piecesSent = 0
            piecesDone = 0
            unspoken = []
            cloneBytesThisTurn = 0
            reconnectedThisReply = false
            resetClonedLines()
            if cloneVoiceID != nil {
                // No sound from the cloned voice in a few seconds: this reply goes to the stock speaker.
                cloneFirstSoundWait?.cancel()
                cloneFirstSoundWait = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(Self.cloneFirstSoundSeconds * 1_000_000_000))
                    guard let self, !Task.isCancelled, self.isTurnActive, !self.gotAudio else { return }
                    _ = self.fallBackFromClone("no sound in \(Int(Self.cloneFirstSoundSeconds)) s")
                }
            }
        }
        if VoiceTestCache.folder != nil, playFromTestCache(text) { return }
        unspoken.append(text)
        piecesSent += 1
        if VoiceTestCache.folder != nil {
            recordingFor.append(text)
            VoiceTestCache.charsSentToSarvam += text.count
            callLog("📞 Sarvam voice (test cache): \(text.count) chars sent to Sarvam")
        }
        if cloneVoiceID != nil {
            cloneWaiting.append(text)
            sendNextClonedLine()
            return
        }
        socket?.send(SarvamWire.ttsText(text))
        socket?.send(SarvamWire.ttsFlush)
    }

    /// The cloned voice cuts a line short when the next one arrives while it's still being spoken: a reply of four lines
    /// came back as about one second of sound in a Space (1 Dec), while the same words sent as one line came back whole.
    /// So it gets one line at a time: what's waiting goes as one line once the last one's audio has stopped coming.
    private var cloneWaiting: [String] = []
    private var clonePiecesInFlight = 0
    private var cloneLastAudioAt: Date?
    private var cloneSentAt: Date?
    private var cloneLineWatch: Task<Void, Never>?
    static let cloneLineDoneQuietSeconds = 1.2
    static let cloneLineNoAudioSeconds = 5.0

    private func sendNextClonedLine() {
        guard clonePiecesInFlight == 0, !cloneWaiting.isEmpty, cloneVoiceID != nil else { return }
        let line = cloneWaiting.joined(separator: " ")
        clonePiecesInFlight = cloneWaiting.count
        cloneWaiting = []
        cloneSentAt = Date()
        cloneLastAudioAt = nil
        socket?.send(SarvamWire.ttsText(line))
        socket?.send(SarvamWire.ttsFlush)
        cloneLineWatch?.cancel()
        cloneLineWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard let self, !Task.isCancelled, self.clonePiecesInFlight > 0 else { return }
                let now = Date()
                let done = self.cloneLastAudioAt.map { now.timeIntervalSince($0) >= Self.cloneLineDoneQuietSeconds }
                    ?? (now.timeIntervalSince(self.cloneSentAt ?? now) >= Self.cloneLineNoAudioSeconds)
                guard done else { continue }
                self.piecesDone += self.clonePiecesInFlight
                self.clonePiecesInFlight = 0
                if self.cloneWaiting.isEmpty {
                    self.checkFinished()
                } else {
                    self.sendNextClonedLine()
                }
                return
            }
        }
    }

    private func resetClonedLines() {
        cloneLineWatch?.cancel()
        cloneLineWatch = nil
        cloneWaiting = []
        clonePiecesInFlight = 0
        cloneLastAudioAt = nil
    }

    /// TEST ONLY (`VoiceTestCache`): a line said before is played from the cache, after the cache's first-audio delay;
    /// with `fakesNewLines`, a new one is a voice-shaped sound of about its length instead of a call to Sarvam.
    private var recordingFor: [String] = []
    private var recording: [AVAudioPCMBuffer] = []
    private func playFromTestCache(_ text: String) -> Bool {
        guard let buffers = VoiceTestCache.buffers(for: text) ?? (VoiceTestCache.fakesNewLines ? VoiceTestCache.fake(for: text) : nil) else { return false }
        piecesSent += 1
        VoiceTestCache.linesFromCache += 1
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(VoiceTestCache.firstAudioDelaySeconds * 1_000_000_000))
            guard let self, self.isTurnActive else {
                callLog("📞 Sarvam voice (test cache): the turn had closed before the audio came, nothing played")
                return
            }
            if !self.gotAudio {
                self.gotAudio = true
                self.onFirstAudio?()
            }
            for buffer in buffers { self.audio.play(buffer) }
            self.piecesDone += 1
            self.armQuietTimer()
            self.checkFinished()
        }
        return true
    }

    func endOfTurn() {
        turnEnded = true
        if !isTurnActive { onFinished?(); return }
        checkFinished()
    }

    private func handle(_ event: SarvamWire.TTSEvent) {
        switch event {
        case .audio(let data, let contentType):
            guard isTurnActive else { return }
            let buffers = decoder.decode(data, contentType: contentType)
            if cloneVoiceID != nil {
                cloneBytesThisTurn += data.count
                cloneLastAudioAt = Date()
            }
            guard !buffers.isEmpty else {
                if cloneVoiceID != nil, !data.isEmpty { callLog("📞 Sarvam voice: ⚠️ the cloned voice sent \(data.count) bytes of \(contentType) that didn't decode") }
                return
            }
            if !gotAudio {
                cloneFirstSoundWait?.cancel()
                gotAudio = true
                onFirstAudio?()
            }
            for buffer in buffers { audio.play(buffer) }
            if VoiceTestCache.folder != nil, !recordingFor.isEmpty { recording += buffers }
            // Once audio is flowing, what was asked for is on its way.
            unspoken = []
            armQuietTimer()
        case .final:
            piecesDone += 1
            if VoiceTestCache.folder != nil, !recordingFor.isEmpty {
                VoiceTestCache.save(recording, for: recordingFor.removeFirst())
                recording = []
            }
            checkFinished()
        case .error(let message):
            if codec == "linear16" && message.lowercased().contains("codec") {
                // The socket's own description says MP3 only today, the list says more. Honour what it says at run time.
                codec = "mp3"
                let pieces = unspoken
                socket?.close()
                socket = nil
                open()
                for piece in pieces {
                    socket?.send(SarvamWire.ttsText(piece))
                    socket?.send(SarvamWire.ttsFlush)
                }
                return
            }
            if fallBackFromClone(message) { return }
            fail(message)
        case .other:
            break
        }
    }

    /// `final` comes per flush if at all; a stretch of quiet after the end of the turn counts too. Before any audio has
    /// come the wait is longer (1 Dec): a cold socket or a long first sentence took more than 1.5 s, the turn was closed,
    /// and the audio that came after was thrown away, so the reply never played.
    static let quietAfterAudioSeconds = 1.5
    static let quietBeforeFirstAudioSeconds = SarvamVoiceRecovery.firstAudioWaitSeconds
    static let quietWhileClonedLinesComeSeconds = 6.0

    private func armQuietTimer() {
        quietTimer?.cancel()
        var wait = gotAudio || VoiceTestCache.usesTheOldFirstAudioWait ? Self.quietAfterAudioSeconds : Self.quietBeforeFirstAudioSeconds
        // The cloned voice sends a line's audio in bursts with pauses of more than 1.5 s, and closing the turn in one
        // threw the rest away: Alt dimension said one word of a four-line reply in a Space (1 Dec). Lines it hasn't
        // finished yet are waited for.
        if cloneVoiceID != nil, gotAudio, piecesDone < piecesSent { wait = Self.quietWhileClonedLinesComeSeconds }
        quietTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled, let self, self.turnEnded, !self.audio.isVoicePlaying else { return }
            if !self.gotAudio {
                callLog("📞 Sarvam voice: no audio came in \(Int(wait)) s, the turn closed with nothing said (\(self.piecesSent) pieces asked, \(self.piecesDone) done)")
            } else if self.piecesDone < self.piecesSent {
                callLog("📞 Sarvam voice: ⚠️ closed the turn \(Int(wait)) s after the last audio with \(self.piecesDone) of \(self.piecesSent) lines finished")
            }
            self.finishTurn()
        }
    }

    private func checkFinished() {
        guard isTurnActive, turnEnded, piecesDone >= piecesSent, !audio.isVoicePlaying else {
            if isTurnActive && turnEnded { armQuietTimer() }
            return
        }
        finishTurn()
    }

    /// CallAudio says the queue ran out: finished if nothing more is coming.
    func audioDrained() {
        checkFinished()
    }

    private func finishTurn() {
        guard isTurnActive else { return }
        isTurnActive = false
        quietTimer?.cancel()
        cloneFirstSoundWait?.cancel()
        if cloneVoiceID != nil {
            callLog("📞 Sarvam voice: cloned voice, \(piecesSent) line(s), \(cloneBytesThisTurn / 1000) kB of audio\(gotAudio ? "" : " ⚠️ no sound")")
        }
        if let pendingVoice {
            setVoice(speaker: pendingVoice.speaker, cloneVoiceID: pendingVoice.cloneVoiceID, languageCode: pendingVoice.languageCode,
                     pace: pendingVoice.pace)
        }
        onFinished?()
    }

    private func closed(_ reason: String?) {
        socket = nil
        if isTurnActive, fallBackFromClone(reason ?? "closed") { return }
        if isTurnActive { fail(reason ?? "Sarvam's voice closed.") }
    }

    private func fail(_ message: String) {
        callLog("📞 Sarvam voice: \(message)")
        let pieces = unspoken
        socket?.onClose = nil
        socket?.close()
        socket = nil
        if isTurnActive, !isShutDown, SarvamVoiceRecovery.onDrop(reconnectedThisReply: reconnectedThisReply) == .reconnectAndResend {
            reconnectedThisReply = true
            callLog("📞 Sarvam voice: reconnected, saying the \(pieces.count) line(s) not heard yet again")
            resetClonedLines()
            open()
            if cloneVoiceID != nil {
                cloneWaiting = pieces
                sendNextClonedLine()
            } else {
                for piece in pieces {
                    socket?.send(SarvamWire.ttsText(piece))
                    socket?.send(SarvamWire.ttsFlush)
                }
            }
            if turnEnded { armQuietTimer() }
            return
        }
        let wasActive = isTurnActive
        isTurnActive = false
        if wasActive { onFailed?(message, pieces) }
    }

    func stopNow() {
        isTurnActive = false
        quietTimer?.cancel()
        unspoken = []
        resetClonedLines()
        audio.stopVoice()
        // No cancel in this protocol: drop the socket so its chunks stop, and have the next one ready.
        socket?.close()
        socket = nil
        prepare()
    }

    /// TEST ONLY (`ownAccountVoiceDrop`): the connection drops as if Sarvam reset it.
    func dropConnectionForTest() {
        guard let socket else { return }
        socket.onClose = nil
        socket.close()
        self.socket = nil
        if isTurnActive { fail("Connection reset by peer (test)") }
    }

    func shutDown() {
        isShutDown = true
        resetClonedLines()
        quietTimer?.cancel()
        isTurnActive = false
        socket?.close()
        socket = nil
    }
    /// The call ended: nothing of this voice opens again.
    private var isShutDown = false
}

/// Apple's voices, written to samples one piece at a time so they go through the echo canceller like any other voice.
@MainActor
final class AppleCallVoice: CallVoice {
    let name = "Mac voice"
    var onFirstAudio: (() -> Void)?
    var onFinished: (() -> Void)?
    var onFailed: ((String, [String]) -> Void)?

    private let audio: CallAudio
    private var synthesizer = AVSpeechSynthesizer()
    /// Loaded and waiting: a synthesizer takes seconds to load its voice, and keeps writing long after being told to stop, so
    /// a cut-off answer hands over to this one.
    private var spare = AVSpeechSynthesizer()
    private var queue: [String] = []
    private var rendering = false
    private var turnEnded = false
    private var gotAudio = false
    private var generation = 0
    /// The bot's own call voice (an installed voice's id), when it has one that's on this Mac.
    let ownVoice: AVSpeechSynthesisVoice?

    init(audio: CallAudio, voiceIdentifier: String? = nil) {
        self.audio = audio
        ownVoice = voiceIdentifier.flatMap { AVSpeechSynthesisVoice(identifier: $0) }
    }

    /// The voice for this text: the bot's own unless the text is Devanagari it can't read, else the usual choice.
    private func voice(for text: String) -> AVSpeechSynthesisVoice? {
        if let ownVoice, !(DictationCleanup.containsDevanagari(text) && !ownVoice.language.hasPrefix("hi")) { return ownVoice }
        return Self.voice(for: text)
    }

    /// A voice takes a second or more to load the first time it's used, so it loads now, before anyone is waiting.
    func prepare() {
        warm(synthesizer)
        warm(spare)
    }

    private func warm(_ target: AVSpeechSynthesizer) {
        guard let voice = voice(for: "Hello") else { return }
        let line = AVSpeechUtterance(string: "Hi.")
        line.voice = voice
        target.write(line) { _ in }
    }

    func speak(_ text: String) {
        queue.append(text)
        renderNext()
    }

    func endOfTurn() {
        turnEnded = true
        checkFinished()
    }

    private func renderNext() {
        guard !rendering, !queue.isEmpty else { return }
        rendering = true
        let text = queue.removeFirst()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice(for: text)
        let turn = generation
        synthesizer.write(utterance) { [weak self] output in
            guard let buffer = output as? AVAudioPCMBuffer else { return }
            let isEnd = buffer.frameLength == 0
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == turn else { return }
                    if isEnd {
                        self.rendering = false
                        self.renderNext()
                        self.checkFinished()
                        return
                    }
                    if !self.gotAudio {
                        self.gotAudio = true
                        self.onFirstAudio?()
                    }
                    self.audio.play(buffer)
                }
            }
        }
    }

    /// The right voice for the script: Devanagari goes to a Hindi voice. The rest goes to Indian English when the call
    /// is in Hinglish, else to the computer's own language, when there's a voice for it.
    static func voice(for text: String) -> AVSpeechSynthesisVoice? {
        if DictationCleanup.containsDevanagari(text), let hindi = best(language: "hi") { return hindi }
        let callLanguage = CallSettings.language
        let spokenLocale = callLanguage.meansHinglish ? "en-IN" : callLanguage.appleLocale
        return best(language: spokenLocale) ?? best(language: "en-IN") ?? SystemVoiceTTSClient.automaticallyChosenVoice()
    }

    private static func best(language: String) -> AVSpeechSynthesisVoice? {
        AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language) && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .max { $0.quality.rawValue < $1.quality.rawValue }
    }

    func audioDrained() {
        checkFinished()
    }

    private func checkFinished() {
        guard turnEnded, !rendering, queue.isEmpty, !audio.isVoicePlaying else { return }
        turnEnded = false
        gotAudio = false
        onFinished?()
    }

    func stopNow() {
        generation += 1
        synthesizer.stopSpeaking(at: .immediate)
        synthesizer = spare
        spare = AVSpeechSynthesizer()
        warm(spare)
        queue = []
        rendering = false
        turnEnded = false
        gotAudio = false
        audio.stopVoice()
    }

    func shutDown() {
        stopNow()
    }
}

/// TEST ONLY (`ownAccountVoiceCache`): Sarvam's audio for test lines kept in a folder, so before/after runs and every build
/// replay the same sound without paying for it again.
@MainActor
enum VoiceTestCache {
    static var folder: URL?
    static var firstAudioDelaySeconds = 0.3
    /// The 1.5 s close before any audio, as before 1 Dec, for a before/after on one build.
    static var usesTheOldFirstAudioWait = false
    /// New lines (a brain's replies) as a voice-shaped sound instead of Sarvam.
    static var fakesNewLines = false
    static var linesFromCache = 0
    /// Characters of test lines that went to Sarvam since the cache was turned on.
    static var charsSentToSarvam = 0
    static var linesSaved = 0

    static func file(for text: String) -> URL? {
        guard let folder else { return nil }
        let name = SpaceIdeology.hash(text.trimmingCharacters(in: .whitespacesAndNewlines)).prefix(24)
        return folder.appendingPathComponent("\(name).caf")
    }

    static func buffers(for text: String) -> [AVAudioPCMBuffer]? {
        guard let url = file(for: text), let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, buffer.frameLength > 0 else { return nil }
        return [buffer]
    }

    static func save(_ buffers: [AVAudioPCMBuffer], for text: String) {
        guard let url = file(for: text), let first = buffers.first, !FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let out = try? AVAudioFile(forWriting: url, settings: first.format.settings, commonFormat: first.format.commonFormat,
                                         interleaved: first.format.isInterleaved) else { return }
        for buffer in buffers { try? out.write(from: buffer) }
        linesSaved += 1
    }

    /// About 70 ms a letter of syllable-shaped noise at a voice's loudness.
    static func fake(for text: String) -> [AVAudioPCMBuffer]? {
        let rate = 24000.0
        let frames = Int(Double(text.count) * 0.07 * rate)
        guard frames > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)), let out = buffer.floatChannelData?[0] else { return nil }
        var index = 0
        while index < frames {
            let syllable = Int(Double.random(in: 0.12...0.22) * rate), gap = Int(Double.random(in: 0.03...0.07) * rate)
            let loud = Float(pow(10, Double.random(in: -24 ... -14) / 20)) * 1.7
            for offset in 0..<(syllable + gap) where index + offset < frames {
                out[index + offset] = offset < syllable ? Float.random(in: -1...1) * loud * sin(Float.pi * Float(offset) / Float(syllable)) : 0
            }
            index += syllable + gap
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        return [buffer]
    }
}
