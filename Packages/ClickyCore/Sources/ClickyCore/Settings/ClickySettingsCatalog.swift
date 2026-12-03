//
//  ClickySettingsCatalog.swift
//  ClickyCore
//
//  Every v2 key (and the pre-v2 keys v2 reuses), with the control the
//  Diagnostics window edits it with and its default. The defaults here
//  mirror the accessors in ClickySettings.swift; a test checks both that
//  every `v2.` key in that file is listed here and that the defaults fit.
//

import Foundation

public struct ClickySettingsEntry: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case toggle(defaultValue: Bool)
        case choice(options: [String], defaultValue: String)
        case integer(defaultValue: Int, range: ClosedRange<Int>, step: Int)
        case number(defaultValue: Double, range: ClosedRange<Double>, step: Double)
        case text(defaultValue: String)
        case textList(defaultValue: [String])
        /// JSON the app writes for itself (e.g. the tier-probe records). Shown read-only.
        case internalData
    }

    public let key: String
    public let kind: Kind
    /// One short line for the settings row.
    public let explanation: String

    /// The settings section the row sits in: the word after `v2.`, or "pre-v2" for reused keys.
    public var sectionName: String {
        let components = key.split(separator: ".")
        return components.first == "v2" && components.count > 1 ? String(components[1]) : "pre-v2"
    }
}

public enum ClickySettingsCatalog {
    public static let entries: [ClickySettingsEntry] = [
        // Pre-v2 keys, reused.
        ClickySettingsEntry(key: ClickySettings.LegacyKeys.usesQwenLocalVoice, kind: .toggle(defaultValue: true),
                            explanation: "Speak with the local Qwen voice (falls back to the Mac voice when off or unavailable)."),
        ClickySettingsEntry(key: ClickySettings.LegacyKeys.selectedSpeechVoiceIdentifier, kind: .text(defaultValue: ""),
                            explanation: "Mac voice identifier used by the fallback voice. Empty means the automatic choice."),

        // Grounding (element ids on screenshots).
        ClickySettingsEntry(key: ClickySettings.Keys.groundingEnabled, kind: .toggle(defaultValue: true),
                            explanation: "Read the accessibility tree and badge elements on screenshots."),
        ClickySettingsEntry(key: ClickySettings.Keys.groundingImageTier, kind: .choice(options: ["auto", "high", "standard"], defaultValue: "auto"),
                            explanation: "Image size sent for the cursor screen. Auto uses the tier probe result."),
        ClickySettingsEntry(key: ClickySettings.Keys.groundingProbe, kind: .internalData,
                            explanation: "Tier-probe results per model. Written by the probe, not edited here."),
        ClickySettingsEntry(key: ClickySettings.Keys.groundingBadges, kind: .toggle(defaultValue: true),
                            explanation: "Draw id badges on the screenshots (A/B switch)."),
        ClickySettingsEntry(key: ClickySettings.Keys.groundingValueBlockedBundleIDs, kind: .textList(defaultValue: ClickySettings.defaultValueBlockedBundleIDs),
                            explanation: "Bundle ids whose field values are never read. Comma separated."),
        ClickySettingsEntry(key: ClickySettings.Keys.groundingEnhancedUIBundleIDs, kind: .textList(defaultValue: EnhancedUserInterfacePolicy.defaultBundleIdentifiers),
                            explanation: "Apps that get AXEnhancedUserInterface while in front (\"electron\" = any Electron app). Comma separated."),
        ClickySettingsEntry(key: ClickySettings.Keys.groundingVerifyWithHaiku, kind: .toggle(defaultValue: false),
                            explanation: "Ask Haiku to check tentative marks on a zoomed crop."),

        // Marks.
        ClickySettingsEntry(key: ClickySettings.Keys.marksMax, kind: .integer(defaultValue: 9, range: 1...30, step: 1),
                            explanation: "Most marks on screen at once; the oldest goes first."),
        ClickySettingsEntry(key: ClickySettings.Keys.marksTrackAX, kind: .toggle(defaultValue: true),
                            explanation: "Follow marks on accessibility elements as they scroll or move."),
        ClickySettingsEntry(key: ClickySettings.Keys.marksLabelStyle, kind: .choice(options: ["attached", "nearCursor", "column"], defaultValue: "attached"),
                            explanation: "attached: each mark's note in a small pill right beside it (chip + bubble legend when there's no room). nearCursor: numbered chips on the marks, their words in the caption bubble. column: labels in a column with leaders."),

        // Voice.
        ClickySettingsEntry(key: ClickySettings.Keys.voiceEchoMode, kind: .choice(options: ["open", "halfDuplex", "aec"], defaultValue: "open"),
                            explanation: "open keeps the mic live while Pointer Assistant talks; halfDuplex mutes it; aec cancels Pointer Assistant's own voice."),
        ClickySettingsEntry(key: ClickySettings.Keys.qwenSpeaker, kind: .choice(options: QwenTuning.speakers, defaultValue: QwenTuning.defaultSpeaker),
                            explanation: "Qwen CustomVoice speaker. The Base model ignores it."),
        ClickySettingsEntry(key: ClickySettings.Keys.qwenInstruct, kind: .text(defaultValue: ""),
                            explanation: "Qwen style instruction. Empty means the speaker's own delivery."),
        ClickySettingsEntry(key: ClickySettings.Keys.qwenReferenceClip, kind: .text(defaultValue: ""),
                            explanation: "WAV the Qwen voice is cloned from. Empty means \(QwenTuning.referenceClipDefaultPath)."),
        ClickySettingsEntry(key: ClickySettings.Keys.voiceGalleryPrevious, kind: .text(defaultValue: ""),
                            explanation: "Voice-gallery id that was active before the last switch (\"previous voice\" goes back to it). Written by the gallery."),
        ClickySettingsEntry(key: ClickySettings.Keys.voiceRate, kind: .number(defaultValue: 1.0, range: 0.85...1.3, step: 0.15),
                            explanation: "Playback rate for both voices (0.85, 1.0, 1.15 or 1.3)."),
        ClickySettingsEntry(key: ClickySettings.Keys.ttsPortOverride, kind: .integer(defaultValue: 0, range: 0...65535, step: 1),
                            explanation: "Debug: Qwen port instead of 11234. 0 means off; a closed port tests the Apple fallback."),

        ClickySettingsEntry(key: ClickySettings.Keys.keepWarmAgent, kind: .toggle(defaultValue: false),
                            explanation: "Keep the Qwen server running from a LaunchAgent. Install also needs the approval below."),
        ClickySettingsEntry(key: ClickySettings.Keys.keepWarmAgentApproved, kind: .toggle(defaultValue: false),
                            explanation: "Set after you approve installing the keep-warm LaunchAgent."),

        // Captions.
        ClickySettingsEntry(key: ClickySettings.Keys.captionMaxLines, kind: .integer(defaultValue: 4, range: 1...10, step: 1),
                            explanation: "Caption bubble lines."),
        ClickySettingsEntry(key: ClickySettings.Keys.captionMaxWidth, kind: .number(defaultValue: 360, range: 280...480, step: 10),
                            explanation: "Caption bubble width in points."),
        ClickySettingsEntry(key: ClickySettings.Keys.captionAVOffsetMs, kind: .number(defaultValue: 0, range: -1000...1000, step: 10),
                            explanation: "Milliseconds added to the Qwen audio clock for captions."),

        // Whiteboard.
        ClickySettingsEntry(key: ClickySettings.Keys.whiteboardAuto, kind: .toggle(defaultValue: true),
                            explanation: "Gate for the whiteboard prompt section (off by default)."),
        ClickySettingsEntry(key: ClickySettings.Keys.whiteboardTheme, kind: .choice(options: ["paper", "chalk", "dark"], defaultValue: "dark"),
                            explanation: "The board's look."),
        ClickySettingsEntry(key: ClickySettings.Keys.whiteboardFullScreen, kind: .toggle(defaultValue: false),
                            explanation: "The board panel fills the screen's visible frame."),

        // Code mode.
        ClickySettingsEntry(key: ClickySettings.Keys.codeEnabled, kind: .toggle(defaultValue: false),
                            explanation: "Turn on Code mode. You can also say \"turn on code mode\" or \"turn off code mode\"."),
        ClickySettingsEntry(key: ClickySettings.Keys.codeBashAllowed, kind: .toggle(defaultValue: false),
                            explanation: "Let the code agent use Bash (allowlisted test/build/git commands only). Only a passing sandbox probe (Tools/codeprobe.sh --write-setting) should turn this on."),
        ClickySettingsEntry(key: ClickySettings.Keys.wakeBargeIn, kind: .toggle(defaultValue: true),
                            explanation: "Say \"stop\" or \"Hey Vello\" while Pointer Assistant talks or works to interrupt it."),
        ClickySettingsEntry(key: ClickySettings.Keys.codeSearchProtectedFolders, kind: .toggle(defaultValue: false),
                            explanation: "Also look for your projects in Desktop, Documents and Downloads (macOS asks once). Off: only your home folder's top level and your projects folder."),
        ClickySettingsEntry(key: ClickySettings.Keys.codeRepoRoots, kind: .textList(defaultValue: ClickySettings.defaultCodeRepoRoots),
                            explanation: "Folders scanned for local clones (~ one level deep, the projects folder and ~/Developer three, others two). Comma separated. Unset: these, with the projects folder first if it's elsewhere."),
        ClickySettingsEntry(key: ClickySettings.Keys.projectsFolder, kind: .text(defaultValue: ProjectsFolder.defaultSetting),
                            explanation: "Where new project folders go, and where your projects are listed for bots and coding runs. Made when the first project needs it."),
        ClickySettingsEntry(key: ClickySettings.Keys.codeRetiredRepoRootChecked, kind: .internalData,
                            explanation: "Set once the upgrade check for the old ~/jstest default has run on this Mac."),
        ClickySettingsEntry(key: ClickySettings.Keys.codeProjectAliases, kind: .internalData,
                            explanation: "Project names you picked a folder for (\"send this to the X project\"). Change them in the Agents window."),
        ClickySettingsEntry(key: ClickySettings.Keys.codeNarrateProgress, kind: .toggle(defaultValue: true),
                            explanation: "Say short progress updates (at most every 20 seconds) while the code agent works."),

        // Agents dashboard.
        ClickySettingsEntry(key: ClickySettings.Keys.agentsSparkClickOpensDashboard, kind: .toggle(defaultValue: false),
                            explanation: "Clicking the companion spark opens the Agents dashboard. The spark holds still while the pointer rests near it so it can be clicked. Off by default because the click catcher can take clicks meant for what's under the spark."),
        ClickySettingsEntry(key: ClickySettings.Keys.agentsHistoryLimit, kind: .integer(defaultValue: 50, range: 10...500, step: 10),
                            explanation: "Finished agents kept in the dashboard's history (agents-history.json)."),

        // Notch.
        ClickySettingsEntry(key: ClickySettings.Keys.notchEnabled, kind: .toggle(defaultValue: true),
                            explanation: "Show the Pointer Assistant pill at the top centre of the screen (hover it for agents, the caption and quick actions)."),
        ClickySettingsEntry(key: ClickySettings.Keys.notchDisplay, kind: .choice(options: ClickySettings.NotchDisplayChoice.allCases.map(\.rawValue), defaultValue: "main"),
                            explanation: "main: the display with the menu bar. cursor: the display the pointer is on."),
        ClickySettingsEntry(key: ClickySettings.Keys.notchHideOverFullscreen, kind: .toggle(defaultValue: true),
                            explanation: "Hide the pill while a full-screen app (a video, a game) covers its display."),

        // Project bridge.
        ClickySettingsEntry(key: ClickySettings.Keys.projectEnabled, kind: .toggle(defaultValue: true),
                            explanation: "Say \"send this to my project …\" to hand a task to your project coordinator (writes ~/.clicky/project-outbox)."),
        ClickySettingsEntry(key: ClickySettings.Keys.projectSpeakUpdates, kind: .toggle(defaultValue: true),
                            explanation: "Say a short update when your project replies (thread started, done, couldn't do it)."),

        // Wake word (P7).
        ClickySettingsEntry(key: ClickySettings.Keys.wakeEnabled, kind: .toggle(defaultValue: true),
                            explanation: "Listen on-device for the wake phrase. Say \"stop listening\" to turn it off, \"start listening\" (push-to-talk) or the menu to turn it back on."),
        ClickySettingsEntry(key: ClickySettings.Keys.wakePhrases, kind: .textList(defaultValue: WakeWordMatcher.defaultPhrases),
                            explanation: "Wake phrases: a greeting and a name. Vello's names (\"hey vello\") start a call with Vello; the others (\"hey pointer\", \"hey claudia\") wake Pointer Assistant. Close spellings and hi/okay count too. Comma separated."),
        ClickySettingsEntry(key: ClickySettings.Keys.wakeLocale, kind: .choice(options: ["auto", "en-IN", "en-US"], defaultValue: "auto"),
                            explanation: "The wake recognizer's language (on-device only). auto tries the other English one if this one keeps failing."),
        ClickySettingsEntry(key: ClickySettings.Keys.wakeFollowUpSeconds, kind: .number(defaultValue: 10, range: 0...30, step: 1),
                            explanation: "After a wake turn is answered, how long Pointer Assistant keeps listening for another command without the wake word (0 = off). \"that's all\" ends it."),
        ClickySettingsEntry(key: ClickySettings.Keys.voiceFastPathEnabled, kind: .toggle(defaultValue: true),
                            explanation: "Do simple spoken commands right away on the Mac (volume, play/pause, snap windows, switch apps, new tab, scroll, lock…) without asking Claude."),
        // Actions (P7).
        ClickySettingsEntry(key: ClickySettings.Keys.actionsEnabled, kind: .toggle(defaultValue: true),
                            explanation: "Let Pointer Assistant do things on screen when asked: open apps and links, search, click, type, highlight, summarize (with safety tiers)."),
        ClickySettingsEntry(key: ClickySettings.Keys.actionsCountdownSeconds, kind: .number(defaultValue: 1.5, range: 0.5...5, step: 0.5),
                            explanation: "Seconds Pointer Assistant shows a typing or click step before doing it (any key, mouse move or \"stop\" cancels)."),
        ClickySettingsEntry(key: ClickySettings.Keys.actionsLeaveSafariAlone, kind: .toggle(defaultValue: false),
                            explanation: "Leave Safari alone unless you name it (no clicks, keys or scrolling there). Netflix windows are always left alone unless named."),
        // Article highlights and notes (P8).
        ClickySettingsEntry(key: ClickySettings.Keys.articleScrollOCRFallback, kind: .toggle(defaultValue: true),
                            explanation: "When a page has no readable text, let Pointer Assistant scroll the article and read it from screenshots (it scrolls back; never clicks or types)."),
        ClickySettingsEntry(key: ClickySettings.Keys.articleSavesPDF, kind: .toggle(defaultValue: true),
                            explanation: "\"Save my notes\" also writes a PDF next to the Markdown file in ~/Vello Notes."),
        ClickySettingsEntry(key: ClickySettings.Keys.articleMaximumCharacters, kind: .integer(defaultValue: 30_000, range: 5_000...60_000, step: 5_000),
                            explanation: "The most characters of an article Pointer Assistant reads and sends to Claude for highlights and notes."),

        // Setup (brain sign-in and voice server).
        ClickySettingsEntry(key: ClickySettings.Keys.brainAuthMode, kind: .choice(options: ClickySettings.BrainAuthMode.allCases.map(\.rawValue), defaultValue: "subscription"),
                            explanation: "subscription: Claude Code's own sign-in. apiKey: the Anthropic API key saved in Setup."),
        ClickySettingsEntry(key: ClickySettings.Keys.remoteVoiceServerURL, kind: .text(defaultValue: ""),
                            explanation: "A Qwen voice server on another Mac (set in Setup). Empty means this Mac's own voice."),
        ClickySettingsEntry(key: ClickySettings.Keys.silentMode, kind: .toggle(defaultValue: false),
                            explanation: "Silent mode: answers show as captions, marks and boards, but Pointer Assistant never speaks."),
        ClickySettingsEntry(key: ClickySettings.Keys.modelsHelper, kind: .text(defaultValue: ""),
                            explanation: "Model for helper workers, research, mark checks and Pointer Assistant's team. Empty: a cheap model of the main brain (Haiku on Claude, the main model itself on any other brain)."),
        ClickySettingsEntry(key: ClickySettings.Keys.modelsCode, kind: .text(defaultValue: ClickyModels.sonnet),
                            explanation: "Model id for the Claude Code agent that edits code."),
        ClickySettingsEntry(key: ClickySettings.Keys.sparkMode, kind: .choice(options: ClickySettings.SparkMode.allCases.map(\.rawValue), defaultValue: "cursor"),
                            explanation: "cursor: the spark follows your pointer. docked: it lives on its own in a corner of Vello's screen."),
        ClickySettingsEntry(key: ClickySettings.Keys.assistantName, kind: .text(defaultValue: "Vello"),
                            explanation: "The assistant's name: shown in T3 Code and Setup, used when it talks about itself, and \"hey <name>\" wakes it."),
        ClickySettingsEntry(key: "v2.island.placement", kind: .choice(options: ClickySettings.IslandPlacement.allCases.map(\.rawValue), defaultValue: "notch"),
                            explanation: "Where Vello's pill lives: notch (top centre), floating (drag it anywhere) or corner (top right)."),
        ClickySettingsEntry(key: "v2.island.anchor", kind: .internalData,
                            explanation: "The floating pill's top-centre point, saved when you drag it."),
        ClickySettingsEntry(key: "v2.app.showsInDock", kind: .toggle(defaultValue: true),
                            explanation: "Vello has a Dock icon and its own window. Off: menu bar only."),
        ClickySettingsEntry(key: "v2.setup.guideStep", kind: .internalData,
                            explanation: "The Setup guide step reached, so it resumes there."),
        ClickySettingsEntry(key: "v2.setup.guideBrainChosen", kind: .toggle(defaultValue: false),
                            explanation: "Set once you pick a brain in the Setup guide (nothing is preselected before)."),
        ClickySettingsEntry(key: ClickySettings.Keys.uiTheme, kind: .choice(options: ClaudiaTheme.allCases.map(\.rawValue), defaultValue: "system"),
                            explanation: "Colour theme of the notes panel and Vello's page in T3 Code."),
        ClickySettingsEntry(key: ClickySettings.Keys.sparkStyle, kind: .choice(options: CompanionIconStyle.allCases.map(\.rawValue), defaultValue: "vellionix"),
                            explanation: "The companion's look and spin: the Vellionix V, Claude spark, Codex-, Antigravity- or Grok-style, or a custom orb, star or atom."),
        ClickySettingsEntry(key: ClickySettings.Keys.claudiaScreenName, kind: .text(defaultValue: ""),
                            explanation: "The display Vello uses for itself (spark, boards, notes, windows it opens). Empty: wherever your pointer is."),
        ClickySettingsEntry(key: ClickySettings.Keys.updateFeedURL, kind: .text(defaultValue: ""),
                            explanation: "Where updates come from (a GitHub latest-release API URL). Empty means Vello's updates repo."),
        ClickySettingsEntry(key: ClickySettings.Keys.updateAutoCheck, kind: .toggle(defaultValue: true),
                            explanation: "Check for an update at launch and every 6 hours. Installing always waits for you to press Update."),
        ClickySettingsEntry(key: ClickySettings.Keys.setupCompleted, kind: .toggle(defaultValue: false),
                            explanation: "The Setup window was finished once (it opens by itself until then)."),

        // Other.
        ClickySettingsEntry(key: ClickySettings.Keys.typeForMeEnabled, kind: .toggle(defaultValue: false),
                            explanation: "Turn on the type-for-me feature."),
        ClickySettingsEntry(key: ClickySettings.Keys.typeForMeBlockedBundleIDs, kind: .textList(defaultValue: Array(ClickySettings.defaultTypeForMeBlockedBundleIDs)),
                            explanation: "Apps Pointer Assistant never types into (Copy only). Comma separated bundle ids."),
        ClickySettingsEntry(key: ClickySettings.Keys.claudeEffortOverride, kind: .choice(options: ["", "low", "medium", "high"], defaultValue: ""),
                            explanation: "Forces --effort for every answer (evals). Empty means no override."),
    ]
}
