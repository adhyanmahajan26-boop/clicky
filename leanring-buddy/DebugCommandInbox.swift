//
//  DebugCommandInbox.swift
//  leanring-buddy
//
//  Only when started with `--debug-inbox` (or in a Debug build). Lets tools (Tools/clickyctl.sh, the grounding eval, the
//  hard tests) drive the running app without touching the keyboard or mic: drop
//  `<id>.json` into ~/.clicky/debug-inbox and the reply appears as
//  `<id>.json` in ~/.clicky/debug-outbox. Only a fixed set of commands is
//  understood (no shell, no arbitrary code):
//
//    ping                     → exe, sha, pid, ax, screen, voiceEngine, handsFree
//    ask {text, speak=true}   → runs the full answer pipeline; replies at turn end
//    marks {tags}             → fresh capture, parse/map/draw the tags (legacy parser)
//    say {text}, stop, clear, reset, handsfree {on}, selftest {name}
//    wakeStatus               → wake word: armed, paused reason, restarts, wakes, false wakes,
//                               last wake latency, CPU % over the last minute (Clicky and the
//                               on-device speech service)
//    perfStatus               → idle-CPU guard: overlay/notch body evaluations, cursor-loop
//                               ticks and state writes per second (last 5 s), loop mode
//    wakeFeed {path}          → a WAV/CAF through the wake recognizer + matcher at real-time pace
//                               (no mic, no speaker): detections with times and latency
//    wakeFeedBatch {paths, locale?} → P8: each file through its own pipeline (locale "en-IN" / "en-US"
//                               or the live one): per-file detections, woke, and the wake rate
//    wakeFeedChain {path, locale?, dryRun=true} → P8: "hey theo, <cmd1>" … "<cmd2>" … "that's all"
//                               through recognizer + matcher + follow-up window; every command through
//                               the fast-path parser only (nothing executed): {wakes, wakeTurn,
//                               followUpCommands: [{text, recognized, parsed}], commands, endedBy}
//    voiceCommand {text, dryRun=true} → P8 fast path on text: {parsed: {action, …} | null, decision,
//                               reason, executed, outcome}; dryRun only parses and decides
//    voiceStatus              → P8 fast path: enabled, dictating, pending confirm, recent events
//    snap {target, marks}     → the [SNAP:…] path: target screen|window|marks, marks=true keeps
//                               Clicky's overlay in the shot; replies with the saved path
//    codeTask {task | json}   → runs a CodeTask through the CodeModeController
//                               (the review panel still needs a real click)
//    codeState                → Code mode's preflight, phase, review and recent events
//    codeStatus               → the current code task, its live progress (step, files
//                               changed, elapsed), the queue and the panel mode
//    codeToggle {on, transcript} → as if Claude said [CODEMODE:on|off] for that transcript
//    projectSend {transcript, speak=true} → the "send this to my project …" trigger + outbox
//                               write, as for a spoken transcript: {sent, id, path} or {sent:false, reason}
//    projectStatus            → the Agents dashboard's project tasks (phase, note, link) and the bridge's settings
//    voiceGallery             → the voice gallery's entries (number, id, engine, pitch, files, enabled) and the active one
//    voiceSelect {index | id} → chooses a gallery voice exactly like "Use this voice", without speaking
//    (codeTask also takes {frontWindow: {bundle, title, document, terminalCwd}} to stand
//     in for the front window when task.repo is "this")
//    board {path}             → a .jsonl board or a raw answer file, drawn and narrated as if Claude said it
//    boardCtl {action}        → next | back | replay | pause | export | close | state
//    axfind {bundle, role, title, nth, …} → frameCG [x,y,w,h] of another app's
//                               element from a plain AX walk (eval ground truth;
//                               see AXFindWalker for every field)
//    actionsStatus            → P7: the current action task (goal, steps with outcomes,
//                               tier decisions, pending confirm, phase) and the last one
//    actionsCancel {reason?}  → ends the current action task
//    actionsRun {steps, goal?, done=true, transcript?, dryRun=true}
//                             → a step list as if Claude sent it, on a fresh capture;
//                               dryRun returns every step's tier decision and facts
//                               without running anything
//    articleRead {scroll=false}  → P8: reads the front browser's article now (AX, or with
//                               scroll: true also the scroll + OCR fallback): {length, title,
//                               url, source AX|OCR, runs, milliseconds, preview}
//    notesStatus              → P8: notes panel visible, items, linked highlights (lines,
//                               method, source), dock side/frame, saved paths
//    notesSave                → P8: "save my notes" without speaking: {line, savedPaths}
//    axSetPosition {bundle, windowIndex|windowTitle, x, y [, w, h], dryRun?}
//                             → TEST ONLY: AXPosition/AXSize of a TextEdit or Notes
//                               window (CG top-left coords); dryRun lists the windows
//    axPerform {bundle, role, title, action: press|delete}
//                             → TEST ONLY: AXPress the first exact (role, title) in that
//                               app's front window, or Notes' Edit ▸ Delete; never types
//                               (both: TextEdit / Notes only; Safari and Clicky refused)
//
//    ownAccountStart {link?, handle?, browser?, output?, monitor?} → joins a Space as Vello on its own X account, as
//                               "Join a Space as Vello" does (the settings given are saved first; link opens in the bot's
//                               browser): {started, problem} and the call's status
//    ownAccountStop           → ends it
//    ownAccountNote {text}    → a standing instruction from the owner for the Space going on, added to each turn
//    ownAccountClip {words}   → TEST ONLY: takes these words as heard in the Space for the owner's clip (plays it if they match)
//    ownAccountClipPhrases {phrases?} → the phrases that play the owner's clips (a list like phrases.json; none: just read them)
//    ownAccountBrain {brain?, model?} → the Space's brain: "claude" or "local" (LM Studio model id), switched from the next turn
//    ownAccountIdeology {text?}  → writes the bot's ideology file (ideology.md); replies with its size and hash only, never its words
//    ownAccountStatus         → the call's status (uiCallStatus) with what the bot's browser tap heard, the voice's device
//                               and the speaker watcher's frames
//    ownAccountRecord {device, seconds=4, path?} → TEST ONLY: records an input device (BlackHole) and says how loud it was
//    ownAccountLook {path?}   → one frame of the speaker watcher now: rings, names (path: TEST ONLY, the frame as a PNG)
//
//  Replies are `{ok, result, error, turnDir}` written to `<id>.json.tmp` then
//  renamed, so a reader never sees a half-written file.
//


import AppKit
import ApplicationServices
import ClickyCore
import Foundation

@MainActor
final class DebugCommandInbox {
    private let companionManager: CompanionManager
    private let inboxDirectoryURL: URL
    private let outboxDirectoryURL: URL
    private var inboxDirectoryWatcher: DispatchSourceFileSystemObject?
    private var handledCommandIdentifiers: Set<String> = []

    init(companionManager: CompanionManager) {
        self.companionManager = companionManager
        let clickyDirectoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".clicky", isDirectory: true)
        inboxDirectoryURL = clickyDirectoryURL.appendingPathComponent("debug-inbox", isDirectory: true)
        outboxDirectoryURL = clickyDirectoryURL.appendingPathComponent("debug-outbox", isDirectory: true)
    }

    func start() {
        for directoryURL in [inboxDirectoryURL, outboxDirectoryURL] {
            try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
        }

        let inboxFileDescriptor = open(inboxDirectoryURL.path, O_EVTONLY)
        guard inboxFileDescriptor >= 0 else {
            print("⚠️ DebugCommandInbox: couldn't watch \(inboxDirectoryURL.path)")
            return
        }
        let inboxDirectoryWatcher = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: inboxFileDescriptor,
            eventMask: [.write, .rename],
            queue: .main
        )
        inboxDirectoryWatcher.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.scanInbox()
            }
        }
        inboxDirectoryWatcher.setCancelHandler {
            close(inboxFileDescriptor)
        }
        inboxDirectoryWatcher.resume()
        self.inboxDirectoryWatcher = inboxDirectoryWatcher

        // Commands written before the app launched are answered too.
        scanInbox()
        print("🧪 DebugCommandInbox: watching \(inboxDirectoryURL.path)")
    }

    // MARK: - Inbox

    /// Picks up every `<id>.json` (never `.tmp` files still being written),
    /// handles each id once, and deletes the request.
    private func scanInbox() {
        guard let inboxFileNames = try? FileManager.default.contentsOfDirectory(atPath: inboxDirectoryURL.path) else { return }

        for inboxFileName in inboxFileNames {
            guard inboxFileName.range(of: #"^[A-Za-z0-9_-]+\.json$"#, options: .regularExpression) != nil else { continue }
            let commandIdentifier = String(inboxFileName.dropLast(".json".count))
            guard !handledCommandIdentifiers.contains(commandIdentifier) else { continue }
            handledCommandIdentifiers.insert(commandIdentifier)

            let requestFileURL = inboxDirectoryURL.appendingPathComponent(inboxFileName)
            let requestData = try? Data(contentsOf: requestFileURL)
            try? FileManager.default.removeItem(at: requestFileURL)

            guard let requestData,
                  let commandObject = try? JSONSerialization.jsonObject(with: requestData) as? [String: Any],
                  let commandName = commandObject["cmd"] as? String else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "invalid request: expected a JSON object with \"cmd\"")
                continue
            }

            handleCommand(commandName: commandName, commandObject: commandObject, commandIdentifier: commandIdentifier)
        }
    }

    private func reply(commandIdentifier: String, isSuccess: Bool, result: Any?, errorMessage: String?, turnDirectoryURL: URL? = nil) {
        var replyObject: [String: Any] = ["ok": isSuccess]
        replyObject["result"] = result ?? NSNull()
        replyObject["error"] = errorMessage ?? NSNull()
        replyObject["turnDir"] = turnDirectoryURL?.path ?? NSNull()

        guard JSONSerialization.isValidJSONObject(replyObject),
              let replyData = try? JSONSerialization.data(withJSONObject: replyObject, options: [.sortedKeys]) else {
            print("⚠️ DebugCommandInbox: reply for \(commandIdentifier) isn't valid JSON")
            return
        }
        let temporaryReplyURL = outboxDirectoryURL.appendingPathComponent("\(commandIdentifier).json.tmp")
        let finalReplyURL = outboxDirectoryURL.appendingPathComponent("\(commandIdentifier).json")
        do {
            try replyData.write(to: temporaryReplyURL)
            try? FileManager.default.removeItem(at: finalReplyURL)
            try FileManager.default.moveItem(at: temporaryReplyURL, to: finalReplyURL)
        } catch {
            print("⚠️ DebugCommandInbox: couldn't write reply \(commandIdentifier): \(error)")
        }
    }

    // MARK: - Commands

    private func handleCommand(commandName: String, commandObject: [String: Any], commandIdentifier: String) {
        switch commandName {
        case "updateCheck":
            Task {
                await self.companionManager.updateController.check()
                let state = self.companionManager.updateController.state
                self.reply(commandIdentifier: commandIdentifier, isSuccess: true,
                           result: ["state": "\(state)", "currentBuild": self.companionManager.updateController.currentBuild], errorMessage: nil)
            }

        case "updateInstall":
            // Downloads, verifies and relaunches into the new build (this process quits).
            reply(commandIdentifier: commandIdentifier, isSuccess: companionManager.updateController.availableRelease != nil,
                  result: ["state": "\(companionManager.updateController.state)"], errorMessage: nil)
            companionManager.updateController.installAvailableUpdate()

        case "closeTabs":
            // Tests: {titles:[…]} closes the eval's own pages; {} closes the tabs Clicky opened.
            let titles = commandObject["titles"] as? [String] ?? []
            let closed = titles.isEmpty ? BrowserTabTracker.shared.closeTracked() : BrowserTabTracker.shared.closeTabs(titleContaining: titles)
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["closed": closed], errorMessage: nil)

        case "tabsStatus":
            reply(commandIdentifier: commandIdentifier, isSuccess: true,
                  result: ["tracked": BrowserTabTracker.shared.trackedTabs.map(\.title),
                           "chromeTabs": NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first.map {
                               BrowserTabTracker.tabs(processIdentifier: $0.processIdentifier).compactMap { TypeForMeAccessibility.stringAttribute(kAXTitleAttribute, of: $0) }
                           } ?? []], errorMessage: nil)

        case "testMute":
            // {on: true|false}: every voice is silent (captions still pace) while the hard tests run.
            let realVoice = commandObject["realVoice"] as? Bool ?? false
            CompanionSpeechOutput.isZeroVolumeForTests = (commandObject["on"] as? Bool ?? true) && realVoice
            CompanionSpeechOutput.isMutedForTests = (commandObject["on"] as? Bool ?? true) && !realVoice
            if CompanionSpeechOutput.isMutedForTests { companionManager.speechOutputClient.activeCoordinator?.bargeIn(.newQuestion) }
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["muted": CompanionSpeechOutput.isMutedForTests], errorMessage: nil)

        case "t3Install":
            let outcome = ClaudiaT3Integration.install()
            reply(commandIdentifier: commandIdentifier, isSuccess: outcome.succeeded, result: ["lines": outcome.lines], errorMessage: nil)

        case "moveToClaudiaScreen":
            // Demo recordings: an app's front window goes to Claudia's screen.
            let bundleIdentifier = commandObject["bundleId"] as? String ?? ""
            ClaudiaScreen.moveFrontWindow(of: NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first)
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: nil, errorMessage: nil)

        case "axPressTitled":
            // Demo recordings only: presses the first element in an app's front window whose title or
            // description is exactly `title` (Electron apps get AXManualAccessibility first).
            guard let bundleIdentifier = commandObject["bundleId"] as? String, let title = commandObject["title"] as? String,
                  let application = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "axPressTitled needs a running bundleId and a title")
                return
            }
            let applicationElement = AXUIElementCreateApplication(application.processIdentifier)
            AXUIElementSetAttributeValue(applicationElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            Task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                var queue = TypeForMeAccessibility.elementArrayAttribute(kAXWindowsAttribute, of: applicationElement)
                var visited = 0
                var pressed = false
                while !queue.isEmpty, visited < 20_000, !pressed {
                    let element = queue.removeFirst()
                    visited += 1
                    let labels = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { TypeForMeAccessibility.stringAttribute($0, of: element) }
                    if labels.contains(where: { $0.trimmingCharacters(in: .whitespaces) == title }) {
                        pressed = AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
                        if pressed { break }
                    }
                    queue.append(contentsOf: TypeForMeAccessibility.elementArrayAttribute(kAXChildrenAttribute, of: element))
                }
                reply(commandIdentifier: commandIdentifier, isSuccess: pressed, result: ["visited": visited], errorMessage: pressed ? nil : "no element titled \(title)")
            }

        case "showSetup":
            SetupWindowController.show(companionManager: companionManager) {}
            if let section = commandObject["section"] as? Int { SetupWindowController.scroll(toSection: section) }
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: nil, errorMessage: nil)

        case "showPanel":
            NotificationCenter.default.post(name: .theoShowPanel, object: nil)
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: nil, errorMessage: nil)

        case "showGuide":
            // {step?: 0 welcome … 6 done}
            let step = (commandObject["step"] as? Int).flatMap(SetupGuideModel.Step.init(rawValue:))
            SetupGuideWindowController.show(companionManager: companionManager, step: step)
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: nil, errorMessage: nil)

        case "hideGuide":
            SetupGuideWindowController.close()
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: nil, errorMessage: nil)

        case "hideSetup":
            SetupWindowController.hide()
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: nil, errorMessage: nil)

        case "sparkTest":
            // The same as Setup's "Test the spark": spin plus three orbiting helpers for 6 s.
            let simulatedSource = companionManager.simulatedCompanionActivitySource
            companionManager.showOverlayForSparkTest()
            simulatedSource.setSimulatedCoordinatorThinking(true)
            simulatedSource.setSimulatedWorkingWorkerCount(3)
            Task {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                simulatedSource.setSimulatedWorkingWorkerCount(0)
                simulatedSource.setSimulatedCoordinatorThinking(false)
            }
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["workers": 3], errorMessage: nil)

        case "ownAccountStart":
            let defaults = UserDefaults.standard
            if let handle = commandObject["handle"] as? String { defaults.set(handle, forKey: XAccountSettings.handleKey) }
            if let displayName = commandObject["displayName"] as? String { defaults.set(displayName, forKey: XAccountSettings.displayNameKey) }
            if let boss = commandObject["boss"] as? String { defaults.set(boss, forKey: XAccountSettings.bossKey) }
            if let tone = commandObject["tone"] as? String, let picked = SpaceTone(rawValue: tone) {
                XAccountSettings.setTone(picked, custom: commandObject["toneCustom"] as? String ?? "")
            }
            if let stance = commandObject["stance"] as? String, let picked = SpaceStance(rawValue: stance) {
                XAccountSettings.setStance(picked, target: commandObject["stanceTarget"] as? String ?? "")
            }
            if let browser = commandObject["browser"] as? String { defaults.set(browser, forKey: XAccountSettings.browserKey) }
            if let output = commandObject["output"] as? String {
                // A device's name or its unique id.
                let uid = AudioDevices.outputs().first { $0.uid == output || $0.name == output }?.uid ?? output
                defaults.set(uid, forKey: XAccountSettings.outputDeviceKey)
            }
            if let monitor = commandObject["monitor"] as? Bool { defaults.set(monitor, forKey: XAccountSettings.monitorKey) }
            // TEST ONLY: no ears at all (no Sarvam listening), for offline tests that feed words with ownAccountHearText.
            TheoCallSession.startsWithoutEarsForTest = TheoProfile.isTest && (commandObject["noEars"] as? Bool ?? false)
            let link = (commandObject["link"] as? String).flatMap { XAccountSettings.spaceLink(from: $0) }
            let problem = TheoCallController.joinSpace(link: link, activates: false)
            reply(commandIdentifier: commandIdentifier, isSuccess: problem == nil,
                  result: ["started": problem == nil, "problem": problem ?? "", "status": TheoCallController.session?.report() ?? [:]], errorMessage: problem)
        case "ownAccountHearText":
            // {text, speaker?}: words taken as heard in the Space from that speaker, no audio or ears. Test use.
            guard let session = TheoCallController.session, session.isOwnAccount, let text = commandObject["text"] as? String else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "Needs a Space call and text.")
                return
            }
            session.hearTextForTest(text, speaker: commandObject["speaker"] as? String)
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["heard": true], errorMessage: nil)
        case "ownAccountStop":
            let wasOwnAccount = TheoCallController.session?.isOwnAccount == true
            if wasOwnAccount { TheoCallController.end() }
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["ended": wasOwnAccount], errorMessage: nil)
        case "sarvamCloneTest":
            // {clip, name, language, removeNoise=true, lines[], outDir}: the owner's clone test. Makes ONE voice from the
            // clip (or uses the one already saved), then writes each line spoken in it to outDir. Nothing is played.
            guard let clip = commandObject["clip"] as? String, let name = commandObject["name"] as? String,
                  let lines = commandObject["lines"] as? [String], let outDir = commandObject["outDir"] as? String,
                  !lines.isEmpty, lines.count <= 3, lines.joined().count < 400 else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "Needs clip, name, outDir and 1-3 lines under 400 characters.")
                return
            }
            guard let key = ProviderKeychain.get("sarvam") else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "No Sarvam key.")
                return
            }
            let language = commandObject["language"] as? String ?? "hi-IN"
            let removeNoise = commandObject["removeNoise"] as? Bool ?? true
            Task { @MainActor in
                var result: [String: Any] = [:]
                do {
                    let voiceID: String
                    if let saved = SarvamCloneStore.voiceID(named: name) {
                        voiceID = saved
                        result["voiceCreated"] = false
                    } else {
                        let started = Date()
                        let made = try await SarvamVoiceClone.create(clip: URL(fileURLWithPath: clip), name: name, language: language,
                                                                     removeNoise: removeNoise, key: key)
                        try SarvamCloneStore.save(voiceID: made.voiceID, name: name)
                        voiceID = made.voiceID
                        result["voiceCreated"] = true
                        result["createSeconds"] = Date().timeIntervalSince(started)
                    }
                    var files: [[String: Any]] = []
                    for (index, line) in lines.enumerated() {
                        let started = Date()
                        let audio = try await SarvamVoiceClone.speak(line, voiceID: voiceID, key: key)
                        let out = URL(fileURLWithPath: outDir).appendingPathComponent("sc-\(index + 1).wav")
                        try audio.write(to: out)
                        files.append(["file": out.path, "bytes": audio.count, "seconds": Date().timeIntervalSince(started), "characters": line.count])
                    }
                    result["lines"] = files
                    reply(commandIdentifier: commandIdentifier, isSuccess: true, result: result, errorMessage: nil)
                } catch {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: result, errorMessage: "\(error)")
                }
            }
        case "personaList":
            // The Space bot's personas (files in VelloXSpace/personas) and which one is on.
            let personas = SpacePersonaStore.all().map { persona -> [String: Any] in
                ["id": persona.id, "name": persona.name, "triggers": persona.triggers,
                 "voice": persona.voice.map { $0.cloneID != nil ? "cloned voice" : ($0.speaker ?? $0.engine) } ?? "the Space's own"]
            }
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["active": SpacePersonaStore.activeID, "personas": personas], errorMessage: nil)
        case "personaDryRun":
            // {id, questions[]}: a persona's replies as text only, built like a Space turn (the Space bot's prompt, the
            // standing note, the persona's lines, the ideology when the persona keeps it) in a fresh Claude conversation.
            // No Space, no voice, no Sarvam. Test use.
            guard let id = commandObject["id"] as? String, let persona = SpacePersonaStore.all().first(where: { $0.id == id }),
                  let questions = commandObject["questions"] as? [String], (1...6).contains(questions.count) else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "Needs a persona id and 1-6 questions.")
                return
            }
            Task { @MainActor in
                let setup = XAccountSettings.setup()
                let bot = BotsStore.shared.ensureXSpaceBot()
                let prompt = CallPrompt.ownAccount(bot: bot, handle: setup.handle, usesSarvamVoice: true, language: .auto)
                let brain = ConversationBrains.make(model: ClickyModels.sonnet, systemPrompt: prompt, promptFileName: "persona-dry-run-prompt.txt",
                                                    effort: "low")
                do { try brain.start() } catch {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "\(error)")
                    return
                }
                let noteFile = SpacePersonaStore.folder.deletingLastPathComponent().appendingPathComponent("dashboard/note.txt")
                let note = (try? String(contentsOf: noteFile, encoding: .utf8)).flatMap { $0.isEmpty ? nil : CallOwnAccount.standingNote($0, owner: BotPrompts.ownerName) }
                var replies: [[String: Any]] = []
                for question in questions {
                    var message = CallOwnAccount.message(lines: [CallGroupMode.HeardLine(isOwner: false, text: question, speaker: "Someone")],
                                                         handle: setup.handle, botName: bot.name, isAddressed: true, passesInARow: 0,
                                                         onStage: [], bossNames: setup.bossNames, owner: BotPrompts.ownerName)
                    for line in persona.turnLines(standingNote: note, stance: XAccountSettings.stance.instruction(target: XAccountSettings.stanceTarget),
                                                  tone: XAccountSettings.tone.instruction(custom: XAccountSettings.toneCustom)) {
                        message += "\n" + line
                    }
                    if persona.usesIdeology, let ideology = SpaceIdeology.note(XAccountSettings.ideology(), owner: BotPrompts.ownerName) {
                        message += "\n" + ideology
                    }
                    let started = Date()
                    let answer: String = await withCheckedContinuation { continuation in
                        brain.send(message, images: [], onDelta: { _ in }, onDone: { result in
                            switch result {
                            case .success(let text): continuation.resume(returning: text)
                            case .failure(let error): continuation.resume(returning: "(error: \(error.localizedDescription))")
                            }
                        })
                    }
                    replies.append(["question": question, "reply": answer, "seconds": Date().timeIntervalSince(started)])
                }
                brain.stop()
                reply(commandIdentifier: commandIdentifier, isSuccess: true,
                      result: ["persona": persona.id, "usedIdeology": persona.usesIdeology, "usedNote": persona.usesNote,
                               "englishOnly": persona.speaksEnglishOnly, "replies": replies], errorMessage: nil)
            }
        case "personaSet":
            // {id}: switches the persona, in a Space on now from its next turn and line.
            guard let id = commandObject["id"] as? String, SpacePersonaStore.all().contains(where: { $0.id == id }) else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "No such persona.")
                return
            }
            if let session = TheoCallController.session, session.isOwnAccount {
                session.switchPersona(to: id, why: "the dashboard")
            } else {
                SpacePersonaStore.setActive(id)
            }
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["active": SpacePersonaStore.activeID], errorMessage: nil)
        case "ownAccountProbe":
            // {browser, seconds=5, method: processTap|screenCapture}: hears that browser for a few seconds with no call, and
            // says what it matched and how loud it was. For telling which way hears Chromium's helper process.
            guard let browser = commandObject["browser"] as? String else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "Needs browser.")
                return
            }
            let seconds = min(max(commandObject["seconds"] as? Double ?? 5, 1), 20)
            let appPath = XAccountSettings.appURL(bundleID: browser)?.path
            Task { @MainActor in
                var result: [String: Any] = ["method": commandObject["method"] as? String ?? "screenCapture",
                                             "audioCapturePermission": AudioCapturePermission.isGranted.map { $0 ? "granted" : "refused" } ?? "unknown"]
                if commandObject["method"] as? String == "processTap" {
                    let tap = BotBrowserAudioTap(browserBundleID: browser, browserAppPath: appPath)
                    result["matchedProcesses"] = BotBrowserAudioTap.audioProcesses().filter {
                        BotBrowserChoice.processBelongs(processBundleID: $0.bundleID, processPath: $0.path, browserBundleID: browser, browserAppPath: appPath)
                    }.map { "\($0.bundleID ?? "?") \($0.path ?? "")" }
                    tap.start()
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    result["buffers"] = tap.buffersHeard
                    result["loudestDecibels"] = tap.loudestDecibels
                    result["tapped"] = tap.tappedProcessNames
                    result["error"] = tap.lastError ?? ""
                    tap.stop()
                } else {
                    let screenAudio = BotBrowserScreenAudio(browserBundleID: browser, browserAppPath: appPath)
                    await screenAudio.start()
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    result["buffers"] = screenAudio.buffersHeard
                    result["loudestDecibels"] = screenAudio.loudestDecibels
                    result["apps"] = screenAudio.capturedAppNames
                    result["error"] = screenAudio.lastError ?? ""
                    screenAudio.stop()
                }
                self.reply(commandIdentifier: commandIdentifier, isSuccess: true, result: result, errorMessage: nil)
            }
        case "ownAccountTee":
            // TEST ONLY {path}: the voice's audio also written to this file ("" stops).
            guard TheoProfile.isTest, let session = TheoCallController.session, session.isOwnAccount else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "Test profile and a Space only.")
                return
            }
            let path = commandObject["path"] as? String ?? ""
            session.teeVoiceForTest(to: path.isEmpty ? nil : URL(fileURLWithPath: path))
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["tee": path], errorMessage: nil)
        case "ownAccountVoiceCache":
            // TEST ONLY {path ("" off), firstAudioDelay (s), oldWait, fake}: Sarvam's audio for test lines kept in that folder
            // and replayed after that delay instead of paying for it again; oldWait: the voice closes 1.5 s after the end of
            // the turn with no audio yet, as before 1 Dec; fake: a brain's new lines are a voice-shaped sound, not Sarvam.
            guard TheoProfile.isTest else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "Test profile only.")
                return
            }
            let path = commandObject["path"] as? String ?? ""
            VoiceTestCache.folder = path.isEmpty ? nil : URL(fileURLWithPath: path)
            VoiceTestCache.firstAudioDelaySeconds = min(max(commandObject["firstAudioDelay"] as? Double ?? 0.3, 0), 10)
            VoiceTestCache.usesTheOldFirstAudioWait = commandObject["oldWait"] as? Bool ?? false
            VoiceTestCache.fakesNewLines = commandObject["fake"] as? Bool ?? false
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: [
                "path": path, "fromCache": VoiceTestCache.linesFromCache, "saved": VoiceTestCache.linesSaved,
                "charsSentToSarvam": VoiceTestCache.charsSentToSarvam], errorMessage: nil)
        case "ownAccountListen":
            // {on}: Listen mode in the Space, now (it's also the dashboard's setting, read each turn).
            guard let on = commandObject["on"] as? Bool else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "Needs on.")
                return
            }
            if let session = TheoCallController.session, session.isOwnAccount {
                session.setSpaceListenMode(on, why: "the dashboard")
            } else {
                XAccountSettings.listenMode = on
            }
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["listenMode": XAccountSettings.listenMode], errorMessage: nil)
        case "ownAccountVoiceDrop":
            // TEST ONLY: Sarvam's voice connection drops now, as if reset by the other end.
            guard TheoProfile.isTest, let session = TheoCallController.session, session.isOwnAccount else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "Test profile and a Space only.")
                return
            }
            session.dropVoiceConnectionForTest()
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["dropped": true], errorMessage: nil)
        case "ownAccountEchoTest":
            // TEST ONLY {delay (s, omit to stop), down (dB, default 12)}: the Space's audio becomes the bot's own voice coming
            // back that much later and quieter, plus room noise, as a phone in the Space playing it would. fixOff: the echo
            // counts as someone talking, as before 1 Dec.
            guard TheoProfile.isTest, let session = TheoCallController.session, session.isOwnAccount else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "Test profile and a Space only.")
                return
            }
            if let talk = commandObject["talk"] as? Double {
                // {talk: seconds}: someone else talking in the Space from now (the echo test must be on).
                session.echoTestTalkForTest(seconds: min(max(talk, 0), 60))
                reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["talk": talk], errorMessage: nil)
                return
            }
            let delay = commandObject["delay"] as? Double
            session.echoTestForTest(delaySeconds: delay.map { min(max($0, 0), 1.5) }, downDecibels: commandObject["down"] as? Double ?? 12,
                                     fixOff: commandObject["fixOff"] as? Bool ?? false)
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["delay": delay ?? -1], errorMessage: nil)
        case "ownAccountSay":
            // TEST ONLY {text}: said in the Space through the reply's own path (sentences, clean-up, the floor rules).
            guard TheoProfile.isTest, let session = TheoCallController.session, session.isOwnAccount, let text = commandObject["text"] as? String else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "Test profile, a Space and text only.")
                return
            }
            session.sayInTheSpaceForTest(text)
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["said": text], errorMessage: nil)
        case "ownAccountClip":
            // TEST ONLY {words}: the words as if heard in the Space, through the clip's own path (match, cooldown, quiet, play).
            guard TheoProfile.isTest, let session = TheoCallController.session, session.isOwnAccount, let words = commandObject["words"] as? String else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "Test profile, a Space and words only.")
                return
            }
            let taken = session.clipForTest(words: words)
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["taken": taken], errorMessage: nil)
        case "ownAccountClipPhrases":
            // {phrases?}: the list of phrases that play the owner's clips, saved to phrases.json in the clips folder and
            // used from the next words heard. Without phrases, the list in effect.
            if let entries = commandObject["phrases"] {
                guard let data = try? JSONSerialization.data(withJSONObject: entries), let phrases = SpaceClipPhrase.list(fromJSON: data), !phrases.isEmpty else {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "No phrase could be read.")
                    return
                }
                do { try XAccountSettings.saveClipPhrases(phrases) } catch {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: error.localizedDescription)
                    return
                }
            }
            let phrases = XAccountSettings.clipPhrases()
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: [
                "file": XAccountSettings.clipPhrasesFile.path,
                "phrases": phrases.map { ["name": $0.name, "clip": $0.clip, "words": $0.words.map { $0.sorted() },
                                          "found": XAccountSettings.clipFile(named: $0.clip) != nil] as [String: Any] },
            ], errorMessage: nil)
        case "ownAccountBrain":
            // {brain?, model?}: "claude" or "local", and the local model's LM Studio id; a Space going on switches at once.
            if let choice = commandObject["brain"] as? String {
                guard ["claude", "local"].contains(choice) else {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "brain is \"claude\" or \"local\".")
                    return
                }
                UserDefaults.standard.set(choice, forKey: XAccountSettings.brainKey)
            }
            if let model = commandObject["model"] as? String { UserDefaults.standard.set(model, forKey: XAccountSettings.localModelKey) }
            if commandObject["brain"] != nil || commandObject["model"] != nil { TheoCallController.session?.switchSpaceBrain() }
            reply(commandIdentifier: commandIdentifier, isSuccess: true,
                  result: TheoCallController.session?.spaceBrainReport ?? ["brain": XAccountSettings.brain, "localModel": XAccountSettings.localModel],
                  errorMessage: nil)
        case "ownAccountIdeology":
            // {text?}: the bot's ideology file, written (read on the bot's next turn), or just read.
            if let text = commandObject["text"] as? String {
                do { try XAccountSettings.saveIdeology(text) } catch {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: error.localizedDescription)
                    return
                }
            }
            // The owner's ideology is private: only its size and a hash ever leave the app, never its words.
            let text = XAccountSettings.ideology()
            reply(commandIdentifier: commandIdentifier, isSuccess: true,
                  result: ["file": XAccountSettings.ideologyFile.path, "bytes": text.utf8.count, "sha256": SpaceIdeology.hash(text),
                           "charsForTheBot": SpaceIdeology.cleaned(text).count], errorMessage: nil)
        case "ownAccountNote":
            // {text}: a standing instruction from the owner for the Space going on now, added to each of its turns ("" clears it).
            guard let session = TheoCallController.session, session.isOwnAccount else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "No Space on the X account is going.")
                return
            }
            let text = (commandObject["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            session.spaceNote = text.isEmpty ? nil : text
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["note": session.spaceNote ?? ""], errorMessage: nil)
        case "ownAccountStatus":
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: TheoCallController.session?.report() ?? [:], errorMessage: nil)
        case "ownAccountLook":
            guard let session = TheoCallController.session, session.isOwnAccount else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "No Space on Vello's own account is going.")
                return
            }
            Task { @MainActor in
                let report = await session.lookForSpeakerNow(savingTo: (commandObject["path"] as? String).map { URL(fileURLWithPath: $0) })
                self.reply(commandIdentifier: commandIdentifier, isSuccess: true, result: report, errorMessage: nil)
            }
        case "ownAccountRecord":
            guard TheoProfile.isTest || CommandLine.arguments.contains("--debug-inbox"), let device = commandObject["device"] as? String else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "Needs device.")
                return
            }
            let seconds = min(max(commandObject["seconds"] as? Double ?? 4, 0.5), 20)
            let path = (commandObject["path"] as? String).map { URL(fileURLWithPath: $0) }
            Task { @MainActor in
                let result = await DeviceInputCheck.record(deviceUID: device, seconds: seconds, saveTo: path)
                self.reply(commandIdentifier: commandIdentifier, isSuccess: result["error"] == nil, result: result, errorMessage: result["error"] as? String)
            }
        case "ping":
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: pingResult(), errorMessage: nil)

        case "ask":
            guard let questionText = commandObject["text"] as? String, !questionText.isEmpty else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "ask needs \"text\"")
                return
            }
            let speaksResponse = commandObject["speak"] as? Bool ?? true
            // prewarmMs simulates holding the hotkey that long before key-up.
            if let prewarmMilliseconds = commandObject["prewarmMs"] as? Int, prewarmMilliseconds > 0 {
                companionManager.groundingCoordinator.prewarm()
                Task {
                    try? await Task.sleep(nanoseconds: UInt64(prewarmMilliseconds) * 1_000_000)
                    self.startAsk(questionText: questionText, speaksResponse: speaksResponse, commandIdentifier: commandIdentifier)
                }
            } else {
                startAsk(questionText: questionText, speaksResponse: speaksResponse, commandIdentifier: commandIdentifier)
            }

        case "marks":
            guard let tagText = commandObject["tags"] as? String else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "marks needs \"tags\"")
                return
            }
            Task {
                do {
                    let markResult = try await self.presentTagsOnFreshCapture(tagText: tagText, transcript: "debug marks")
                    self.reply(commandIdentifier: commandIdentifier, isSuccess: true, result: markResult.tags, errorMessage: nil, turnDirectoryURL: markResult.turnDirectoryURL)
                } catch {
                    self.reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: String(describing: error))
                }
            }

        case "markState":
            // Where each live mark is right now (tracking checks).
            let markObjects: [[String: Any]] = companionManager.markController.marks.map { mark in
                ["rectCG": [mark.rectCG.minX, mark.rectCG.minY, mark.rectCG.width, mark.rectCG.height],
                 "hidden": mark.isHidden, "opacity": mark.opacity, "source": mark.source.rawValue,
                 "tracked": mark.ax != nil, "label": mark.originalLabel ?? NSNull()]
            }
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: markObjects, errorMessage: nil)

        case "snap":
            guard let targetName = commandObject["target"] as? String, let snapshotTarget = SnapshotTarget(rawValue: targetName),
                  snapshotTarget != .board else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "snap needs \"target\": screen, window or marks (a board is saved with boardCtl export)")
                return
            }
            let includesClickyOverlay = commandObject["marks"] as? Bool ?? false
            let snapshotRequest = SnapshotRequest(target: snapshotTarget, includesClickyOverlay: includesClickyOverlay)
            let markRectsCG = companionManager.markController.marks.map(\.rectCG)
            let turnRecordForSnap = TurnLogger.beginTurn(transcript: "debug snap \(targetName)\(includesClickyOverlay ? "+marks" : "")", keyUpDate: Date())
            Task {
                do {
                    let snapshotResult = try await SnapshotCapture.capture(request: snapshotRequest, markRectsCG: markRectsCG)
                    turnRecordForSnap?.recordSnapshot(snapshotResult)
                    if let turnRecordForSnap { TurnLogger.finishTurn(turnRecordForSnap) }
                    let snapResult: [String: Any] = [
                        "path": snapshotResult.fileURL.path,
                        "target": snapshotResult.target.rawValue,
                        "includesClickyOverlay": snapshotResult.includesClickyOverlay,
                        "width": snapshotResult.pixelWidth,
                        "height": snapshotResult.pixelHeight,
                    ]
                    self.reply(commandIdentifier: commandIdentifier, isSuccess: true, result: snapResult, errorMessage: nil, turnDirectoryURL: turnRecordForSnap?.turnDirectoryURL)
                } catch {
                    self.reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: error.localizedDescription)
                }
            }

        case "bargeIn":
            // Barge-in exactly as a trigger would (escape | pushToTalk | voiceCommand).
            let trigger = SpeechCoordinator.BargeInTrigger(rawValue: commandObject["trigger"] as? String ?? "") ?? .voiceCommand
            let wasSpeaking = companionManager.speechOutputClient.activeCoordinator?.isSpeaking ?? false
            if trigger == .escape { companionManager.handleEscapeKeyPressedForDebug() } else { companionManager.speechOutputClient.activeCoordinator?.bargeIn(trigger) }
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["wasSpeaking": wasSpeaking], errorMessage: nil)

        case "heard":
            // Words the open mic heard while Clicky talks (EchoGuard decides).
            let heardText = commandObject["text"] as? String ?? ""
            let accepted = companionManager.speechOutputClient.activeCoordinator?.heardWhileSpeaking(heardText) ?? false
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["bargedIn": accepted], errorMessage: nil)

        case "speechState":
            let caption = companionManager.captionState
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: [
                "isPlaying": companionManager.speechOutputClient.isPlaying,
                "isSpeaking": companionManager.speechOutputClient.activeCoordinator?.isSpeaking ?? false,
                "captionVisible": caption.isVisible,
                "captionFrozen": caption.isFrozen,
                "captionCurrent": caption.current?.display ?? NSNull(),
                "captionRevealed": caption.revealedDisplayCharacters,
                "captionLegend": caption.markLegend.map { "\($0.number) \($0.text)" },
                "lastHistory": companionManager.lastHistoryEntryForDebug ?? NSNull()
            ], errorMessage: nil)

        case "ttsToFile":
            // The app's real Qwen request (model, reference clip, lexicon) → WAV files; no playback.
            let texts = commandObject["texts"] as? [String] ?? []
            let directoryPath = ((commandObject["dir"] as? String) ?? "~/Library/Logs/Clicky/tts-check") as NSString
            let directoryURL = URL(fileURLWithPath: directoryPath.expandingTildeInPath, isDirectory: true)
            Task {
                try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
                let client = self.companionManager.speechOutputClient.qwenLocalVoiceClient
                var written: [[String: Any]] = []
                for (index, text) in texts.enumerated() {
                    let start = Date()
                    do {
                        let audioData = try await client.synthesizeSpeech(for: text)
                        let fileURL = directoryURL.appendingPathComponent("app-\(index + 1).wav")
                        try audioData.write(to: fileURL)
                        written.append(["path": fileURL.path, "ms": (Date().timeIntervalSince(start) * 1000).rounded()])
                    } catch {
                        written.append(["error": String(describing: error)])
                    }
                }
                self.reply(commandIdentifier: commandIdentifier, isSuccess: true, result: [
                    "model": client.modelIdentifier, "usesReferenceClip": client.referenceClipBase64 != nil, "files": written
                ], errorMessage: nil)
            }

        case "say":
            let sayText = commandObject["text"] as? String ?? ""
            Task {
                do {
                    try await self.companionManager.speechOutputClient.speakText(sayText)
                    self.reply(
                        commandIdentifier: commandIdentifier,
                        isSuccess: true,
                        result: ["engine": self.companionManager.speechOutputClient.lastSpeechEngineName ?? "none"],
                        errorMessage: nil
                    )
                } catch {
                    self.reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: String(describing: error))
                }
            }

        case "stop":
            companionManager.stopBuddySpeechAndCancelResponse()
            companionManager.endHandsFreeSession()
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: nil, errorMessage: nil)

        case "reset":
            companionManager.resetConversation()
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: nil, errorMessage: nil)

        case "clear":
            companionManager.clearLiveScreenMarks()
            companionManager.clearDetectedElementLocation()
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: nil, errorMessage: nil)

        case "handsfree":
            let shouldBeOn = commandObject["on"] as? Bool ?? false
            if shouldBeOn {
                companionManager.startHandsFreeSession()
            } else {
                companionManager.endHandsFreeSession()
            }
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["handsFree": companionManager.isHandsFreeSessionActive], errorMessage: nil)

        case "perfStatus":
            // Idle-CPU guard: per-second rates over the last 5 s of overlay /
            // notch body evaluations, cursor-loop ticks and state writes, plus
            // the cursor loop's mode. Pointer still + nothing animating should
            // read ~10 ticks/s (idle poll) and ~0 for everything else.
            var perfResult = OverlayPerfMonitor.shared.snapshot()
            let cursorLoopStatus = CursorFollowDriver.shared.statusSnapshot()
            perfResult["cursorLoop"] = cursorLoopStatus
            perfResult["frameLoopRunning"] = CursorFollowDriver.shared.isRunning && CursorFollowDriver.shared.mode == .fast
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: perfResult, errorMessage: nil)

        case "handSigns":
            // Hand signs: state, on / off, a mode, or a sign as if the camera had seen it held ({action: sign, sign: "thumbsUp"}).
            // Spell to text: {action: spell, text, send?} sets the spelled text (and sends it), {action: alphabet, alphabet: asl|isl},
            // {action: destination, destination: vello|pointerAssistant|frontApp}, {action: teach, label} (camera on), {action: forget, label}.
            // Sign to text: {action: mode, mode: signs}, {action: language, language: asl|isl}, {action: signsDestination,
            // destination}, {action: signsState} (the line, each token and its alternatives, the models found or missing,
            // frames a second seen), in a test profile only {action: spellFeed, path, width?, height?, seconds?} (ISL Spell to
            // text with SignSpellISL: a landmark clip's first frame held to the letter model), and, in a test profile only, {action: signsFeed, path, fps?, width?, height?}: a
            // landmark .npy clip or a video fed through the live reader as if from the camera, answered with what was read.
            let handSignController = companionManager.handSignController
            switch commandObject["action"] as? String ?? "state" {
            case "on":
                handSignController.setEnabled(true)
            case "off":
                handSignController.setEnabled(false)
            case "mode":
                guard let modeName = commandObject["mode"] as? String, let mode = HandSignMode(rawValue: modeName) else {
                    let modeNames = HandSignMode.allCases.map(\.rawValue).joined(separator: " | ")
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "handSigns mode needs \"mode\": \(modeNames)")
                    return
                }
                handSignController.mode = mode
            case "sign":
                guard let signName = commandObject["sign"] as? String, let sign = HandSign(rawValue: signName) else {
                    let signNames = HandSign.allCases.map(\.rawValue).joined(separator: " | ")
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "handSigns sign needs \"sign\": \(signNames)")
                    return
                }
                handSignController.perform(sign)
            case "spell":
                handSignController.replaceSpelledText(with: commandObject["text"] as? String ?? "")
                if commandObject["send"] as? Bool == true { handSignController.sendSpelledText() }
            case "alphabet":
                guard let alphabetName = commandObject["alphabet"] as? String, let alphabet = FingerspellingAlphabet(rawValue: alphabetName) else {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "handSigns alphabet needs \"alphabet\": asl | isl")
                    return
                }
                handSignController.alphabet = alphabet
            case "destination":
                guard let destinationName = commandObject["destination"] as? String, let destination = SpelledTextDestination(rawValue: destinationName) else {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "handSigns destination needs \"destination\": vello | pointerAssistant | frontApp")
                    return
                }
                handSignController.destination = destination
            case "teach":
                handSignController.startTeaching(label: commandObject["label"] as? String ?? "")
            case "forget":
                handSignController.forgetTaughtSign(label: commandObject["label"] as? String ?? "")
            case "language":
                guard let languageName = commandObject["language"] as? String, let language = SignLanguage(rawValue: languageName) else {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "handSigns language needs \"language\": asl | isl")
                    return
                }
                handSignController.signLanguage = language
            case "signsDestination":
                guard let destinationName = commandObject["destination"] as? String, let destination = SpelledTextDestination(rawValue: destinationName) else {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "handSigns signsDestination needs \"destination\": vello | pointerAssistant | frontApp")
                    return
                }
                handSignController.signsDestination = destination
            case "signsState":
                // Loads the models first when they haven't been, so the answer says what was found.
                handSignController.prepareSignReading()
                reply(commandIdentifier: commandIdentifier, isSuccess: true, result: handSignController.signsStatusSnapshot(), errorMessage: nil)
                return
            case "spellFeed":
                // Test profile only: a photo's landmarks held to ISL Spell to text's letter model, as the camera would.
                guard TheoProfile.isTest else {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "handSigns spellFeed only runs in a test profile (--profile test)")
                    return
                }
                guard let feedPath = commandObject["path"] as? String, !feedPath.isEmpty else {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "handSigns spellFeed needs \"path\": a landmark .npy clip")
                    return
                }
                let (feedResult, feedProblem) = handSignController.feedSpellingFrame(
                    path: feedPath,
                    pictureWidth: (commandObject["width"] as? NSNumber)?.doubleValue ?? 0,
                    pictureHeight: (commandObject["height"] as? NSNumber)?.doubleValue ?? 0,
                    seconds: (commandObject["seconds"] as? NSNumber)?.doubleValue ?? 1.0
                )
                reply(commandIdentifier: commandIdentifier, isSuccess: feedProblem == nil, result: feedResult, errorMessage: feedProblem)
                return
            case "signsFeed":
                // Test profile only: it drives the live reader the camera drives, and the owner's line must never get made-up signs.
                guard TheoProfile.isTest else {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "handSigns signsFeed only runs in a test profile (--profile test)")
                    return
                }
                guard let feedPath = commandObject["path"] as? String, !feedPath.isEmpty else {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "handSigns signsFeed needs \"path\": a landmark .npy clip or a video file")
                    return
                }
                handSignController.feedSignClip(
                    path: feedPath,
                    framesPerSecond: (commandObject["fps"] as? NSNumber)?.doubleValue ?? 30,
                    pictureWidth: (commandObject["width"] as? NSNumber)?.doubleValue ?? 0,
                    pictureHeight: (commandObject["height"] as? NSNumber)?.doubleValue ?? 0
                ) { [weak self] feedResult, feedProblem in
                    self?.reply(commandIdentifier: commandIdentifier, isSuccess: feedProblem == nil, result: feedResult, errorMessage: feedProblem)
                }
                return
            default:
                break
            }
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: handSignController.statusSnapshot(), errorMessage: nil)

        case "wakeStatus":
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: companionManager.wakeWordController.statusSnapshot(), errorMessage: nil)

        case "wakeFeed":
            // A WAV/CAF through the wake recognizer + matcher at real-time pace (no mic, no speaker).
            guard let filePath = commandObject["path"] as? String, !filePath.isEmpty else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "wakeFeed needs \"path\"")
                return
            }
            let fileURL = URL(fileURLWithPath: (filePath as NSString).expandingTildeInPath)
            Task {
                let (isSuccess, result, errorMessage) = await companionManager.wakeWordController.feedFile(at: fileURL)
                reply(commandIdentifier: commandIdentifier, isSuccess: isSuccess, result: result, errorMessage: errorMessage)
            }

        case "wakeFeedBatch":
            guard let paths = commandObject["paths"] as? [String], !paths.isEmpty else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "wakeFeedBatch needs \"paths\"")
                return
            }
            let fileURLs = paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            let localeIdentifier = (commandObject["locale"] as? String).flatMap { $0.isEmpty || $0 == "auto" ? nil : $0 }
            Task {
                let (isSuccess, result, errorMessage) = await companionManager.wakeWordController.feedFiles(at: fileURLs, localeIdentifier: localeIdentifier)
                reply(commandIdentifier: commandIdentifier, isSuccess: isSuccess, result: result, errorMessage: errorMessage)
            }

        case "voiceAsk":
            // Tests: a spoken WAV through the on-device wake recognizer (real speech-to-text, no mic),
            // then the heard words run as a normal turn. Output follows testMute, so tests stay silent.
            guard let filePath = commandObject["path"] as? String, !filePath.isEmpty else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "voiceAsk needs \"path\"")
                return
            }
            let fileURL = URL(fileURLWithPath: (filePath as NSString).expandingTildeInPath)
            Task {
                let (_, feedResult, feedError) = await companionManager.wakeWordController.feedFile(at: fileURL)
                let detections = feedResult["detections"] as? [[String: Any]] ?? []
                guard let heardText = detections.compactMap({ $0["turnText"] as? String }).first(where: { !$0.isEmpty }) else {
                    reply(commandIdentifier: commandIdentifier, isSuccess: false, result: feedResult, errorMessage: feedError ?? "no wake phrase or no words after it")
                    return
                }
                startAsk(questionText: heardText, speaksResponse: true, commandIdentifier: commandIdentifier)
            }

        case "wakeFeedChain":
            guard let filePath = commandObject["path"] as? String, !filePath.isEmpty else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "wakeFeedChain needs \"path\"")
                return
            }
            // Commands are only parsed (dry run) whatever dryRun says: a feed never acts on the Mac.
            let fileURL = URL(fileURLWithPath: (filePath as NSString).expandingTildeInPath)
            let localeIdentifier = (commandObject["locale"] as? String).flatMap { $0.isEmpty || $0 == "auto" ? nil : $0 }
            Task {
                let (isSuccess, chainResult, errorMessage) = await self.companionManager.wakeWordController.feedChain(
                    at: fileURL, localeIdentifier: localeIdentifier,
                    describeCommand: { commandText in
                        guard let command = VoiceFastPathParser.parse(commandText) else { return ["recognized": false, "parsed": NSNull(), "action": NSNull()] }
                        let parsed = VoiceCommandController.parsedDictionary(command)
                        return ["recognized": true, "parsed": parsed, "action": parsed]
                    })
                var result = chainResult
                result["dryRun"] = true
                self.reply(commandIdentifier: commandIdentifier, isSuccess: isSuccess, result: result, errorMessage: errorMessage)
            }

        case "voiceCommand":
            guard let text = commandObject["text"] as? String else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "voiceCommand needs \"text\"")
                return
            }
            let isDryRun = commandObject["dryRun"] as? Bool ?? true
            Task {
                let result = await companionManager.voiceCommandController.debugRun(text: text, isDryRun: isDryRun)
                reply(commandIdentifier: commandIdentifier, isSuccess: true, result: result, errorMessage: nil)
            }

        case "voiceStatus":
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: companionManager.voiceCommandController.statusSnapshot(), errorMessage: nil)

        case "selftest":
            let selfTestName = commandObject["name"] as? String ?? ""
            let selfTestMode = commandObject["mode"] as? String
            Task {
                let (isPassing, selfTestResult) = await self.runSelfTest(named: selfTestName, mode: selfTestMode)
                self.reply(commandIdentifier: commandIdentifier, isSuccess: isPassing, result: selfTestResult, errorMessage: isPassing ? nil : "selftest \(selfTestName) failed")
            }

        case "codeTask":
            let blockBody: String?
            if let taskObject = commandObject["task"], JSONSerialization.isValidJSONObject(taskObject),
               let taskData = try? JSONSerialization.data(withJSONObject: taskObject) {
                blockBody = String(decoding: taskData, as: UTF8.self)
            } else {
                blockBody = commandObject["json"] as? String
            }
            guard let blockBody, let codeTask = try? CodeTask.decode(blockBody: blockBody) else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "codeTask needs a valid \"task\" object or \"json\" string")
                return
            }
            var codeContext = CodeTurnContext(transcript: commandObject["transcript"] as? String ?? "debug codeTask")
            if let frontWindowObject = commandObject["frontWindow"] as? [String: Any] {
                codeContext.frontWindow = FrontWindowContext(bundleIdentifier: frontWindowObject["bundle"] as? String, windowTitle: frontWindowObject["title"] as? String,
                                                             documentURL: frontWindowObject["document"] as? String,
                                                             terminalWorkingDirectory: frontWindowObject["terminalCwd"] as? String)
            }
            companionManager.codeModeController.start(codeTask, context: codeContext)
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["started": companionManager.codeModeController.isBusy,
                                                                                  "action": codeTask.action.rawValue], errorMessage: nil)

        case "codeState":
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: companionManager.codeModeController.stateSnapshot(), errorMessage: nil)

        case "codeStatus":
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: companionManager.codeModeController.statusSnapshot(), errorMessage: nil)

        case "agentsStatus":
            // The Agents dashboard's store as saved (running + history), plus usage totals. Opens nothing.
            let agentsStore = companionManager.agentsCenter.store
            let storeObject = (try? agentsStore.encoded()).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? NSNull()
            let usageTotals = agentsStore.usageTotals()
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: [
                "store": storeObject,
                "running": agentsStore.runningRecords.map(\.id),
                "windowVisible": companionManager.agentsWindowController.isVisible,
                "totals": ["agents": usageTotals.agentCount, "tokens": usageTotals.usage.totalTokens, "costUSD": usageTotals.usage.costUSD ?? NSNull()] as [String: Any]
            ], errorMessage: nil)

        case "codeToggle":
            guard let isOn = commandObject["on"] as? Bool else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "codeToggle needs \"on\" (true/false)")
                return
            }
            let transcript = commandObject["transcript"] as? String ?? (isOn ? "turn on code mode" : "turn off code mode")
            let decision = companionManager.codeModeController.handleSpokenToggle(isOn: isOn, transcript: transcript)
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["decision": String(describing: decision),
                                                                                  "enabled": companionManager.codeModeController.isEnabled], errorMessage: nil)
        case "projectSend":
            guard let transcript = commandObject["transcript"] as? String else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "projectSend needs \"transcript\"")
                return
            }
            let speaksResponse = commandObject["speak"] as? Bool ?? true
            let outcome = companionManager.projectBridge.handleSpokenTranscript(transcript, speaks: speaksResponse)
            let result: [String: Any]
            switch outcome {
            case .sent(let taskID, let path): result = ["sent": true, "id": taskID, "path": path]
            case .notTriggered: result = ["sent": false, "reason": "no trigger phrase in the transcript"]
            case .disabled: result = ["sent": false, "reason": "v2.project.enabled is off"]
            case .askedForTask: result = ["sent": false, "reason": "no task after the trigger phrase (asked what to send)"]
            case .namedProject: result = ["sent": false, "namedProject": true, "reason": "a named other project (or its offer / pick answer): see projectStatus.namedProject"]
            case .failed(let reason): result = ["sent": false, "reason": reason]
            }
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: result, errorMessage: nil)

        case "projectStatus":
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: companionManager.projectBridge.statusSnapshot(), errorMessage: nil)

        case "voiceGallery":
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: companionManager.voiceGalleryController.debugSnapshot(), errorMessage: nil)

        case "voiceSelect":
            // {index: N} (1-based, as the gallery shows it) or {id: "voice3" | "apple:<identifier>"}. Never speaks.
            let requestedNumber = (commandObject["index"] as? Int) ?? (commandObject["index"] as? String).flatMap(Int.init)
            let requestedEntryID = commandObject["id"] as? String
            guard requestedNumber != nil || requestedEntryID != nil else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "voiceSelect needs \"index\" or \"id\"")
                return
            }
            let (chosenEntry, failureReason) = companionManager.voiceGalleryController.debugSelect(number: requestedNumber, entryID: requestedEntryID)
            var result = companionManager.voiceGalleryController.debugSnapshot()
            result["selected"] = failureReason == nil ? (chosenEntry?.id ?? NSNull()) : NSNull()
            reply(commandIdentifier: commandIdentifier, isSuccess: failureReason == nil, result: result, errorMessage: failureReason)

        case "researchStart":
            // Tests: {question, urls?, localTest?} — like a spoken research request (localTest allows 127.0.0.1 pages).
            let question = commandObject["question"] as? String ?? "research these links"
            let urls = (commandObject["urls"] as? [String] ?? []).compactMap(URL.init(string:))
            let allowsLocal = commandObject["localTest"] as? Bool ?? false
            let request = ResearchTrigger.parse(question) ?? ResearchRequest(source: .links(count: max(1, urls.count)), question: question)
            var withURLs = request
            withURLs.namedURLs = urls.isEmpty ? request.namedURLs : urls
            companionManager.researchController.start(withURLs, speaks: commandObject["speak"] as? Bool ?? false, allowsLocalHostForTests: allowsLocal)
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: companionManager.researchController.lastStatus, errorMessage: nil)

        case "researchStatus":
            var status = companionManager.researchController.lastStatus
            status["running"] = companionManager.researchController.isRunning
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: status, errorMessage: nil)

        case "codeCloseReview":
            // Test only: the review panel's Close (nothing outward; worktree and branch stay).
            reply(commandIdentifier: commandIdentifier, isSuccess: true,
                  result: ["closed": companionManager.codeModeController.closeReviewForTest()], errorMessage: nil)

        case "markRegion":
            // Test-only: drop marks outside this CG rect ({"rectCG": [x, y, w, h]}) or allow all again ({"clear": true}).
            if commandObject["clear"] as? Bool == true {
                MarkController.debugAllowedRegionCG = nil
            } else if let values = commandObject["rectCG"] as? [Double], values.count == 4 {
                MarkController.debugAllowedRegionCG = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
            } else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "markRegion needs \"rectCG\" [x,y,w,h] or \"clear\"")
                return
            }
            reply(commandIdentifier: commandIdentifier, isSuccess: true,
                  result: ["rectCG": MarkController.debugAllowedRegionCG.map { [$0.minX, $0.minY, $0.width, $0.height] as Any } ?? NSNull()], errorMessage: nil)

        case "boardDisplay":
            // Test-only: open boards on this display ({"displayID": n}) or back to the mouse's ({"clear": true}).
            if commandObject["clear"] as? Bool == true {
                WhiteboardPanel.debugForcedDisplayID = nil
            } else if let displayID = commandObject["displayID"] as? Int {
                WhiteboardPanel.debugForcedDisplayID = CGDirectDisplayID(displayID)
            } else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "boardDisplay needs \"displayID\" or \"clear\"")
                return
            }
            reply(commandIdentifier: commandIdentifier, isSuccess: true,
                  result: ["displayID": WhiteboardPanel.debugForcedDisplayID.map { Int($0) as Any } ?? NSNull()], errorMessage: nil)

        case "board":
            guard let path = commandObject["path"] as? String, !path.isEmpty else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "board needs \"path\"")
                return
            }
            let fileURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard let answerText = try? String(contentsOf: fileURL, encoding: .utf8) else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "can't read \(fileURL.path)")
                return
            }
            Task {
                let turnDirectoryURL = await self.companionManager.playDebugAnswer(answerText, speaks: commandObject["speak"] as? Bool ?? true)
                self.reply(commandIdentifier: commandIdentifier, isSuccess: self.companionManager.boardController.hasBoard,
                           result: self.companionManager.boardController.stateSummary(),
                           errorMessage: self.companionManager.boardController.hasBoard ? nil : "no board was drawn",
                           turnDirectoryURL: turnDirectoryURL)
            }

        case "boardCtl":
            let action = commandObject["action"] as? String ?? "state"
            let boardController = companionManager.boardController
            var result = boardController.stateSummary()
            switch action {
            case "next": boardController.next()
            case "back": boardController.back()
            case "replay": boardController.replay()
            case "pause": boardController.togglePause()
            case "export": result["exported"] = boardController.exportBoard()?.path ?? NSNull()
            case "close": boardController.close()
            case "expand": boardController.expand()
            case "deepResearch": boardController.startDeepResearch()
            case "state": break
            default:
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil,
                      errorMessage: "unknown boardCtl action \(action); known: next, back, replay, pause, export, close, state")
                return
            }
            if action != "state" && action != "export" { result = boardController.stateSummary() }
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: result, errorMessage: nil)

        case "axfind":
            // Eval ground truth: a plain AX walk of another app, independent of
            // the grounding registry. Read-only (no actions, no focus changes).
            switch AXFindWalker.find(commandObject) {
            case .success(let findResult):
                reply(commandIdentifier: commandIdentifier, isSuccess: true, result: findResult, errorMessage: nil)
            case .failure(let findError):
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: findError.details, errorMessage: findError.message)
            }

        case "ownWindowElements":
            // Vello's own main windows as the grounding list reads them (in-process, OwnWindowAccessibility). Read-only.
            let windowStack = WindowListReader.read(displays: ScreenTopology.current())
            let ownWindows = OwnWindowAccessibility.elements(windowStack: windowStack)
            let listed = ownWindows.elements.prefix(80).map { element -> [String: Any] in
                ["role": element.role.rawValue, "label": element.label ?? "", "value": element.value ?? "",
                 "frameCG": [element.frameCG.minX, element.frameCG.minY, element.frameCG.width, element.frameCG.height],
                 "window": element.windowTitle ?? ""]
            }
            reply(commandIdentifier: commandIdentifier, isSuccess: true,
                  result: ["count": ownWindows.elements.count, "note": ownWindows.note.map { $0 as Any } ?? NSNull(), "elements": Array(listed)], errorMessage: nil)

        case "actionsStatus":
            // P7: the current action task (steps, tier decisions, pending confirm), the last one, settings.
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: companionManager.actionTaskController.statusSnapshot(), errorMessage: nil)

        case "actionsCancel":
            let wasActive = companionManager.actionTaskController.isActive
            companionManager.actionTaskController.cancel(reason: commandObject["reason"] as? String ?? "cancelled by the debug inbox", stopsSpeech: false, speaksLine: false)
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: ["cancelled": wasActive], errorMessage: nil)

        case "actionsRun":
            // {steps:[…], goal?, done?, transcript?, dryRun=true}: dryRun resolves + classifies only.
            guard let steps = commandObject["steps"] as? [Any] else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "actionsRun needs \"steps\"")
                return
            }
            var planObject: [String: Any] = ["steps": steps, "done": commandObject["done"] as? Bool ?? true]
            if let goal = commandObject["goal"] as? String { planObject["goal"] = goal }
            let isDryRun = commandObject["dryRun"] as? Bool ?? true
            let ownerTranscript = commandObject["transcript"] as? String ?? "debug actionsRun"
            Task {
                let (isSuccess, result) = await self.companionManager.actionTaskController.debugRun(planObject: planObject, ownerTranscript: ownerTranscript, isDryRun: isDryRun)
                self.reply(commandIdentifier: commandIdentifier, isSuccess: isSuccess, result: result, errorMessage: isSuccess ? nil : result["error"] as? String)
            }

        case "articleRead":
            // P8: read the article in the front browser now (no scrolling unless {scroll: true}).
            guard let articleWindow = ArticleReader.findArticleWindow() else {
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "no browser window is on screen")
                return
            }
            let allowsScrolling = commandObject["scroll"] as? Bool ?? false
            Task {
                _ = await self.companionManager.articleController.readArticle(target: articleWindow, scroll: allowsScrolling ? { point, pixels in
                    SyntheticEvents.mouseEvent(.mouseMoved, at: point)?.post(tap: .cghidEventTap)
                    ArticleHighlightController.postScroll(at: point, pixels: pixels)
                } : nil, isCancelled: { false })
                self.reply(commandIdentifier: commandIdentifier, isSuccess: true, result: self.companionManager.articleController.articleReadSnapshot(), errorMessage: nil)
            }

        case "notesStatus":
            reply(commandIdentifier: commandIdentifier, isSuccess: true, result: companionManager.articleController.notesStatusSnapshot(), errorMessage: nil)

        case "notesSave":
            let line = companionManager.articleController.saveNotesAndDescribe()
            let status = companionManager.articleController.notesStatusSnapshot()
            reply(commandIdentifier: commandIdentifier, isSuccess: status["saveError"] is NSNull && companionManager.articleController.hasNotes,
                  result: ["line": line, "savedPaths": status["savedPaths"] ?? []], errorMessage: nil)

        case "axSetPosition":
            // TEST ONLY (P7 harness): move/resize a TextEdit or Notes window. Nothing else, ever.
            switch ActionsDebugAXCommand.parseSetPosition(commandObject, ownBundleIdentifier: Bundle.main.bundleIdentifier) {
            case .failure(let error):
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: error.message)
            case .success(let request):
                let (isSuccess, result, errorMessage) = DebugAXTestCommands.setPosition(request)
                reply(commandIdentifier: commandIdentifier, isSuccess: isSuccess, result: result, errorMessage: errorMessage)
            }

        case "axPerform":
            // TEST ONLY (P7 harness): AXPress one (role, title) in TextEdit / Notes, or Notes' Edit ▸ Delete. Never types.
            switch ActionsDebugAXCommand.parsePerform(commandObject, ownBundleIdentifier: Bundle.main.bundleIdentifier) {
            case .failure(let error):
                reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: error.message)
            case .success(let request):
                let (isSuccess, result, errorMessage) = DebugAXTestCommands.perform(request)
                reply(commandIdentifier: commandIdentifier, isSuccess: isSuccess, result: result, errorMessage: errorMessage)
            }

        default:
            reply(commandIdentifier: commandIdentifier, isSuccess: false, result: nil, errorMessage: "unknown cmd \(commandName)")
        }
    }

    private func startAsk(questionText: String, speaksResponse: Bool, commandIdentifier: String) {
        companionManager.sendTranscriptToClaudeWithScreenshot(
            transcript: questionText,
            turnOptions: CompanionManager.TurnOptions(
                speaksResponse: speaksResponse,
                keyUpDate: Date(),
                onTurnFinished: { [weak self] turnDirectoryURL, turnError in
                    self?.reply(
                        commandIdentifier: commandIdentifier,
                        isSuccess: turnError == nil,
                        result: ["speak": speaksResponse],
                        errorMessage: turnError.map { String(describing: $0) },
                        turnDirectoryURL: turnDirectoryURL
                    )
                }
            )
        )
    }

    private func pingResult() -> [String: Any] {
        [
            "exe": Bundle.main.executablePath ?? "",
            "sha": TurnLogger.buildGitSHA,
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "ax": AXIsProcessTrusted(),
            "screen": CGPreflightScreenCaptureAccess(),
            "voiceEngine": companionManager.speechOutputClient.currentEngineName,
            "handsFree": companionManager.isHandsFreeSessionActive,
            "wake": companionManager.wakeWordController.state.displayText
        ]
    }

    /// Captures the screens, runs `tagText` through the same legacy
    /// parse → map → draw path as a real answer, and logs it as a turn.
    /// Fresh grounded capture (lists, registry), then the tags go through the
    /// v2 parser, resolver and verifier exactly like an answer's.
    private func presentTagsOnFreshCapture(tagText: String, transcript: String) async throws -> (tags: [[String: Any]], turnDirectoryURL: URL?, screenCaptures: [ScreenCapture]) {
        let turnRecord = TurnLogger.beginTurn(transcript: transcript, keyUpDate: Date())
        var groundedTurn = try await companionManager.groundingCoordinator.prepareTurn(keyUpDate: Date())
        let screenCaptures = groundedTurn.screenCaptures
        turnRecord?.markTiming("captureDone")
        turnRecord?.recordScreens(screenCaptures)
        turnRecord?.recordElementLists(groundedTurn.elementListTexts)
        turnRecord?.grounding = TurnRecord.GroundingEntry(
            isWarm: groundedTurn.isWarm, keyUpToReadyMs: groundedTurn.keyUpToReadyMilliseconds, prewarmReadyBeforeKeyUp: nil,
            registryCount: groundedTurn.registry.orderedIDs.count, badgedCount: 0, isBadged: groundedTurn.isBadged,
            droppedAXApplications: groundedTurn.droppedAXApplications, axWalks: companionManager.groundingCoordinator.lastAXWalkStats
        )
        turnRecord?.rawResponse = tagText
        await groundedTurn.ensureOCRLines()
        await companionManager.presentGroundedTags(responseText: tagText, groundedTurn: &groundedTurn, turnRecord: turnRecord)

        let loggedTags: [[String: Any]] = (turnRecord?.tags ?? []).map { tagEntry in
            var tagObject: [String: Any] = ["raw": tagEntry.raw, "screen": tagEntry.screen, "modelPx": tagEntry.modelPx,
                                            "appKitPoint": tagEntry.appKitPoint, "cgPoint": tagEntry.cgPoint]
            tagObject["box"] = tagEntry.box ?? NSNull()
            tagObject["method"] = tagEntry.method ?? NSNull()
            tagObject["confidence"] = tagEntry.confidence ?? NSNull()
            tagObject["elementID"] = tagEntry.elementID ?? NSNull()
            tagObject["verified"] = tagEntry.verified ?? NSNull()
            tagObject["occludedByPID"] = tagEntry.occludedByPID.map { Int($0) } ?? NSNull()
            return tagObject
        }
        if let turnRecord {
            TurnLogger.finishTurn(turnRecord)
        }
        return (loggedTags, turnRecord?.turnDirectoryURL, screenCaptures)
    }

    // MARK: - Self-tests

    private func runSelfTest(named selfTestName: String, mode: String?) async -> (Bool, [String: Any]) {
        switch selfTestName {
        case "legacyCenter":
            return await runLegacyCenterSelfTest()
        case "fixtureAX":
            return runFixtureAccessibilitySelfTest()
        case "fixtureAXWalkDebug":
            // Walks the fixture with the same AXQuerying calls the enumerator uses.
            guard let groundTruth = GroundingSelfTests.readFixtureGroundTruth() else { return (false, ["error": "no fixture"]) }
            let ax = companionManager.groundingCoordinator.ax
            var lines: [String] = []
            func walk(_ node: AXNodeReference, depth: Int) {
                guard depth < 14, lines.count < 200 else { return }
                let nodeAttributes = ax.attributes(of: node)
                let role = nodeAttributes?.role ?? "nil"
                let frame = nodeAttributes?.frameCG
                if let frame, frame.minX > 700, frame.minY > 240, frame.minY < 480 || role == "AXWindow" {
                    lines.append(String(repeating: " ", count: depth) + "\(role) \(nodeAttributes?.title ?? "") \(frame)")
                }
                let children = ax.children(of: node, role: nodeAttributes?.role, limit: 400)
                if role.contains("Web") || role == "AXScrollArea" || (role == "AXGroup" && (frame?.minX ?? 0) > 700) {
                    let axElement = node.underlyingObject as! AXUIElement
                    var rangedValues: CFArray?
                    let rangedError = AXUIElementCopyAttributeValues(axElement, kAXChildrenAttribute as CFString, 0, 400, &rangedValues)
                    var plainValue: CFTypeRef?
                    let plainError = AXUIElementCopyAttributeValue(axElement, kAXChildrenAttribute as CFString, &plainValue)
                    var countValue: CFIndex = -1
                    let countError = AXUIElementGetAttributeValueCount(axElement, kAXChildrenAttribute as CFString, &countValue)
                    lines.append(String(repeating: " ", count: depth) + "  -> \(children.count) children of \(role); ranged \(rangedError.rawValue) \((rangedValues as? [AnyObject])?.count ?? -1), plain \(plainError.rawValue) \((plainValue as? [AnyObject])?.count ?? -1), count \(countError.rawValue) \(countValue)")
                }
                for child in children { walk(child, depth: depth + 1) }
            }
            let applicationNode = ax.applicationNode(processIdentifier: groundTruth.processIdentifier)
            for window in ax.windows(of: applicationNode) { walk(window, depth: 0) }
            return (true, ["lines": lines])
        case "fixtureAXDump":
            // Diagnostics: every AX node of the fixture with role and frame.
            guard let groundTruth = GroundingSelfTests.readFixtureGroundTruth() else { return (false, ["error": "no fixture"]) }
            let snapshots = FixtureAccessibilityWalker.collectElements(processIdentifier: groundTruth.processIdentifier)
            return (true, ["count": snapshots.count, "nodes": snapshots.filter { $0.frameCG.minX > 700 && $0.frameCG.minY < 520 }.prefix(60).map {
                "\($0.role) t=\($0.title) d=\($0.elementDescription) v=\($0.value.prefix(20)) f=\($0.frameCG)"
            }])
        case "fixtureResolve", "verifyHitTest", "groundingLatency":
            return await GroundingSelfTests.run(named: selfTestName, mode: mode, companionManager: companionManager)
        case "calibration", "overlayExclusion", "transportProbe", "tierProbe":
            return await DiagnosticSelfTests.run(named: selfTestName, companionManager: companionManager)
        case "recheckExclusion", "markRoundTrip":
            return await MarkSelfTests.run(named: selfTestName, companionManager: companionManager)
        case "qwenCaptionSync":
            return await SpeechSelfTests.runQwenCaptionSync(companionManager: companionManager)
        default:
            return (false, ["error": "unknown selftest \(selfTestName); known: legacyCenter, fixtureAX, calibration, overlayExclusion, transportProbe, tierProbe, fixtureResolve, verifyHitTest, groundingLatency, recheckExclusion, markRoundTrip, qwenCaptionSync"])
        }
    }

    /// On each screen, a POINT at the centre pixel of the model image must
    /// land within 2 pt of the display's centre (measured in CG).
    private func runLegacyCenterSelfTest() async -> (Bool, [String: Any]) {
        let maximumAllowedErrorInPoints = 2.0
        var perScreenResults: [[String: Any]] = []
        var isPassing = true

        do {
            let screenCaptures = try await ScreenCaptureService.captureAllScreens()
            for screenCapture in screenCaptures {
                let modelSize = screenCapture.frame.modelSize
                let tagText = "[POINT:\(modelSize.width / 2),\(modelSize.height / 2):c:screen\(screenCapture.screenNumber)]"

                let markResult = try await presentTagsOnFreshCapture(tagText: tagText, transcript: "selftest legacyCenter screen \(screenCapture.screenNumber)")
                // A fresh capture can reorder screens if the cursor moved; use
                // the capture the tag was actually mapped with.
                guard let pointTag = markResult.tags.first,
                      let landedCGPoint = pointTag["cgPoint"] as? [Double],
                      let mappedScreenNumber = pointTag["screen"] as? Int,
                      let mappedCapture = markResult.screenCaptures.first(where: { $0.screenNumber == mappedScreenNumber }) else {
                    perScreenResults.append(["screen": screenCapture.screenNumber, "error": "no point landed"])
                    isPassing = false
                    continue
                }
                let displayBoundsCG = mappedCapture.frame.display.boundsCG
                let distanceFromCenter = hypot(landedCGPoint[0] - displayBoundsCG.midX, landedCGPoint[1] - displayBoundsCG.midY)
                if distanceFromCenter > maximumAllowedErrorInPoints { isPassing = false }
                perScreenResults.append([
                    "screen": mappedScreenNumber,
                    "displayID": Int(mappedCapture.displayID),
                    "image": mappedCapture.frame.modelSize.description,
                    "native": mappedCapture.frame.native.description,
                    "errorPt": Double((distanceFromCenter * 100).rounded() / 100)
                ])
            }
        } catch {
            return (false, ["error": String(describing: error)])
        }

        companionManager.clearDetectedElementLocation()
        return (isPassing, ["maxAllowedPt": maximumAllowedErrorInPoints, "screens": perScreenResults])
    }

    /// The fixture's accessibility frames must match its own ground truth
    /// within 1 pt, which proves both sides use the same CG coordinates.
    private func runFixtureAccessibilitySelfTest() -> (Bool, [String: Any]) {
        let groundTruthURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".clicky/fixture/groundtruth.json")
        guard let groundTruthData = try? Data(contentsOf: groundTruthURL),
              let groundTruth = try? JSONSerialization.jsonObject(with: groundTruthData) as? [String: Any],
              groundTruth["ready"] as? Bool == true,
              let fixtureProcessIdentifier = groundTruth["pid"] as? Int,
              let groundTruthItems = groundTruth["items"] as? [[String: Any]] else {
            return (false, ["error": "no ready fixture groundtruth at \(groundTruthURL.path)"])
        }
        guard AXIsProcessTrusted() else {
            return (false, ["error": "Pointer Assistant isn't trusted for Accessibility"])
        }

        let accessibilityElements = FixtureAccessibilityWalker.collectElements(processIdentifier: pid_t(fixtureProcessIdentifier))
        var itemResults: [[String: Any]] = []
        var maximumErrorInPoints = 0.0
        var unmatchedKeys: [String] = []

        for groundTruthItem in groundTruthItems {
            guard groundTruthItem["kind"] as? String == "ax",
                  groundTruthItem["visible"] as? Bool ?? true,
                  let itemKey = groundTruthItem["key"] as? String,
                  let frameValues = groundTruthItem["frameCG"] as? [Double], frameValues.count == 4 else { continue }
            let groundTruthFrame = CGRect(x: frameValues[0], y: frameValues[1], width: frameValues[2], height: frameValues[3])

            guard let matchedFrame = FixtureAccessibilityWalker.frame(forFixtureKey: itemKey, in: accessibilityElements) else {
                unmatchedKeys.append(itemKey)
                continue
            }
            let itemError = [
                abs(matchedFrame.minX - groundTruthFrame.minX), abs(matchedFrame.minY - groundTruthFrame.minY),
                abs(matchedFrame.width - groundTruthFrame.width), abs(matchedFrame.height - groundTruthFrame.height)
            ].max() ?? 0
            maximumErrorInPoints = max(maximumErrorInPoints, itemError)
            itemResults.append([
                "key": itemKey,
                "errorPt": Double((itemError * 100).rounded() / 100),
                "axFrame": [matchedFrame.minX, matchedFrame.minY, matchedFrame.width, matchedFrame.height],
                "groundTruthFrame": frameValues
            ])
        }

        let isPassing = !itemResults.isEmpty && unmatchedKeys.isEmpty && maximumErrorInPoints <= 1.0
        return (isPassing, [
            "checked": itemResults.count,
            "accessibilityElementsFound": accessibilityElements.count,
            "maxErrorPt": (maximumErrorInPoints * 100).rounded() / 100,
            "unmatched": unmatchedKeys,
            "worst": itemResults.sorted { ($0["errorPt"] as? Double ?? 0) > ($1["errorPt"] as? Double ?? 0) }.prefix(5).map { $0 },
            "overOnePoint": itemResults.filter { ($0["errorPt"] as? Double ?? 0) > 1.0 },
            "elementSample": itemResults.isEmpty
                ? accessibilityElements.prefix(25).map { "\($0.role) t=\($0.title) d=\($0.elementDescription) v=\($0.value.prefix(30)) f=\($0.frameCG)" }
                : []
        ])
    }
}

/// Reads the grounding fixture's accessibility tree so fixtureAX can compare
/// it with the fixture's own ground truth.
@MainActor
enum FixtureAccessibilityWalker {
    struct ElementSnapshot {
        let role: String
        let title: String
        let elementDescription: String
        let value: String
        let placeholder: String
        let frameCG: CGRect
        let childTexts: [String]
    }

    static func collectElements(processIdentifier: pid_t) -> [ElementSnapshot] {
        var collectedElements: [ElementSnapshot] = []
        walk(AXUIElementCreateApplication(processIdentifier), depth: 0, into: &collectedElements)
        return collectedElements
    }

    private static func walk(_ element: AXUIElement, depth: Int, into collectedElements: inout [ElementSnapshot]) {
        guard depth < 20 else { return }
        let children = arrayAttribute(element, kAXChildrenAttribute)
        if let frameCG = frame(of: element) {
            collectedElements.append(ElementSnapshot(
                role: stringAttribute(element, kAXRoleAttribute),
                title: stringAttribute(element, kAXTitleAttribute),
                elementDescription: stringAttribute(element, kAXDescriptionAttribute),
                value: stringAttribute(element, kAXValueAttribute),
                placeholder: stringAttribute(element, kAXPlaceholderValueAttribute),
                frameCG: frameCG,
                childTexts: descendantTexts(of: element, depth: 0)
            ))
        }
        for child in children {
            walk(child, depth: depth + 1, into: &collectedElements)
        }
    }

    /// Fixture keys → how the element shows up in the accessibility tree.
    static func frame(forFixtureKey fixtureKey: String, in elements: [ElementSnapshot]) -> CGRect? {
        let buttonTitlesByKey = [
            "back": "Back", "share": "Share", "export_pdf": "Export as PDF…", "build_settings": "Build Settings",
            "run": "Run", "archive": "Archive"
        ]
        let iconDescriptionsByKey = [
            "icon_gear": "Gear", "icon_trash": "Trash", "icon_star": "Star",
            "icon_bell": "Bell", "icon_lock": "Lock", "icon_info": "Info"
        ]
        let buttons = elements.filter { $0.role == kAXButtonRole as String }

        if let buttonTitle = buttonTitlesByKey[fixtureKey] {
            return buttons.first { $0.title == buttonTitle }?.frameCG
        }
        if fixtureKey == "cancel_1" || fixtureKey == "cancel_2" {
            let cancelButtons = buttons.filter { $0.title == "Cancel" }.sorted { $0.frameCG.minX < $1.frameCG.minX }
            let cancelIndex = fixtureKey == "cancel_1" ? 0 : 1
            return cancelIndex < cancelButtons.count ? cancelButtons[cancelIndex].frameCG : nil
        }
        if let iconDescription = iconDescriptionsByKey[fixtureKey] {
            return buttons.first { $0.elementDescription == iconDescription || $0.title == iconDescription }?.frameCG
        }
        let textFields = elements.filter { $0.role == kAXTextFieldRole as String }
        if fixtureKey == "field_search" {
            return textFields.first { $0.placeholder == "Search" }?.frameCG
        }
        if fixtureKey == "field_address" {
            return textFields.first { $0.value.contains("github.com/addy/clicky/pull/12") }?.frameCG
        }
        if fixtureKey.hasPrefix("row_"), let rowNumber = Int(fixtureKey.dropFirst("row_".count)) {
            let rowText = "Row \(rowNumber)"
            return elements.first { $0.role == kAXRowRole as String && $0.childTexts.contains(rowText) }?.frameCG
        }
        return nil
    }

    private static func descendantTexts(of element: AXUIElement, depth: Int) -> [String] {
        guard depth < 4 else { return [] }
        var texts: [String] = []
        for child in arrayAttribute(element, kAXChildrenAttribute) {
            let childValue = stringAttribute(child, kAXValueAttribute)
            if !childValue.isEmpty { texts.append(childValue) }
            let childTitle = stringAttribute(child, kAXTitleAttribute)
            if !childTitle.isEmpty { texts.append(childTitle) }
            texts.append(contentsOf: descendantTexts(of: child, depth: depth + 1))
        }
        return texts
    }

    private static func stringAttribute(_ element: AXUIElement, _ attributeName: String) -> String {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else { return "" }
        return attributeValue as? String ?? ""
    }

    private static func arrayAttribute(_ element: AXUIElement, _ attributeName: String) -> [AXUIElement] {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else { return [] }
        return attributeValue as? [AXUIElement] ?? []
    }

    /// AX position is already CG global (top-left origin), same as the
    /// fixture's ground truth.
    private static func frame(of element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var elementPosition = CGPoint.zero
        var elementSize = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &elementPosition)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &elementSize)
        return CGRect(origin: elementPosition, size: elementSize)
    }
}

/// `axfind`: the eval's ground truth for real apps. Walks one app's AX tree
/// (no Clicky registry, no OCR, no actions) and returns the CG frame of the
/// nth element matching a role and a title. Fields of the command:
///
///   bundle    (required) bundle id of a running app
///   role      AX role ("AXButton"); omitted or "*" = any
///   subrole   optional AX subrole
///   title     matched (case-insensitive, trimmed, "..." = "…") against
///             AXTitle, AXDescription, AXValue, AXPlaceholderValue, AXHelp,
///             AXIdentifier and AXLabelValue
///   match     "exact" (default) | "contains" | "prefix"
///   nth       1-based (default 1), counted in `order`
///   order     "tree" (default, depth first) | "x" | "y" (by minX / minY)
///   all       true → every match's frame in `frames` (for "circle all X")
///   ancestor  role: report the nearest ancestor with that role instead
///             (e.g. a sidebar label's AXRow)
///   within    {role, title, match, nth}: search only under that element
///   text      substring: AXBoundsForRange of its nth occurrence inside the
///             matching element's AXValue (Terminal text, text views)
///   window    "main" (default: main/focused window, then the rest) |
///             "only-main" | "menubar" (include the menu bar)
///   electron  true → sets AXManualAccessibility first (Electron apps such
///             as Slack / VS Code expose no tree otherwise; Clicky's own walk
///             does the same)
///
/// Frames are CG global points (top-left origin). Each result carries the
/// window frame and the fraction of the element visible inside its clipping
/// scroll areas and window, so the eval can drop truths that are scrolled away.
nonisolated enum AXFindWalker {
    struct FindError: Error {
        let message: String
        var details: [String: Any] = [:]
    }

    private struct Query {
        var role: String?
        var subrole: String?
        var title: String?
        var matchMode = "exact"

        init(object: [String: Any]) {
            let roleText = (object["role"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            role = roleText.isEmpty || roleText == "*" ? nil : roleText
            subrole = (object["subrole"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            title = (object["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            matchMode = object["match"] as? String ?? "exact"
        }
    }

    private struct Node {
        let element: AXUIElement
        let role: String
        let subrole: String
        let labels: [String]
        let frameCG: CGRect?
        /// Clipping rects of the ancestors (scroll areas, the window).
        let clips: [CGRect]
        let ancestors: [(role: String, frame: CGRect?)]
    }

    private static let maximumDepth = 60
    private static let maximumNodes = 40_000
    private static let timeBudgetSeconds = 4.0
    private static let labelAttributes = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute,
                                          kAXHelpAttribute, kAXIdentifierAttribute, "AXLabelValue"]

    static func find(_ object: [String: Any]) -> Result<[String: Any], FindError> {
        guard let bundleIdentifier = object["bundle"] as? String, !bundleIdentifier.isEmpty else {
            return .failure(FindError(message: "axfind needs \"bundle\""))
        }
        guard AXIsProcessTrusted() else { return .failure(FindError(message: "Pointer Assistant isn't trusted for Accessibility")) }
        guard let application = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first else {
            return .failure(FindError(message: "no running app with bundle \(bundleIdentifier)"))
        }
        let applicationElement = AXUIElementCreateApplication(application.processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement, 0.5)
        if object["electron"] as? Bool == true {
            AXUIElementSetAttributeValue(applicationElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }

        let windowMode = object["window"] as? String ?? "main"
        let roots = rootElements(of: applicationElement, windowMode: windowMode)
        guard !roots.isEmpty else { return .failure(FindError(message: "\(bundleIdentifier) has no windows")) }

        var budget = WalkBudget()
        var searchRoots = roots.map { (element: $0, clips: [CGRect](), ancestors: [(role: String, frame: CGRect?)]()) }
        if let withinObject = object["within"] as? [String: Any] {
            let withinQuery = Query(object: withinObject)
            var containers: [Node] = []
            for root in searchRoots { walk(root.element, depth: 0, clips: root.clips, ancestors: root.ancestors, query: withinQuery, budget: &budget, into: &containers) }
            let withinIndex = max(1, withinObject["nth"] as? Int ?? 1) - 1
            guard withinIndex < containers.count else {
                return .failure(FindError(message: "no \"within\" container matched", details: ["nodesVisited": budget.visited]))
            }
            let container = containers[withinIndex]
            searchRoots = [(element: container.element, clips: container.clips, ancestors: container.ancestors)]
        }

        let query = Query(object: object)
        var matches: [Node] = []
        for root in searchRoots { walk(root.element, depth: 0, clips: root.clips, ancestors: root.ancestors, query: query, budget: &budget, into: &matches) }
        matches = matches.filter { $0.frameCG.map { $0.width > 0 && $0.height > 0 } ?? false }
        switch object["order"] as? String ?? "tree" {
        case "x": matches.sort { ($0.frameCG!.minX, $0.frameCG!.minY) < ($1.frameCG!.minX, $1.frameCG!.minY) }
        case "y": matches.sort { ($0.frameCG!.minY, $0.frameCG!.minX) < ($1.frameCG!.minY, $1.frameCG!.minX) }
        default: break
        }

        let windowFrame = mainWindowFrame(of: applicationElement)
        var result: [String: Any] = ["pid": Int(application.processIdentifier), "count": matches.count, "nodesVisited": budget.visited,
                                     "truncated": budget.isExhausted, "windowFrameCG": windowFrame.map(rectArray) ?? NSNull()]
        guard !matches.isEmpty else {
            result["sample"] = sampleLabels(roots: roots, role: query.role)
            return .failure(FindError(message: "no match for role \(query.role ?? "*") title \(query.title ?? "-")", details: result))
        }

        let ancestorRole = object["ancestor"] as? String
        func reportedFrame(_ node: Node) -> CGRect? {
            guard let ancestorRole else { return node.frameCG }
            return node.ancestors.last(where: { $0.role == ancestorRole })?.frame ?? nil
        }

        if object["all"] as? Bool == true {
            let frames = matches.compactMap(reportedFrame)
            result["frames"] = frames.map(rectArray)
            result["visibleFractions"] = matches.map { visibleFraction(of: reportedFrame($0), clips: $0.clips) }
            result["frameCG"] = frames.first.map(rectArray) ?? NSNull()
            return .success(result)
        }

        let matchIndex = max(1, object["nth"] as? Int ?? 1) - 1
        guard matchIndex < matches.count else {
            return .failure(FindError(message: "only \(matches.count) match(es), nth \(matchIndex + 1) asked", details: result))
        }
        let node = matches[matchIndex]
        var frame = reportedFrame(node)
        if let searchText = object["text"] as? String, !searchText.isEmpty {
            let occurrence = max(1, object["textNth"] as? Int ?? 1)
            guard let textFrame = boundsOfText(searchText, occurrence: occurrence, in: node.element) else {
                return .failure(FindError(message: "text \"\(searchText)\" not found in the matching element", details: result))
            }
            frame = textFrame
        }
        guard let frame else { return .failure(FindError(message: "matching element has no \(ancestorRole ?? "") frame", details: result)) }
        result["frameCG"] = rectArray(frame)
        result["role"] = node.role
        result["subrole"] = node.subrole
        result["labels"] = node.labels
        result["visibleFraction"] = visibleFraction(of: frame, clips: node.clips)
        return .success(result)
    }

    private struct WalkBudget {
        var visited = 0
        let deadline = Date().addingTimeInterval(AXFindWalker.timeBudgetSeconds)
        var isExhausted: Bool { visited >= AXFindWalker.maximumNodes || Date() > deadline }
    }

    private static func rootElements(of applicationElement: AXUIElement, windowMode: String) -> [AXUIElement] {
        var roots: [AXUIElement] = []
        for attributeName in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            if let window = elementAttribute(applicationElement, attributeName), !roots.contains(where: { CFEqual($0, window) }) {
                roots.append(window)
                break
            }
        }
        if windowMode != "only-main" {
            for window in arrayAttribute(applicationElement, kAXWindowsAttribute) where !roots.contains(where: { CFEqual($0, window) }) {
                roots.append(window)
            }
        }
        if windowMode == "menubar", let menuBar = elementAttribute(applicationElement, kAXMenuBarAttribute) {
            roots.append(menuBar)
        }
        return roots
    }

    private static func walk(_ element: AXUIElement, depth: Int, clips: [CGRect], ancestors: [(role: String, frame: CGRect?)],
                             query: Query, budget: inout WalkBudget, into matches: inout [Node]) {
        guard depth <= maximumDepth, !budget.isExhausted else { return }
        budget.visited += 1
        let role = stringAttribute(element, kAXRoleAttribute)
        let subrole = stringAttribute(element, kAXSubroleAttribute)
        let frameCG = frame(of: element)
        let labels = labelAttributes.map { stringAttribute(element, $0) }.filter { !$0.isEmpty }
        let node = Node(element: element, role: role, subrole: subrole, labels: labels, frameCG: frameCG, clips: clips, ancestors: ancestors)
        if isMatch(node, query: query) { matches.append(node) }

        var childClips = clips
        if let frameCG, role == kAXScrollAreaRole as String || role == kAXWindowRole as String { childClips.append(frameCG) }
        let childAncestors = ancestors + [(role: role, frame: frameCG)]
        for child in arrayAttribute(element, kAXChildrenAttribute) {
            walk(child, depth: depth + 1, clips: childClips, ancestors: childAncestors, query: query, budget: &budget, into: &matches)
        }
    }

    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "...", with: "…").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func isMatch(_ node: Node, query: Query) -> Bool {
        if let role = query.role, node.role != role { return false }
        if let subrole = query.subrole, node.subrole != subrole { return false }
        guard let title = query.title else { return true }
        let wanted = normalized(title)
        return node.labels.map(normalized).contains { label in
            switch query.matchMode {
            case "contains": return label.contains(wanted)
            case "prefix": return label.hasPrefix(wanted)
            default: return label == wanted
            }
        }
    }

    private static func visibleFraction(of frame: CGRect?, clips: [CGRect]) -> Double {
        guard let frame, frame.width > 0, frame.height > 0 else { return 0 }
        var visible = frame
        for clip in clips {
            visible = visible.intersection(clip)
            if visible.isNull { return 0 }
        }
        return (Double(visible.width * visible.height / (frame.width * frame.height)) * 100).rounded() / 100
    }

    private static func boundsOfText(_ searchText: String, occurrence: Int, in element: AXUIElement) -> CGRect? {
        let value = stringAttribute(element, kAXValueAttribute) as NSString
        var searchRange = NSRange(location: 0, length: value.length)
        var foundRange = NSRange(location: NSNotFound, length: 0)
        for _ in 0..<occurrence {
            foundRange = value.range(of: searchText, options: [], range: searchRange)
            guard foundRange.location != NSNotFound else { return nil }
            searchRange = NSRange(location: foundRange.upperBound, length: value.length - foundRange.upperBound)
        }
        var cfRange = CFRange(location: foundRange.location, length: foundRange.length)
        guard let rangeValue = AXValueCreate(.cfRange, &cfRange) else { return nil }
        var boundsValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString, rangeValue, &boundsValue) == .success,
              let boundsValue, CFGetTypeID(boundsValue) == AXValueGetTypeID() else { return nil }
        var bounds = CGRect.zero
        AXValueGetValue(boundsValue as! AXValue, .cgRect, &bounds)
        return bounds.width > 0 && bounds.height > 0 ? bounds : nil
    }

    private static func mainWindowFrame(of applicationElement: AXUIElement) -> CGRect? {
        let window = elementAttribute(applicationElement, kAXMainWindowAttribute) ?? elementAttribute(applicationElement, kAXFocusedWindowAttribute)
        return window.flatMap(frame(of:))
    }

    /// Up to 40 "role: label" pairs, to help fix a fixture row that missed.
    private static func sampleLabels(roots: [AXUIElement], role: String?) -> [String] {
        var budget = WalkBudget()
        var nodes: [Node] = []
        var sampleQuery = Query(object: [:])
        sampleQuery.role = role
        for root in roots { walk(root, depth: 0, clips: [], ancestors: [], query: sampleQuery, budget: &budget, into: &nodes) }
        return nodes.filter { !$0.labels.isEmpty }.prefix(40).map { "\($0.role): \($0.labels.joined(separator: " | ").prefix(80))" }
    }

    private static func rectArray(_ rect: CGRect) -> [Double] {
        [rect.minX, rect.minY, rect.width, rect.height].map { (Double($0) * 100).rounded() / 100 }
    }

    private static func stringAttribute(_ element: AXUIElement, _ attributeName: String) -> String {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else { return "" }
        return attributeValue as? String ?? ""
    }

    private static func elementAttribute(_ element: AXUIElement, _ attributeName: String) -> AXUIElement? {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success,
              let attributeValue, CFGetTypeID(attributeValue) == AXUIElementGetTypeID() else { return nil }
        return (attributeValue as! AXUIElement)
    }

    private static func arrayAttribute(_ element: AXUIElement, _ attributeName: String) -> [AXUIElement] {
        var attributeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &attributeValue) == .success else { return [] }
        return attributeValue as? [AXUIElement] ?? []
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue,
              CFGetTypeID(positionValue) == AXValueGetTypeID(), CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var elementPosition = CGPoint.zero
        var elementSize = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &elementPosition)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &elementSize)
        return CGRect(origin: elementPosition, size: elementSize)
    }
}

// MARK: - TEST-ONLY AX commands (P7 harness)

/// axSetPosition / axPerform. Argument checks and the TextEdit / Notes
/// allowlist are ClickyCore's ActionsDebugAXCommand (unit-tested); this only
/// talks to AX. Apps are never launched or activated here.
@MainActor
enum DebugAXTestCommands {
    static func application(_ bundleIdentifier: String) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first { !$0.isTerminated }
    }

    static func windowList(_ applicationElement: AXUIElement) -> [(element: AXUIElement, info: [String: Any])] {
        TypeForMeAccessibility.elementArrayAttribute(kAXWindowsAttribute, of: applicationElement).enumerated().map { index, window in
            let frame = TypeForMeAccessibility.frameCG(of: window)
            return (window, ["index": index, "title": TypeForMeAccessibility.stringAttribute(kAXTitleAttribute, of: window) ?? "",
                             "frame": frame.map { [$0.minX, $0.minY, $0.width, $0.height] } ?? NSNull()])
        }
    }

    static func setPosition(_ request: ActionsDebugAXCommand.SetPositionRequest) -> (Bool, [String: Any]?, String?) {
        guard let runningApplication = application(request.bundleIdentifier) else { return (false, nil, "\(request.bundleIdentifier) isn't running") }
        let applicationElement = TypeForMeAccessibility.applicationElement(processIdentifier: runningApplication.processIdentifier)
        let windows = windowList(applicationElement)
        if request.isDryRun { return (true, ["dryRun": true, "windows": windows.map(\.info)], nil) }
        let chosen: AXUIElement?
        switch request.window {
        case .index(let index): chosen = windows.indices.contains(index) ? windows[index].element : nil
        case .title(let title):
            chosen = windows.first { ($0.info["title"] as? String) == title }?.element
                ?? windows.first { ($0.info["title"] as? String)?.localizedCaseInsensitiveContains(title) == true }?.element
        }
        guard let window = chosen else { return (false, ["windows": windows.map(\.info)], "no such window") }
        var position = CGPoint(x: request.x, y: request.y)
        guard let positionValue = AXValueCreate(.cgPoint, &position),
              AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, positionValue) == .success else {
            return (false, nil, "AXPosition couldn't be set")
        }
        if let width = request.width, let height = request.height {
            var size = CGSize(width: width, height: height)
            if let sizeValue = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue) }
        }
        let newFrame = TypeForMeAccessibility.frameCG(of: window)
        return (true, ["frame": newFrame.map { [$0.minX, $0.minY, $0.width, $0.height] } ?? NSNull()], nil)
    }

    static func perform(_ request: ActionsDebugAXCommand.PerformRequest) -> (Bool, [String: Any]?, String?) {
        guard let runningApplication = application(request.bundleIdentifier) else { return (false, nil, "\(request.bundleIdentifier) isn't running") }
        let processIdentifier = runningApplication.processIdentifier
        if request.action == "delete" {
            // Notes only (checked in ClickyCore): the menu bar's Edit ▸ Delete, pressed through AX.
            let menu = TypeForMeAccessibility.applicationElement(processIdentifier: processIdentifier)
            var menuBarValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(menu, kAXMenuBarAttribute as CFString, &menuBarValue) == .success, let menuBarValue,
                  CFGetTypeID(menuBarValue) == AXUIElementGetTypeID() else { return (false, nil, "no menu bar") }
            // swiftlint:disable:next force_cast
            let menuBar = menuBarValue as! AXUIElement
            guard let editItem = TypeForMeAccessibility.elementArrayAttribute(kAXChildrenAttribute, of: menuBar)
                    .first(where: { TypeForMeAccessibility.stringAttribute(kAXTitleAttribute, of: $0) == "Edit" }),
                  let editMenu = TypeForMeAccessibility.elementArrayAttribute(kAXChildrenAttribute, of: editItem).first,
                  let deleteItem = TypeForMeAccessibility.elementArrayAttribute(kAXChildrenAttribute, of: editMenu)
                    .first(where: { TypeForMeAccessibility.stringAttribute(kAXTitleAttribute, of: $0) == "Delete" }) else {
                return (false, nil, "no Edit ▸ Delete menu item")
            }
            guard TypeForMeAccessibility.boolAttribute(kAXEnabledAttribute, of: deleteItem) == true else { return (false, nil, "Edit ▸ Delete is disabled (no note selected?)") }
            let didPress = TypeForMeAccessibility.press(deleteItem)
            return (didPress, ["did": didPress ? "pressed Edit ▸ Delete" : "nothing"], didPress ? nil : "AXPress failed")
        }
        guard let role = request.role, let title = request.title, let window = ActionExecutor.focusedWindow(processIdentifier: processIdentifier) else {
            return (false, nil, "no front window")
        }
        var queue: [AXUIElement] = [window]
        var visitedCount = 0
        while !queue.isEmpty && visitedCount < 3_000 {
            let element = queue.removeFirst()
            visitedCount += 1
            let elementTitle = TypeForMeAccessibility.stringAttribute(kAXTitleAttribute, of: element) ?? TypeForMeAccessibility.stringAttribute(kAXDescriptionAttribute, of: element)
            if TypeForMeAccessibility.stringAttribute(kAXRoleAttribute, of: element) == role, elementTitle == title {
                let didPress = TypeForMeAccessibility.press(element)
                return (didPress, ["did": didPress ? "pressed \(role) \"\(title)\"" : "nothing", "visited": visitedCount], didPress ? nil : "AXPress failed")
            }
            queue += TypeForMeAccessibility.elementArrayAttribute(kAXChildrenAttribute, of: element)
        }
        return (false, ["visited": visitedCount], "no \(role) titled \"\(title)\" in the front window")
    }
}


