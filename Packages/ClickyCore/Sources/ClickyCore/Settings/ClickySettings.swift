//
//  ClickySettings.swift
//  ClickyCore
//
//  Clicky v2 settings. New keys use the `v2.` prefix; keys that existed
//  before v2 are reused by their original names (listed in LegacyKeys) so
//  nobody loses their choices.
//

import Foundation

public enum ClickySettings {
    /// Pre-v2 keys, reused as-is (see docs/v2/INVENTORY.md).
    public enum LegacyKeys {
        public static let usesQwenLocalVoice = "usesQwenLocalVoice"
        public static let selectedSpeechVoiceIdentifier = "selectedSpeechVoiceIdentifier"
        public static let selectedClaudeCodeModelAlias = "selectedClaudeCodeModelAlias"
        public static let isClickyCursorEnabled = "isClickyCursorEnabled"
        public static let handsFreeEchoCancellationDisabled = "handsFreeEchoCancellationDisabled"
    }

    public enum Keys {
        public static let groundingEnabled = "v2.grounding.enabled"
        public static let groundingImageTier = "v2.grounding.imageTier"
        public static let groundingProbe = "v2.grounding.probe"
        /// Bool, default true: draw id badges on the images (A/B switch).
        public static let groundingBadges = "v2.grounding.badges"
        /// Bool, default false: P6.1 asks Haiku to check tentative marks on a zoomed crop
        /// (and P6.3 keeps a Haiku process waiting for it from key-down).
        public static let groundingVerifyWithHaiku = "v2.grounding.verifyWithHaiku"
        /// [String] bundle ids whose field values are never read.
        public static let groundingValueBlockedBundleIDs = "v2.grounding.valueBlockedBundleIDs"
        /// [String] bundle ids that get AXEnhancedUserInterface while frontmost
        /// ("electron" = any detected Electron app). See EnhancedUserInterfacePolicy.
        public static let groundingEnhancedUIBundleIDs = "v2.grounding.enhancedUIBundleIDs"
        /// Int, most marks on screen at once (the oldest goes first). Default 9.
        public static let marksMax = "v2.marks.max"
        /// Bool, follow AX-backed marks as their elements scroll/move. Default true.
        public static let marksTrackAX = "v2.marks.trackAX"
        /// "attached" (default: each note in a small pill right beside its
        /// mark, chip + bubble legend when there's no room), "nearCursor"
        /// (numbered chips on the marks, their words in the caption bubble)
        /// or "column" (labels in a column with leaders).
        public static let marksLabelStyle = "v2.marks.labelStyle"
        /// "open" (default: mic stays open while Clicky talks), "halfDuplex",
        /// or "aec" (P6.4: both voices play through the mic's engine with
        /// voice processing on; headphones stay open, a failure → halfDuplex).
        public static let voiceEchoMode = "v2.voice.echoMode"
        /// Int, caption bubble lines (default 4).
        public static let captionMaxLines = "v2.caption.maxLines"
        /// Double, caption bubble width in pt (default 360, 280–480).
        public static let captionMaxWidth = "v2.caption.maxWidth"
        /// Double, ms added to the Qwen audio clock for captions (default 0).
        public static let captionAVOffsetMs = "v2.caption.avOffsetMs"
        /// Bool gates for the P4/P5/P6 prompt sections (default off).
        public static let whiteboardAuto = "v2.whiteboard.auto"
        /// String "paper" (default), "chalk" or "dark": the board's look.
        public static let whiteboardTheme = "v2.whiteboard.theme"
        /// Bool, default false: the board panel fills the screen's visible frame.
        public static let whiteboardFullScreen = "v2.whiteboard.fullScreen"
        public static let codeEnabled = "v2.code.enabled"
        public static let typeForMeEnabled = "v2.typeForMe.enabled"
        /// Bool, default true: P7 computer-use actions (<actions> blocks: open apps, click, type, highlight, summarize).
        public static let actionsEnabled = "v2.actions.enabled"
        /// Double, default 1.5 (0.5–5): the on-screen countdown before typing or an ordinary click.
        public static let actionsCountdownSeconds = "v2.actions.countdownSeconds"
        public static let actionsLeaveSafariAlone = "v2.actions.leaveSafariAlone"
        /// Bool, default true: P8 read_article may scroll the article and OCR it when the web area has no text.
        public static let articleScrollOCRFallback = "v2.article.scrollOCRFallback"
        /// Bool, default true: "save my notes" also writes a PDF next to the Markdown file.
        public static let articleSavesPDF = "v2.article.savesPDF"
        /// Int, default 30000 (5000–60000): the most article characters read_article sends to Claude.
        public static let articleMaximumCharacters = "v2.article.maximumCharacters"
        /// [String] bundle ids Clicky never types into (default: password managers, Keychain Access).
        public static let typeForMeBlockedBundleIDs = "v2.typeForMe.blockedBundleIDs"
        /// String "low"/"medium"/"high": forces --effort for every answer (evals).
        public static let claudeEffortOverride = "v2.claude.effortOverride"
        /// String, Qwen CustomVoice speaker (default "Ryan"; the Base model ignores it).
        public static let qwenSpeaker = "v2.voice.qwen.speaker"
        /// String, Qwen style instruction (default: none — the speaker's own delivery).
        public static let qwenInstruct = "v2.voice.qwen.instruct"
        /// Double, playback rate for both voices: 0.85, 1.0 (default), 1.15, 1.3.
        public static let voiceRate = "v2.voice.rate"
        /// Int, debug only: send Qwen requests to this port instead of 11234
        /// (a closed port tests the Apple fallback). Clicky never spawns on it.
        public static let ttsPortOverride = "v2.debug.ttsPortOverride"
        /// String path, the WAV every Qwen segment clones (default ~/.clicky/voice/clicky-voice.wav).
        public static let qwenReferenceClip = "v2.voice.qwen.referenceClip"
        /// String, the voice-gallery entry id that was active before the last switch ("previous voice"). Written by the gallery.
        public static let voiceGalleryPrevious = "v2.voice.gallery.previous"
        /// Bool, default false: the code agent may get Bash (set true only by a passing sandbox probe).
        public static let codeBashAllowed = "v2.code.bashAllowed"
        /// [String], default CodeRepoRoots.defaultRoots: folders scanned for local clones.
        public static let codeRepoRoots = "v2.code.repoRoots"
        /// String, default "~/Projects": where new project folders go and where the owner's projects are listed (ProjectsFolder).
        public static let projectsFolder = "v2.code.projectsFolder"
        /// Bool: keepRetiredRepoRootOnce has run on this Mac.
        public static let codeRetiredRepoRootChecked = "v2.code.retiredRepoRootChecked"
        /// Bool, default true: "stop" / "Hey Theo" interrupt Clicky while it talks or acts.
        public static let wakeBargeIn = "v2.wake.bargeIn"
        /// Bool, default false: also search Desktop/Documents/Downloads for repos (macOS asks the owner once).
        public static let codeSearchProtectedFolders = "v2.code.searchProtectedFolders"
        /// [String: String]: a spoken project name ("mahajan motor work") → the folder the owner picked for it.
        public static let codeProjectAliases = "v2.code.projectAliases"
        /// Bool, default true: short spoken updates (at most every 20 s) while the code agent works.
        public static let codeNarrateProgress = "v2.code.narrateProgress"
        /// Bool, default false: keep the Qwen server running from a LaunchAgent (also needs keepWarmAgentApproved).
        public static let keepWarmAgent = "v2.voice.keepWarmAgent"
        /// Bool, default false: the user said yes to installing the keep-warm LaunchAgent.
        public static let keepWarmAgentApproved = "v2.voice.keepWarmAgentApproved"
        /// Bool, default true: a click on the resting companion spark opens the
        /// Agents dashboard (the spark holds still while the pointer rests near it).
        public static let agentsSparkClickOpensDashboard = "v2.agents.sparkClickOpensDashboard"
        /// Int, finished agents kept in agents-history.json (default 50).
        public static let agentsHistoryLimit = "v2.agents.historyLimit"
        /// Bool, default true: the Dynamic Island-style pill at the top of the screen.
        public static let notchEnabled = "v2.notch.enabled"
        /// "main" (default: the display with the menu bar, screens[0]) or "cursor".
        public static let notchDisplay = "v2.notch.display"
        /// Bool, default true: hide the pill while a full-screen app covers its display.
        public static let notchHideOverFullscreen = "v2.notch.hideOverFullscreen"
        /// Bool, default true: "send this to my project …" writes the task to ~/.clicky/project-outbox.
        public static let projectEnabled = "v2.project.enabled"
        /// Bool, default true: say short updates when the project replies (thread started, done, failed).
        public static let projectSpeakUpdates = "v2.project.speakUpdates"
        /// Bool, default true (P7): listen on-device for the wake phrase ("hey theo").
        /// "stop listening" turns it off, "start listening" (push-to-talk) or the menu toggle back on.
        public static let wakeEnabled = "v2.wake.enabled"
        /// [String], default ["hey theo", "hey clicky"]: greeting + name pairs (fuzzy ASR spellings accepted).
        public static let wakePhrases = "v2.wake.phrases"
        /// "auto" (default) | "en-IN" | "en-US" (P8): the on-device wake recognizer's language. auto starts with the
        /// system locale and moves to the other English one if its requests keep failing (at most once per 10 min).
        public static let wakeLocale = "v2.wake.locale"
        /// Double, default 10 (P8): seconds after a wake turn's answer during which a command needs no wake word (0 = off).
        public static let wakeFollowUpSeconds = "v2.wake.followUpSeconds"
        /// Bool, default true (P8): simple commands (volume, media, windows, apps, tabs, scrolling…) run locally without Claude.
        public static let voiceFastPathEnabled = "v2.voice.fastPath"
        /// "subscription" (default: Claude Code's own sign-in) or "apiKey" (the Anthropic API key in the Keychain is passed as ANTHROPIC_API_KEY).
        public static let brainAuthMode = "v2.brain.authMode"
        /// String, default "": a Qwen voice server on another Mac (e.g. http://my-other-mac.local:11240). Its key is in the Keychain.
        public static let remoteVoiceServerURL = "v2.voice.remote.url"
        /// Bool, default false: silent mode. Clicky still listens and answers (captions, marks,
        /// boards, actions) but never speaks. "silent mode" / "talk again" or the panel toggle.
        public static let silentMode = "v2.voice.silent"
        /// String model id for helper workers, research and mark checks (default claude-haiku-5-5).
        public static let modelsHelper = "v2.models.helper"
        /// String model id for the code agent (default claude-sonnet-5-5).
        public static let modelsCode = "v2.models.code"
        /// "cursor" (default: the spark follows the pointer) or "docked" (it lives on its own in a corner of Claudia's screen).
        public static let sparkMode = "v2.spark.mode"
        /// String, default "Vello" ("Theo" before the rename, moved by `migrateAssistantNameIfNeeded`): what the assistant is called (UI, T3 Code, how it names itself, and "hey <name>").
        public static let assistantName = "v2.assistant.name"
        /// Colour theme of the notes panel and Claudia's UI page: "system" (default), "claude", "midnight", "paper", "neon", "forest".
        public static let uiTheme = "v2.ui.theme"
        /// The companion's look: "claude" (default), "codex", "antigravity", "grok", "orb", "star" or "atom".
        public static let sparkStyle = "v2.spark.style"
        /// String, default "": the display Claudia uses for itself (its spark, boards, notes and the windows it opens).
        /// A display's localized name; empty means wherever the pointer is.
        public static let claudiaScreenName = "v2.screen.claudia"
        /// String, default "": the updates feed (a GitHub "latest release" API URL). Empty = this build's releases repo (UpdateFeed.bundledFeedURL).
        public static let updateFeedURL = "v2.update.feedURL"
        /// Bool, default true: check for an update at launch and every 6 hours (installing always waits for the owner).
        public static let updateAutoCheck = "v2.update.autoCheck"
        /// Bool, default false: the setup window was finished once (it opens by itself until then).
        public static let setupCompleted = "v2.setup.completed"
        /// String, default "": what the bots call the owner (`OwnerName`). Empty or missing means "the owner".
        public static let ownerName = "v4.owner.name"
    }

    public static var qwenReferenceClipPath: String {
        let path = (defaults.string(forKey: Keys.qwenReferenceClip) ?? "").trimmingCharacters(in: .whitespaces)
        return path.isEmpty ? QwenTuning.referenceClipDefaultPath : path
    }

    public static var qwenSpeaker: String {
        let speaker = defaults.string(forKey: Keys.qwenSpeaker) ?? ""
        return QwenTuning.speakers.contains(speaker) ? speaker : QwenTuning.defaultSpeaker
    }

    public static var qwenInstruct: String {
        let instruct = (defaults.string(forKey: Keys.qwenInstruct) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return instruct
    }

    public static var voiceRate: Double {
        get { QwenTuning.nearestRate(to: defaults.object(forKey: Keys.voiceRate) as? Double ?? 1.0) }
        set { defaults.set(QwenTuning.nearestRate(to: newValue), forKey: Keys.voiceRate) }
    }

    public static var ttsPortOverride: Int? {
        guard let port = defaults.object(forKey: Keys.ttsPortOverride) as? Int, (1...65535).contains(port) else { return nil }
        return port
    }

    public static var claudeEffortOverride: String? {
        guard let effort = defaults.string(forKey: Keys.claudeEffortOverride), ["low", "medium", "high"].contains(effort) else { return nil }
        return effort
    }

    public enum EchoMode: String, Sendable {
        case open
        case halfDuplex
        /// Echo cancellation on the shared mic + voice engine (P6.4).
        case aec
    }

    public static var echoMode: EchoMode {
        (defaults.string(forKey: Keys.voiceEchoMode)).flatMap(EchoMode.init(rawValue:)) ?? .open
    }

    public static var captionMaxLines: Int {
        max(1, defaults.object(forKey: Keys.captionMaxLines) as? Int ?? 4)
    }

    public static var captionMaxWidth: Double {
        min(480, max(280, defaults.object(forKey: Keys.captionMaxWidth) as? Double ?? 360))
    }

    public static var captionAVOffsetMilliseconds: Double {
        defaults.object(forKey: Keys.captionAVOffsetMs) as? Double ?? 0
    }

    /// Default on: Clicky may draw a small side board for a complex concept without being asked.
    public static var isWhiteboardAutoEnabled: Bool { defaults.object(forKey: Keys.whiteboardAuto) as? Bool ?? true }
    /// "paper" | "chalk" | "dark"; anything else reads as "paper".
    public static var whiteboardTheme: String {
        let theme = defaults.string(forKey: Keys.whiteboardTheme)?.lowercased() ?? "dark"
        return ["paper", "chalk", "dark"].contains(theme) ? theme : "paper"
    }
    public static var isWhiteboardFullScreen: Bool {
        get { defaults.object(forKey: Keys.whiteboardFullScreen) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Keys.whiteboardFullScreen) }
    }
    public static var isWakeBargeInEnabled: Bool { defaults.object(forKey: Keys.wakeBargeIn) as? Bool ?? true }
    public static var searchesProtectedFolders: Bool { defaults.object(forKey: Keys.codeSearchProtectedFolders) as? Bool ?? false }
    public static var isCodeEnabled: Bool { defaults.object(forKey: Keys.codeEnabled) as? Bool ?? false }
    public static var isTypeForMeEnabled: Bool { defaults.object(forKey: Keys.typeForMeEnabled) as? Bool ?? false }
    public static var isActionsEnabled: Bool { defaults.object(forKey: Keys.actionsEnabled) as? Bool ?? true }
    public static var articleScrollOCRFallback: Bool { defaults.object(forKey: Keys.articleScrollOCRFallback) as? Bool ?? true }
    public static var articleSavesPDF: Bool { defaults.object(forKey: Keys.articleSavesPDF) as? Bool ?? true }
    /// Clamped to 5000…60000.
    public static var articleMaximumCharacters: Int {
        min(60_000, max(5_000, defaults.object(forKey: Keys.articleMaximumCharacters) as? Int ?? ArticleTextAssembler.maximumCharacters))
    }
    /// Clamped to 0.5…5 s.
    public static var actionsCountdownSeconds: Double {
        min(5, max(0.5, defaults.object(forKey: Keys.actionsCountdownSeconds) as? Double ?? 1.5))
    }

    /// Off by default: Clicky clicks, scrolls and types in Safari like any other browser. On: Safari is hands-off
    /// unless the owner names it (the old rule, for a Mac where Safari mostly plays Netflix). Netflix is hands-off either way.
    public static var actionsLeaveSafariAlone: Bool {
        get { defaults.object(forKey: Keys.actionsLeaveSafariAlone) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Keys.actionsLeaveSafariAlone) }
    }

    /// Password managers and Keychain: never read their field values.
    public static let defaultValueBlockedBundleIDs = [
        "com.apple.keychainaccess", "com.apple.Passwords", "com.agilebits.onepassword7", "com.1password.1password",
        "com.bitwarden.desktop", "com.lastpass.LastPass", "com.dashlane.dashlanephonefinal", "org.keepassxc.keepassxc",
        "com.callpod.keepermac.lite", "com.nordpass.macos.NordPass", "in.sinew.Enpass-Desktop"
    ]

    public static var valueBlockedBundleIDs: Set<String> {
        Set(defaults.stringArray(forKey: Keys.groundingValueBlockedBundleIDs) ?? defaultValueBlockedBundleIDs)
    }

    /// Chromium/Electron apps whose full AX tree is switched on while frontmost.
    public static var enhancedUIBundleIDs: Set<String> {
        Set(defaults.stringArray(forKey: Keys.groundingEnhancedUIBundleIDs) ?? EnhancedUserInterfacePolicy.defaultBundleIdentifiers)
    }

    public static var areBadgesEnabled: Bool {
        defaults.object(forKey: Keys.groundingBadges) as? Bool ?? true
    }

    public static var isVerifyWithHaikuEnabled: Bool {
        defaults.object(forKey: Keys.groundingVerifyWithHaiku) as? Bool ?? false
    }

    public static var maximumMarks: Int {
        max(1, defaults.object(forKey: Keys.marksMax) as? Int ?? 9)
    }

    public static var isMarkTrackingEnabled: Bool {
        defaults.object(forKey: Keys.marksTrackAX) as? Bool ?? true
    }

    public static var markLabelStyle: MarkLabelStyle {
        defaults.string(forKey: Keys.marksLabelStyle).flatMap(MarkLabelStyle.init(rawValue:)) ?? .attached
    }

    public enum ImageTierSetting: String, Sendable {
        case auto
        case high
        case standard

        /// The tier the cursor screen is sent at.
        public var cursorScreenTier: ImageTier { self == .standard ? .standard : .high }
    }

    /// One model's tier-probe result.
    public struct ProbeRecord: Codable, Equatable, Sendable {
        /// Set when the model sees less than we send; images get capped to it.
        public var effectiveMaxEdge: Int?
        /// The sizes probed, e.g. ["2576x1078", "1920x1080"].
        public var sizes: [String]
        /// Worst error in pixels across the probes that passed.
        public var error: Double
        public var date: Date
        /// Why effectiveMaxEdge is set (e.g. "CLI downscale").
        public var reason: String?

        public init(effectiveMaxEdge: Int?, sizes: [String], error: Double, date: Date, reason: String? = nil) {
            self.effectiveMaxEdge = effectiveMaxEdge
            self.sizes = sizes
            self.error = error
            self.date = date
            self.reason = reason
        }
    }

    private static var defaults: UserDefaults { .standard }

    /// The saved preference. The startup geometry self-check can turn
    /// grounding off for one session without ever writing this.
    public static var isGroundingEnabled: Bool {
        defaults.object(forKey: Keys.groundingEnabled) as? Bool ?? true
    }

    public static var imageTier: ImageTierSetting {
        ImageTierSetting(rawValue: defaults.string(forKey: Keys.groundingImageTier) ?? "") ?? .auto
    }

    /// Tier-probe results keyed by resolved model id.
    public static var probeRecords: [String: ProbeRecord] {
        get {
            guard let probeData = defaults.data(forKey: Keys.groundingProbe) else { return [:] }
            return (try? JSONDecoder().decode([String: ProbeRecord].self, from: probeData)) ?? [:]
        }
        set {
            guard let probeData = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(probeData, forKey: Keys.groundingProbe)
        }
    }

    public static func effectiveMaxEdge(forModelIdentifier modelIdentifier: String?) -> Int? {
        guard let modelIdentifier else { return nil }
        return probeRecords[modelIdentifier]?.effectiveMaxEdge
    }

    // MARK: - P5 Code mode

    /// The home folder itself is scanned one level deep, ~/Projects and ~/Developer three, the rest two (LocalRepoIndexer.maximumDepth(forRoot:)).
    public static let defaultCodeRepoRoots = ["~/Projects", "~/Developer", "~", "~/Documents", "~/Downloads"]
    public static var isKeepWarmAgentEnabled: Bool { defaults.object(forKey: Keys.keepWarmAgent) as? Bool ?? false }
    public static var isKeepWarmAgentApproved: Bool { defaults.object(forKey: Keys.keepWarmAgentApproved) as? Bool ?? false }
    public static var isCodeBashAllowed: Bool { defaults.object(forKey: Keys.codeBashAllowed) as? Bool ?? false }
    public static var codeRepoRoots: [String] {
        defaults.stringArray(forKey: Keys.codeRepoRoots)
            ?? CodeRepoRoots.defaultRoots(projectsFolderSetting: defaults.string(forKey: Keys.projectsFolder), homeDirectory: NSHomeDirectory())
    }

    /// Once per Mac: a Mac that scanned ~/jstest by default before keeps scanning it (CodeRepoRoots.rootsToKeepEarlierDefault).
    public static func keepRetiredRepoRootOnce(homeDirectory: String = NSHomeDirectory()) {
        guard !defaults.bool(forKey: Keys.codeRetiredRepoRootChecked) else { return }
        defaults.set(true, forKey: Keys.codeRetiredRepoRootChecked)
        let retiredRootPath = ProjectsFolder.resolvedPath(setting: CodeRepoRoots.retiredDefaultRoot, homeDirectory: homeDirectory)
        var isDirectory: ObjCBool = false
        let retiredRootExists = FileManager.default.fileExists(atPath: retiredRootPath, isDirectory: &isDirectory) && isDirectory.boolValue
        if let rootsToSave = CodeRepoRoots.rootsToKeepEarlierDefault(savedRoots: defaults.stringArray(forKey: Keys.codeRepoRoots), retiredRootExists: retiredRootExists) {
            defaults.set(rootsToSave, forKey: Keys.codeRepoRoots)
        }
    }

    /// What the projects folder setting holds ("~/Projects" unless the owner changed it).
    public static var projectsFolderSetting: String {
        get {
            let saved = (defaults.string(forKey: Keys.projectsFolder) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return saved.isEmpty ? ProjectsFolder.defaultSetting : saved
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed == ProjectsFolder.defaultSetting {
                defaults.removeObject(forKey: Keys.projectsFolder)
            } else {
                defaults.set(trimmed, forKey: Keys.projectsFolder)
            }
        }
    }

    /// The projects folder as an absolute path in `homeDirectory`. Not created here: whoever makes the first project makes it.
    public static func projectsFolderPath(homeDirectory: String = NSHomeDirectory()) -> String {
        ProjectsFolder.resolvedPath(setting: projectsFolderSetting, homeDirectory: homeDirectory)
    }
    /// The owner's project picks (ProjectAliasBook): an alias match wins outright.
    public static var projectAliases: [String: String] {
        (defaults.dictionary(forKey: Keys.codeProjectAliases) as? [String: String]) ?? [:]
    }
    public static func saveProjectAlias(spokenName: String, path: String) {
        defaults.set(ProjectAliasBook.adding(spokenName: spokenName, path: path, to: projectAliases), forKey: Keys.codeProjectAliases)
    }
    public static func removeProjectAlias(key aliasKey: String) {
        defaults.set(ProjectAliasBook.removing(key: aliasKey, from: projectAliases), forKey: Keys.codeProjectAliases)
    }
    /// Off unless asked for: the catcher sits above every app wherever the spark rests, so a click meant for the control under the spark opened the Agents window instead.
    public static var isAgentsSparkClickEnabled: Bool { defaults.object(forKey: Keys.agentsSparkClickOpensDashboard) as? Bool ?? false }
    public static var agentsHistoryLimit: Int { min(500, max(10, defaults.object(forKey: Keys.agentsHistoryLimit) as? Int ?? AgentStore.defaultMaximumFinishedRecords)) }
    public static var isCodeProgressNarrationEnabled: Bool { defaults.object(forKey: Keys.codeNarrateProgress) as? Bool ?? true }

    // MARK: - Notch

    /// Which display the notch pill sits on.
    public enum NotchDisplayChoice: String, CaseIterable, Sendable {
        /// screens[0], the display with the menu bar (never NSScreen.main, which follows focus).
        case main
        /// The display the pointer is on.
        case cursor
    }

    public static var isNotchEnabled: Bool { defaults.object(forKey: Keys.notchEnabled) as? Bool ?? true }
    public static var notchDisplay: NotchDisplayChoice {
        defaults.string(forKey: Keys.notchDisplay).flatMap(NotchDisplayChoice.init(rawValue:)) ?? .main
    }
    public static var isNotchHiddenOverFullScreen: Bool { defaults.object(forKey: Keys.notchHideOverFullscreen) as? Bool ?? true }

    // MARK: - Project bridge

    public static var isProjectBridgeEnabled: Bool { defaults.object(forKey: Keys.projectEnabled) as? Bool ?? true }
    public static var isProjectSpeakUpdatesEnabled: Bool { defaults.object(forKey: Keys.projectSpeakUpdates) as? Bool ?? true }

    // MARK: - P7 Wake word

    public static var isWakeWordEnabled: Bool {
        get { defaults.object(forKey: Keys.wakeEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.wakeEnabled) }
    }
    public static var wakePhrases: [String] {
        let phrases = (defaults.stringArray(forKey: Keys.wakePhrases) ?? WakeWordMatcher.defaultPhrases)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        // "hey <name>" always wakes the assistant by the name the owner gave it.
        let namePhrase = "hey " + assistantName.lowercased()
        return phrases.contains(namePhrase) ? phrases : phrases + [namePhrase]
    }

    public static var wakeLocaleSetting: WakeLocaleSetting { WakeLocaleSetting.parse(defaults.string(forKey: Keys.wakeLocale)) }
    /// Clamped to 0…30 s; 0 turns the follow-up window off.
    public static var wakeFollowUpSeconds: Double {
        min(30, max(0, defaults.object(forKey: Keys.wakeFollowUpSeconds) as? Double ?? WakeFollowUpWindow.defaultListenSeconds))
    }
    public static var isVoiceFastPathEnabled: Bool { defaults.object(forKey: Keys.voiceFastPathEnabled) as? Bool ?? true }

    // MARK: - P6.2 Type this for me

    /// Password managers and Keychain Access (the same list as valueBlockedBundleIDs).
    public static let defaultTypeForMeBlockedBundleIDs = defaultValueBlockedBundleIDs
    public static var typeForMeBlockedBundleIDs: Set<String> {
        Set(defaults.stringArray(forKey: Keys.typeForMeBlockedBundleIDs) ?? defaultTypeForMeBlockedBundleIDs)
    }

    // MARK: - Setup (brain sign-in and voice server)

    public enum BrainAuthMode: String, CaseIterable, Sendable {
        /// Claude Code's own sign-in (`claude auth login`, Pro or Max plan).
        case subscription
        /// An Anthropic API key from the Keychain, passed to Claude Code as ANTHROPIC_API_KEY.
        case apiKey
    }

    public static var brainAuthMode: BrainAuthMode {
        get { defaults.string(forKey: Keys.brainAuthMode).flatMap(BrainAuthMode.init(rawValue:)) ?? .subscription }
        set { defaults.set(newValue.rawValue, forKey: Keys.brainAuthMode) }
    }

    /// The other Mac's voice server, or nil when the voice runs on this Mac.
    public static var remoteVoiceServerURL: URL? {
        get {
            let text = (defaults.string(forKey: Keys.remoteVoiceServerURL) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, let url = URL(string: text), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", url.host != nil else { return nil }
            return url
        }
        set { defaults.set(newValue?.absoluteString ?? "", forKey: Keys.remoteVoiceServerURL) }
    }

    public static var isSilentModeEnabled: Bool {
        get { defaults.object(forKey: Keys.silentMode) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Keys.silentMode) }
    }

    public enum SparkMode: String, CaseIterable, Sendable {
        case cursor
        case docked
    }

    public static var sparkMode: SparkMode {
        get { defaults.string(forKey: Keys.sparkMode).flatMap(SparkMode.init(rawValue:)) ?? .cursor }
        set { defaults.set(newValue.rawValue, forKey: Keys.sparkMode) }
    }

    public static var assistantName: String {
        get {
            let name = (defaults.string(forKey: Keys.assistantName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "Vello" : String(name.prefix(32))
        }
        set { defaults.set(newValue, forKey: Keys.assistantName) }
    }

    public static var uiTheme: ClaudiaTheme {
        get { defaults.string(forKey: Keys.uiTheme).flatMap(ClaudiaTheme.init(rawValue:)) ?? .system }
        set { defaults.set(newValue.rawValue, forKey: Keys.uiTheme) }
    }

    public static var sparkStyle: CompanionIconStyle {
        get { defaults.string(forKey: Keys.sparkStyle).flatMap(CompanionIconStyle.init(rawValue:)) ?? .vellionix }
        set { defaults.set(newValue.rawValue, forKey: Keys.sparkStyle) }
    }

    public static var claudiaScreenName: String {
        get { (defaults.string(forKey: Keys.claudiaScreenName) ?? "").trimmingCharacters(in: .whitespaces) }
        set { defaults.set(newValue, forKey: Keys.claudiaScreenName) }
    }

    /// Where this Mac checks for updates: the saved feed if there is one, else this build's releases repo.
    /// Nil when neither is set (a build made without THEO_RELEASES_REPO).
    public static var updateFeedURL: URL? {
        let text = (defaults.string(forKey: Keys.updateFeedURL) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // https only (plain http just for a loopback test feed).
        return URL(string: text).flatMap { $0.scheme == "https" || ($0.scheme == "http" && $0.host == "127.0.0.1") ? $0 : nil } ?? UpdateFeed.bundledFeedURL
    }
    public static var isUpdateAutoCheckEnabled: Bool { defaults.object(forKey: Keys.updateAutoCheck) as? Bool ?? true }

    /// Where Theo's pill lives: hanging from the top like a notch, floating anywhere (drag it), or in a corner.
    public enum IslandPlacement: String, CaseIterable, Sendable {
        case notch, floating, corner
        public var displayName: String {
            switch self {
            case .notch: return "Notch (top centre)"
            case .floating: return "Floating (drag it anywhere)"
            case .corner: return "Top-right corner"
            }
        }
    }

    public static var islandPlacement: IslandPlacement {
        get { IslandPlacement(rawValue: defaults.string(forKey: "v2.island.placement") ?? "") ?? .notch }
        set { defaults.set(newValue.rawValue, forKey: "v2.island.placement") }
    }

    /// The floating pill's top-centre, in global AppKit points (nil until it's dragged).
    public static var islandFloatingAnchor: CGPoint? {
        get {
            guard let values = defaults.array(forKey: "v2.island.anchor") as? [Double], values.count == 2 else { return nil }
            return CGPoint(x: values[0], y: values[1])
        }
        set { defaults.set(newValue.map { [Double($0.x), Double($0.y)] }, forKey: "v2.island.anchor") }
    }

    /// Default true: Theo has a Dock icon and its own window; false keeps it in the menu bar only.
    public static var showsInDock: Bool {
        get { defaults.object(forKey: "v2.app.showsInDock") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "v2.app.showsInDock") }
    }

    /// The Setup guide step reached, so a relaunch resumes there.
    public static var setupGuideStep: Int {
        get { defaults.integer(forKey: "v2.setup.guideStep") }
        set { defaults.set(newValue, forKey: "v2.setup.guideStep") }
    }

    /// True once the owner picked a brain in the Setup guide (nothing is preselected before that).
    public static var setupGuideBrainChosen: Bool {
        get { defaults.bool(forKey: "v2.setup.guideBrainChosen") }
        set { defaults.set(newValue, forKey: "v2.setup.guideBrainChosen") }
    }

    public static var isSetupCompleted: Bool {
        get { defaults.object(forKey: Keys.setupCompleted) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Keys.setupCompleted) }
    }

    /// What the bots call the owner: the saved name, or "the owner" until one is given (`OwnerName`).
    public static var ownerName: String {
        get { OwnerName.resolved(saved: defaults.string(forKey: Keys.ownerName)) }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.ownerName) }
    }

    /// The name as typed, for setup's and Settings' field: empty when none is saved.
    public static var savedOwnerName: String { defaults.string(forKey: Keys.ownerName) ?? "" }

    /// Once, at launch: the assistant was called Theo before the rename, so a Mac that saved that name (Setup saves the
    /// default) now calls it Vello. Any other name the owner typed stays.
    public static func migrateAssistantNameIfNeeded() {
        let savedName = (defaults.string(forKey: Keys.assistantName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if savedName == "Theo" { defaults.set("Vello", forKey: Keys.assistantName) }
    }

    /// Once, at launch: a Mac that finished setup before the name was a setting keeps the name its bots knew.
    public static func migrateOwnerNameIfNeeded() {
        let savedValueExists = defaults.object(forKey: Keys.ownerName) != nil
        if let migratedName = OwnerName.migratedName(savedValueExists: savedValueExists, setupCompleted: isSetupCompleted) {
            defaults.set(migratedName, forKey: Keys.ownerName)
        }
    }

    /// The API key for Claude Code when the owner picked API-key mode, else nil.
    public static var anthropicAPIKeyForCalls: String? {
        guard brainAuthMode == .apiKey else { return nil }
        return ClickySecrets.read(.anthropicAPIKey)
    }
}
