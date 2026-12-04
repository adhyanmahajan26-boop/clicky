//
//  MeetRoomController.swift
//  leanring-buddy
//
//  Vello in a Google Meet, in the bot's browser on its own Google account. Opens the meeting link there, then reads the
//  page through Accessibility about once a second (`MeetAXNode`, rules in ClickyCore `Meet/MeetRoom.swift`): turns the
//  camera off, joins, turns captions on, opens the people list, and from then on keeps who is in the call and Meet's
//  captions as a who-said-what transcript. It presses Meet's own buttons to share Vello's whiteboard or the screen, stop
//  sharing and leave. The sound of the meeting is TheoCallAudio's (the bot's browser tapped, Vello's voice into BlackHole).
//
//  The whiteboard is shared by window title: a bot's browser Vello starts itself gets
//  `--auto-select-desktop-capture-source=Vello Whiteboard`, so Meet's "Share screen" picks the board's window with no
//  picker. A browser that was already open shows Chrome's picker, which Vello answers through Accessibility too.
//

import AppKit
import ApplicationServices
import ClickyCore
import Combine
import Foundation

@MainActor
final class MeetRoomController: ObservableObject {
    /// The whiteboard's window title, which the bot's browser picks to share.
    static let whiteboardWindowTitle = "Vello Whiteboard"
    /// How often the page is read.
    static let readSeconds = 1.0
    /// Read at most this many nodes of the page each time (Meet's call page has a few thousand).
    static let mostNodesRead = 9_000

    @Published private(set) var pageState: MeetPageState = .notFound
    @Published private(set) var participants: [String] = []
    @Published private(set) var isSharing = false
    @Published private(set) var problem: String?
    private(set) var transcript = MeetCaptionTranscript()
    private(set) var lastPage: MeetAXNode?

    let link: URL
    let code: String
    let selfName: String
    let ownerNames: [String]
    var mode: MeetMode
    let startedAt = Date()
    /// Lines of the transcript that became final.
    var onFinishedLines: (([MeetTranscriptEntry]) -> Void)?
    /// The meeting ended, Vello left or was removed.
    var onEnded: (() -> Void)?
    var onStateChanged: ((MeetPageState) -> Void)?

    private let browser: BotBrowserApp?
    /// A test profile with no browser: pages come in through `feedPage`.
    private let isFedByTests: Bool
    private var readTask: Task<Void, Never>?
    private var isReading = false
    /// Buttons of the last page read, by path, for pressing.
    private var buttons: [String: AXUIElement] = [:]
    private var didTurnCameraOff = false
    private var didPressJoin = false
    private var captionsTries = 0
    private var didOpenPeople = false
    private var wasInCall = false
    private var notFoundSince: Date?
    private var hasEnded = false

    init(link: URL, selfName: String, ownerNames: [String], mode: MeetMode, browser: BotBrowserApp?, isFedByTests: Bool) {
        self.link = link
        code = MeetLink.code(of: link)
        self.selfName = selfName
        self.ownerNames = ownerNames
        self.mode = mode
        self.browser = browser
        self.isFedByTests = isFedByTests
    }

    // MARK: Joining

    /// Opens the link in the bot's browser and starts reading the page.
    func open() {
        if !isFedByTests {
            guard let browser, let appURL = MeetSettings.appURL(of: browser.bundleID) else {
                problem = MeetSetupWords.noBrowser
                callLog("📞 Meet: \(MeetSetupWords.noBrowser)")
                return
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            // Only takes effect when the browser starts now: one already open keeps its own flags.
            configuration.arguments = ["--auto-select-desktop-capture-source=\(Self.whiteboardWindowTitle)"]
            NSWorkspace.shared.open([link], withApplicationAt: appURL, configuration: configuration) { _, error in
                if let error { DispatchQueue.main.async { MainActor.assumeIsolated { callLog("📞 Meet: opening the link failed: \(error.localizedDescription)") } } }
            }
            callLog("📞 Meet: opening \(code) in \(browser.name)")
        }
        readTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.readSeconds * 1_000_000_000))
                guard let self, !self.hasEnded else { return }
                if !self.isFedByTests { await self.readPage() }
            }
        }
    }

    func stop() {
        readTask?.cancel()
        readTask = nil
        hasEnded = true
    }

    /// How long after Leave the meeting's window is closed, and the meeting kept off this Mac's speakers until then.
    static let closeWindowAfterLeavingSeconds: TimeInterval = 2

    /// Leaves the call (Meet's own Leave button, when it's in the call), then stops reading and, a moment later, closes
    /// the meeting's window in the bot's browser, so a meeting it was still joining, or one whose Leave didn't take, can
    /// never go on playing on this Mac once Vello's quieting tap is gone.
    func leave() {
        if pageState == .inCall, press(MeetPage.leaveButton(in:)) { callLog("📞 Meet: left the call") }
        finishTranscript()
        stop()
        guard !isFedByTests, let browser else { return }
        let code = self.code
        let bundleID = browser.bundleID
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.closeWindowAfterLeavingSeconds * 1_000_000_000))
            let pids = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).map(\.processIdentifier)
            let closed = await Task.detached(priority: .userInitiated) { MeetPageReader.closeMeetingWindow(processIDs: pids, meetingCode: code) }.value
            if closed { callLog("📞 Meet: closed the meeting's window") }
        }
    }

    /// What's still on screen becomes final.
    @discardableResult
    func finishTranscript() -> [MeetTranscriptEntry] {
        let finished = transcript.finishAll()
        if !finished.isEmpty { onFinishedLines?(finished) }
        return finished
    }

    // MARK: Reading the page

    private func readPage() async {
        guard !isReading, let browser else { return }
        isReading = true
        defer { isReading = false }
        let pids = NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).map(\.processIdentifier)
        let code = self.code
        let mostNodes = Self.mostNodesRead
        let snapshot = await Task.detached(priority: .userInitiated) {
            MeetPageReader.read(processIDs: pids, meetingCode: code, mostNodes: mostNodes)
        }.value
        buttons = snapshot?.buttons ?? [:]
        take(page: snapshot?.root)
    }

    /// TEST ONLY (`meetPageFeed`): a page as if read from the browser.
    func feedPage(_ page: MeetAXNode?) {
        buttons = [:]
        take(page: page)
    }

    private func take(page: MeetAXNode?) {
        lastPage = page
        let newState = MeetPage.state(of: page)
        if newState != pageState {
            callLog("📞 Meet: \(pageState.rawValue) → \(newState.rawValue)")
            pageState = newState
            onStateChanged?(newState)
        }
        guard let page else {
            noteNotFound()
            return
        }
        switch newState {
        case .readyToJoin:
            notFoundSince = nil
            if !didTurnCameraOff, press(MeetPage.cameraOffButton(in:), on: page) { didTurnCameraOff = true }
            _ = press(MeetPage.microphoneOnButton(in:), on: page)
            if !didPressJoin, press(MeetPage.joinButton(in:), on: page) {
                didPressJoin = true
                callLog("📞 Meet: pressed join")
            }
        case .inCall:
            notFoundSince = nil
            wasInCall = true
            if !MeetPage.captionsAreOn(in: page), captionsTries < 5, press(MeetPage.captionsOnButton(in:), on: page) {
                captionsTries += 1
                callLog("📞 Meet: turned captions on")
            }
            if !didOpenPeople, press(MeetPage.peopleButton(in:), on: page) { didOpenPeople = true }
            let people = MeetPage.participants(in: page, selfName: selfName)
            if !people.isEmpty, people != participants { participants = people }
            isSharing = MeetPage.isSharing(in: page)
            let blocks = MeetPage.captions(in: page, knownNames: participants + ownerNames)
            let finished = transcript.ingest(blocks, at: Date())
            if !finished.isEmpty { onFinishedLines?(finished) }
        case .ended:
            end()
        case .notFound:
            noteNotFound()
        case .signInNeeded:
            problem = "Vello's Google account isn't signed in to the bot's browser. Sign in there once, then ask again."
        case .waitingToBeLetIn:
            break
        }
    }

    /// The Meet tab went away: after being in the call for a while, that's the end.
    private func noteNotFound() {
        guard wasInCall else { return }
        let now = Date()
        if notFoundSince == nil { notFoundSince = now }
        if let notFoundSince, now.timeIntervalSince(notFoundSince) > 8 { end() }
    }

    private func end() {
        guard !hasEnded else { return }
        finishTranscript()
        stop()
        onEnded?()
    }

    /// TEST ONLY (`meetCaptionsFeed`): caption blocks as if read off the page now.
    func feedCaptions(_ blocks: [MeetCaptionBlock], at date: Date = Date()) {
        let finished = transcript.ingest(blocks, at: date)
        if !finished.isEmpty { onFinishedLines?(finished) }
    }

    /// TEST ONLY: the people in the call.
    func feedParticipants(_ names: [String]) {
        participants = MeetNames.cleanList(names, selfName: selfName)
    }

    // MARK: Pressing Meet's buttons

    /// Presses the button `find` finds on the last page read. False when there's none or it didn't take.
    @discardableResult
    private func press(_ find: (MeetAXNode) -> [Int]?, on page: MeetAXNode? = nil) -> Bool {
        guard let page = page ?? lastPage, let path = find(page) else { return false }
        let label = page.node(at: path)?.label ?? ""
        guard let element = buttons[MeetPageReader.key(path)] else {
            callLog("📞 Meet: would press \"\(label)\" (no live page)")
            return isFedByTests
        }
        let pressed = AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
        callLog("📞 Meet: \(pressed ? "pressed" : "couldn't press") \"\(label)\"")
        return pressed
    }

    /// Presents Vello's whiteboard (`whiteboard` true) or the whole screen. Words for the call when it can't.
    func startSharing(whiteboard: Bool) async -> String? {
        guard pageState == .inCall else { return "I'm not in the call yet." }
        if MeetPage.isSharing(in: lastPage ?? MeetAXNode(role: "")) { _ = press(MeetPage.stopSharingButton(in:)) }
        guard press(MeetPage.shareButton(in:)) else { return "I can't find Meet's share button." }
        guard !isFedByTests, let browser else { return nil }
        // Chrome's own picker shows when the browser was already open before the meeting: pick the window or screen there.
        let pids = NSRunningApplication.runningApplications(withBundleIdentifier: browser.bundleID).map(\.processIdentifier)
        let windowTitle: String? = whiteboard ? Self.whiteboardWindowTitle : nil
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 400_000_000)
            let picked = await Task.detached(priority: .userInitiated) {
                MeetPageReader.answerSharePicker(processIDs: pids, windowTitle: windowTitle)
            }.value
            if picked { break }
            if MeetPage.isSharing(in: lastPage ?? MeetAXNode(role: "")) { break }
        }
        return nil
    }

    func stopSharing() {
        _ = press(MeetPage.stopSharingButton(in:))
    }

    // MARK: For the call

    /// Who said the words the call's ears heard, from the captions.
    func speaker(forHeard words: String) -> String? {
        MeetSpeakerMatch.speaker(for: words, entries: transcript.entries, selfName: selfName, now: Date())
    }

    func isOwner(_ speaker: String?) -> Bool { MeetNames.isOwner(speaker, ownerNames: ownerNames) }

    var transcriptLines: [String] { transcript.lines() }

    func report() -> [String: Any] {
        ["code": code, "state": pageState.rawValue, "mode": mode.rawValue, "participants": participants, "sharing": isSharing,
         "selfName": selfName, "ownerNames": ownerNames, "problem": problem ?? "", "transcript": transcript.lines(),
         "buttonsSeen": buttons.count]
    }
}

/// Reads a Meet page out of the bot's browser through Accessibility, off the main thread.
nonisolated enum MeetPageReader {
    struct Snapshot: @unchecked Sendable {
        let root: MeetAXNode
        let buttons: [String: AXUIElement]
    }

    static func key(_ path: [Int]) -> String { path.map(String.init).joined(separator: ".") }

    private static let buttonRoles: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXMenuItem", "AXTab"]

    /// The Meet tab's web area: the window whose title has the meeting code (or "Meet"), else any window showing meet.google.com.
    static func read(processIDs: [pid_t], meetingCode: String, mostNodes: Int) -> Snapshot? {
        for pid in processIDs {
            let app = AXUIElementCreateApplication(pid)
            // Chromium builds its accessibility tree only once asked.
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            let windows = elements(kAXWindowsAttribute, of: app)
            let ranked = windows.sorted { left, right in
                score(string(kAXTitleAttribute, of: left) ?? "", code: meetingCode)
                    > score(string(kAXTitleAttribute, of: right) ?? "", code: meetingCode)
            }
            for window in ranked {
                guard let webArea = findWebArea(in: window) else { continue }
                let url = urlString(of: webArea)
                let title = string(kAXTitleAttribute, of: window) ?? ""
                guard url.contains("meet.google.com") || score(title, code: meetingCode) > 0 || url.hasPrefix("file:") else { continue }
                var buttons: [String: AXUIElement] = [:]
                var count = 0
                let root = snapshot(webArea, path: [], depth: 0, count: &count, mostNodes: mostNodes, buttons: &buttons)
                return Snapshot(root: root, buttons: buttons)
            }
        }
        return nil
    }

    /// Closes the bot's browser window showing this meeting (its own close button). False when there's none.
    static func closeMeetingWindow(processIDs: [pid_t], meetingCode: String) -> Bool {
        for pid in processIDs {
            let app = AXUIElementCreateApplication(pid)
            for window in elements(kAXWindowsAttribute, of: app) {
                let title = string(kAXTitleAttribute, of: window) ?? ""
                let url = findWebArea(in: window).map { urlString(of: $0) } ?? ""
                let isThisMeeting = (!meetingCode.isEmpty && (url.contains(meetingCode) || title.lowercased().contains(meetingCode.lowercased())))
                    || (url.contains("meet.google.com") && score(title, code: meetingCode) > 0)
                guard isThisMeeting else { continue }
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(window, kAXCloseButtonAttribute as CFString, &value) == .success, let value,
                      CFGetTypeID(value) == AXUIElementGetTypeID() else { continue }
                if AXUIElementPerformAction(value as! AXUIElement, kAXPressAction as CFString) == .success { return true }
            }
        }
        return false
    }

    static func string(_ attributeName: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &value) == .success else { return nil }
        return value as? String
    }

    static func elements(_ attributeName: String, of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attributeName as CFString, &value) == .success else { return [] }
        return (value as? [AXUIElement]) ?? []
    }

    private static func score(_ title: String, code: String) -> Int {
        if !code.isEmpty, title.lowercased().contains(code.lowercased()) { return 2 }
        return title.lowercased().hasPrefix("meet") ? 1 : 0
    }

    private static func urlString(of element: AXUIElement) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &value) == .success else { return "" }
        if let url = value as? URL { return url.absoluteString }
        return value as? String ?? ""
    }

    private static func findWebArea(in element: AXUIElement, depth: Int = 0) -> AXUIElement? {
        guard depth < 14 else { return nil }
        if string(kAXRoleAttribute, of: element) == "AXWebArea" { return element }
        for child in Self.elements(kAXChildrenAttribute, of: element) {
            if let found = findWebArea(in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    private static let attributeNames = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXChildrenAttribute] as CFArray

    private static func snapshot(_ element: AXUIElement, path: [Int], depth: Int, count: inout Int, mostNodes: Int,
                                 buttons: inout [String: AXUIElement]) -> MeetAXNode {
        count += 1
        var values: CFArray?
        // One round trip per node for all six attributes.
        guard AXUIElementCopyMultipleAttributeValues(element, attributeNames, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let list = values as? [Any], list.count == 6 else { return MeetAXNode(role: "") }
        func text(_ index: Int) -> String { list[index] as? String ?? "" }
        var node = MeetAXNode(role: text(0), subrole: text(1), title: text(2), description: text(3), value: text(4))
        if buttonRoles.contains(node.role) { buttons[key(path)] = element }
        guard depth < 60, let children = list[5] as? [AXUIElement] else { return node }
        for (index, child) in children.enumerated() {
            guard count < mostNodes else { break }
            node.children.append(snapshot(child, path: path + [index], depth: depth + 1, count: &count, mostNodes: mostNodes, buttons: &buttons))
        }
        return node
    }

    /// Chrome's "choose what to share" picker: picks the window titled `windowTitle` (or, with none, the entire screen)
    /// and presses Share. True once Share was pressed.
    static func answerSharePicker(processIDs: [pid_t], windowTitle: String?) -> Bool {
        for pid in processIDs {
            let app = AXUIElementCreateApplication(pid)
            for window in elements(kAXWindowsAttribute, of: app) {
                var elements: [(element: AXUIElement, role: String, label: String)] = []
                collect(window, depth: 0, into: &elements)
                let words = elements.map { $0.label.lowercased() }
                guard words.contains(where: { $0.contains("choose what to share") || $0 == "entire screen" || $0 == "window" }) else { continue }
                if let windowTitle {
                    if let tab = elements.first(where: { $0.label.lowercased() == "window" && ($0.role == "AXTab" || $0.role == "AXRadioButton" || $0.role == "AXButton") }) {
                        AXUIElementPerformAction(tab.element, kAXPressAction as CFString)
                    }
                    guard let item = elements.first(where: { $0.label.contains(windowTitle) }) else { return false }
                    AXUIElementPerformAction(item.element, kAXPressAction as CFString)
                } else {
                    if let tab = elements.first(where: { $0.label.lowercased() == "entire screen" }) {
                        AXUIElementPerformAction(tab.element, kAXPressAction as CFString)
                    }
                    if let screen = elements.first(where: { $0.label.lowercased().hasPrefix("screen") || $0.label.lowercased().hasPrefix("entire screen ") }) {
                        AXUIElementPerformAction(screen.element, kAXPressAction as CFString)
                    }
                }
                if let share = elements.first(where: { $0.role == "AXButton" && $0.label.lowercased() == "share" }) {
                    return AXUIElementPerformAction(share.element, kAXPressAction as CFString) == .success
                }
            }
        }
        return false
    }

    private static func collect(_ element: AXUIElement, depth: Int, into elements: inout [(element: AXUIElement, role: String, label: String)]) {
        guard depth < 25, elements.count < 3_000 else { return }
        let role = string(kAXRoleAttribute, of: element) ?? ""
        let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute]
            .compactMap { string($0, of: element) }.first { !$0.isEmpty } ?? ""
        elements.append((element, role, label))
        for child in Self.elements(kAXChildrenAttribute, of: element) {
            collect(child, depth: depth + 1, into: &elements)
        }
    }
}
