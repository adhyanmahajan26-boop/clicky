//
//  NotchPanelController.swift
//  leanring-buddy
//
//  The Dynamic Island-style pill at the top centre of the screen
//  (v2.notch.*). It owns one NotchPanel (ClickyCore: borderless,
//  non-activating, never key or main) hosting ClickyCore's NotchView, and
//  feeds it from the state the app already has: CompanionManager's voice
//  state and caption, the AgentsCenter store the Agents window uses, and
//  CodeModeController's switch, plus the project bridge's few-seconds
//  "sent to project" status. Nothing is duplicated; a NotchContent is
//  rebuilt whenever one of those changes.
//
//  Hover: an .activeAlways tracking area on the hosting view (no key status
//  needed) feeds NotchPresentationStateMachine; it expands at once and
//  collapses 0.4 s after the pointer leaves. Growing sets the panel to the
//  expanded frame and SwiftUI springs the pill into it; shrinking springs
//  the pill first and trims the panel after the spring settles, so the
//  pill is never clipped and the panel never covers more than it shows for long.
//
//  Visibility: hidden while v2.notch.enabled is off and, with
//  v2.notch.hideOverFullscreen on (default), whenever a full-screen window
//  covers the pill's display (NotchFullScreenPolicy over the on-screen
//  window list, re-checked on Space/app switches and once a second).
//  Showing it uses orderFrontRegardless, which never activates Clicky.
//
//  Buttons go through the same paths as the existing UI: Cancel is
//  AgentsCenter.cancel (the dashboard's), Open review is
//  CodeModeController.showActiveReview, Agents opens AgentsWindowController
//  via CompanionManager.showAgentsDashboard, and the Code mode switch calls
//  CodeModeController.setEnabled exactly like the menu bar panel's switch.
//  There is no voice on/off setting in the app, so the pill has none.
//

import AppKit
import ApplicationServices
import ClickyCore
import Combine
import SwiftUI

/// What the SwiftUI root view reads.
@MainActor
final class NotchViewModel: ObservableObject {
    @Published var content = NotchContent()
    @Published var layout = NotchLayout.sample(hasPhysicalNotch: false)
    @Published var isExpanded = false
    @Published var style = NotchStyle.default
    /// The panel's left edge (global points) while the pill hangs beside a camera notch, so NotchView draws the pill at
    /// its own frame inside the window (it may be off-centre, or the window the bigger frame of a shrink); nil elsewhere.
    @Published var hostOriginX: CGFloat?
}

@MainActor
final class NotchPanelController: NSObject {
    private unowned let companionManager: CompanionManager
    private let viewModel = NotchViewModel()
    private var panel: NotchPanel?
    private var styleSettingsObserver: NSObjectProtocol?
    private var hostingView: NotchHostingView?
    private var presentationStateMachine = NotchPresentationStateMachine(clock: { ProcessInfo.processInfo.systemUptime })
    private var selectedAgentID: String?

    private var stateCancellables: Set<AnyCancellable> = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenParametersObserver: NSObjectProtocol?
    private var refreshTimer: Timer?
    private var collapsedRefreshTick = 0
    /// The last full-screen answer for a display. Reading the whole system window list every second showed up in samples of
    /// the main thread; going full screen changes the Space or the frontmost app, and those notifications check at once.
    private var lastFullScreenCheck: (displayID: CGDirectDisplayID, isCovering: Bool, checkedAt: TimeInterval)?
    private static let fullScreenRecheckSeconds: TimeInterval = 5
    /// From the same window list read: the free menu bar right of the notch (the island's count wing stays 4 pt clear of it).
    private var lastFreeWidthRightOfNotch: CGFloat?
    private var collapseCheckTask: Task<Void, Never>?
    private var panelShrinkTask: Task<Void, Never>?

    /// The screen the pill is on now (its display id), and whether it's shown.
    private var currentDisplayID: CGDirectDisplayID?
    private var isPanelShown = false
    private var lastPlacement = ClickySettings.islandPlacement
    private var showsOverFullScreenApps = !ClickySettings.isNotchHiddenOverFullScreen
    /// The pill's frame in global AppKit points (the part the pointer counts on).
    private var visiblePillFrame: CGRect = .zero

    /// The running pill, for `notchStatus` (nil in a test profile, which starts no pill: the static part still answers).
    private(set) static weak var current: NotchPanelController?

    init(companionManager: CompanionManager) {
        self.companionManager = companionManager
        super.init()
        Self.current = self
    }

    // MARK: - Lifecycle

    func start() {
        // Started once; Clicky switched off and on again (Settings › Products) calls this again.
        guard refreshTimer == nil else { return }
        bindState()
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for notificationName in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification] {
            workspaceObservers.append(workspaceCenter.addObserver(forName: notificationName, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshPlacementAndVisibility(recheckFullScreen: true) }
                // The full-screen animation is still running when the Space changes: look once more after it.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    MainActor.assumeIsolated { self?.refreshPlacementAndVisibility(recheckFullScreen: true) }
                }
            })
        }
        screenParametersObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.currentDisplayID = nil
                self?.refreshPlacementAndVisibility(recheckFullScreen: true)
            }
        }
        // Settings, the cursor's display, full screen and the elapsed times.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshPlacementAndVisibility()
                // Collapsed, the bot chips still change on their own (a finished bot goes back to ready
                // after two minutes with nothing in the store changing), so look again every 15 s.
                self.collapsedRefreshTick += 1
                if self.viewModel.isExpanded || self.collapsedRefreshTick % 15 == 0 { self.rebuildContent() }
            }
        }
        rebuildContent()
        refreshPlacementAndVisibility(recheckFullScreen: true)
    }

    func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        collapseCheckTask?.cancel()
        panelShrinkTask?.cancel()
        stateCancellables.removeAll()
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        if let screenParametersObserver { NotificationCenter.default.removeObserver(screenParametersObserver) }
        screenParametersObserver = nil
        panel?.orderOut(nil)
        isPanelShown = false
    }

    // MARK: - State

    /// Any change to the voice state, caption, agents or Code mode rebuilds
    /// the content. Delivered on the next main-queue turn, so every
    /// @Published value read during the rebuild is already the new one.
    private func bindState() {
        let codeModeController = companionManager.codeModeController
        let triggers: [AnyPublisher<Void, Never>] = [
            companionManager.$voiceState.map { _ in () }.eraseToAnyPublisher(),
            companionManager.$isCompanionCoordinatorThinking.map { _ in () }.eraseToAnyPublisher(),
            companionManager.$captionState.map { _ in () }.eraseToAnyPublisher(),
            companionManager.agentsCenter.$store.map { _ in () }.eraseToAnyPublisher(),
            codeModeController.$isEnabled.map { _ in () }.eraseToAnyPublisher(),
            companionManager.projectBridge.$notchStatusText.map { _ in () }.eraseToAnyPublisher(),
            companionManager.wakeWordController.$state.map { _ in () }.eraseToAnyPublisher(),
            // P8: "listening…" in the follow-up window, and the last fast-path action for a few seconds.
            companionManager.wakeWordController.$isFollowUpListening.map { _ in () }.eraseToAnyPublisher(),
            companionManager.voiceCommandController.$notchStatusText.map { _ in () }.eraseToAnyPublisher(),
            // The bot board: who needs the owner, failed, is working or is done (debounced: replies stream).
            BotsStore.shared.objectWillChange.debounce(for: .milliseconds(400), scheduler: RunLoop.main).map { _ in () }.eraseToAnyPublisher(),
            // A connector's sign-in going missing or coming back moves a bot in or out of "needs you".
            ConnectorHealth.shared.objectWillChange.debounce(for: .milliseconds(400), scheduler: RunLoop.main).map { _ in () }.eraseToAnyPublisher()
        ]
        Publishers.MergeMany(triggers)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                MainActor.assumeIsolated { self?.rebuildContent() }
            }
            .store(in: &stateCancellables)
    }

    private func rebuildContent() {
        let voiceState = companionManager.voiceState
        let phase = NotchStatus.phase(isListening: voiceState == .listening, isProcessing: voiceState == .processing,
                                      isResponding: voiceState == .responding, isCoordinatorThinking: companionManager.isCompanionCoordinatorThinking)
        let agentsCenter = companionManager.agentsCenter
        let codeModeController = companionManager.codeModeController
        if let selectedAgentID, agentsCenter.store[selectedAgentID]?.status.isActive != true {
            self.selectedAgentID = nil
        }
        var newContent = NotchStatus.content(
            phase: phase,
            store: agentsCenter.store,
            captionText: NotchStatus.captionText(companionManager.captionState),
            isCodeModeOn: codeModeController.isEnabled,
            selectedAgentID: selectedAgentID,
            now: Date(),
            projectStatusText: companionManager.wakeWordController.isFollowUpListening
                ? "listening…"
                : (companionManager.voiceCommandController.notchStatusText ?? companionManager.projectBridge.notchStatusText),
            wakeIndicator: NotchWakeIndicator.indicator(for: companionManager.wakeWordController.state),
            canCancel: { agentsCenter.canCancel($0) },
            canOpenReview: { record in record.kind == .codeTask && codeModeController.activeReviewAgentID == record.id }
        )
        // The bots are always on the pill: chips for who needs you, who failed, who's working and who's ready,
        // and, with nothing else to say, the most urgent bot's name (or how many are ready).
        newContent.apply(botBoard: Self.botBoard(store: BotsStore.shared, now: Date()))
        // Compare frames, not sizes: beside a notch the drop's height changes while its x-extent stays the notch's.
        let sizeChanged = NotchGeometry.panelFrame(content: newContent, layout: viewModel.layout, isExpanded: viewModel.isExpanded)
            != NotchGeometry.panelFrame(content: viewModel.content, layout: viewModel.layout, isExpanded: viewModel.isExpanded)
        if newContent != viewModel.content { viewModel.content = newContent }
        if sizeChanged { applyPanelFrame() }
        // Speaking or listening never opens the pill by itself: on a laptop's notch the open panel
        // dropped over the menu bar and the top of the window, where it caught clicks meant for them.
        // The words are in the bubble by the cursor; hovering or clicking the pill still opens it.
    }

    // MARK: - Placement and visibility

    private func targetScreen() -> NSScreen? {
        switch ClickySettings.notchDisplay {
        case .main:
            return NSScreen.screens.first
        case .cursor:
            let mouseLocation = NSEvent.mouseLocation
            return NSScreen.screens.first { $0.frame.contains(mouseLocation) } ?? NSScreen.screens.first
        }
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    private static func metrics(of screen: NSScreen) -> NotchScreenMetrics {
        // Floating or in a corner, the pill never wraps the hardware notch.
        if ClickySettings.islandPlacement != .notch {
            return NotchScreenMetrics(screenFrame: screen.frame, menuBarHeight: max(0, screen.frame.maxY - screen.visibleFrame.maxY))
        }
        let realMetrics = NotchScreenMetrics(screenFrame: screen.frame, safeAreaTopInset: screen.safeAreaInsets.top,
                           auxiliaryTopLeftArea: screen.auxiliaryTopLeftArea, auxiliaryTopRightArea: screen.auxiliaryTopRightArea,
                           menuBarHeight: max(0, screen.frame.maxY - screen.visibleFrame.maxY))
        // A test profile on a Mac without a notch can pretend to have one (`test.notch.simulate`, "200x37" unless set; "off" stops it).
        if TheoProfile.isTest, screen.safeAreaInsets.top == 0,
           let simulatedSize = NotchScreenMetrics.simulatedNotchSize(from: UserDefaults.standard.string(forKey: simulatedNotchDefaultsKey) ?? "200x37") {
            return realMetrics.simulatingNotch(width: simulatedSize.width, height: simulatedSize.height)
        }
        return realMetrics
    }

    static let simulatedNotchDefaultsKey = "test.notch.simulate"
    /// With a simulated notch, where the status items are (x on a 1470-wide Air screen centred on this one; "off" for none).
    static let simulatedStatusItemsDefaultsKey = "test.notch.simulateStatusItemsAt"

    /// True when this screen's notch is the test profile's simulated one.
    private static func isSimulatingNotch(on screen: NSScreen) -> Bool {
        ClickySettings.islandPlacement == .notch && TheoProfile.isTest && screen.safeAreaInsets.top == 0
            && NotchScreenMetrics.simulatedNotchSize(from: UserDefaults.standard.string(forKey: simulatedNotchDefaultsKey) ?? "200x37") != nil
    }

    /// The menu bar status items on this display (level-25 windows in its top band, Clicky's own included), from one
    /// on-screen window list read; the simulated ones while the notch is simulated. The leftmost one right of the notch
    /// limits the island's count wing (`freeWidthRightOfNotch`); `notchStatus` reports them all.
    private static func statusItemFrames(on screen: NSScreen, displayID: CGDirectDisplayID, windows: [WindowInfo]) -> [CGRect] {
        if isSimulatingNotch(on: screen) {
            let height = metrics(of: screen).safeAreaTopInset
            return NotchScreenMetrics.simulatedStatusItemFrames(
                from: UserDefaults.standard.string(forKey: simulatedStatusItemsDefaultsKey) ?? NotchScreenMetrics.defaultSimulatedStatusItems,
                screenFrame: screen.frame, height: height)
        }
        let displayBoundsCG = CGDisplayBounds(displayID)
        // CG and AppKit global points share x; only y is flipped, and only the x extent is used.
        return windows.filter { window in
            window.layer == Int(CGWindowLevelForKey(.statusWindow)) && window.boundsCG.height <= 60
                && abs(window.boundsCG.minY - displayBoundsCG.minY) < 1 && window.boundsCG.intersects(displayBoundsCG)
        }.map { CGRect(x: $0.boundsCG.minX, y: screen.frame.maxY - $0.boundsCG.maxY, width: $0.boundsCG.width, height: $0.boundsCG.height) }
    }

    /// The layout for this screen.
    private static func layout(for screen: NSScreen) -> NotchLayout {
        NotchGeometry.layout(for: Self.metrics(of: screen))
    }

    /// Debug inbox `notchStatus`: what the main screen reports and where the pill and its content would go, so it can be
    /// checked on a real notched MacBook. Read-only.
    /// Also the live pill: shown, expanded, its content (phase, status, chip lanes), resting (the peek row), the drop's row
    /// height and content slots, the real panel frame, and the status items, so a real Mac is read in one call.
    static func status() -> [String: Any] {
        guard let screen = NSScreen.screens.first, let displayID = Self.displayID(of: screen) else { return ["error": "No screen."] }
        func rectObject(_ rect: CGRect?) -> Any {
            guard let rect else { return NSNull() }
            return ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]
        }
        func slotsObject(_ slots: NotchContentSlots) -> [String: Any] {
            ["panelFrame": rectObject(slots.panelFrame), "overlapsNotch": slots.overlapsNotch, "isResting": slots.isResting,
             "leftWing": slots.leftWingWidth, "rightWing": slots.rightWingWidth,
             "face": slots.faceChoice.map { ["bot": $0.botID, "state": $0.state, "reason": $0.reason.rawValue] as [String: Any] } ?? NSNull(),
             "chip": slots.islandChipLane.map { ["lane": $0.lane.countWord, "count": $0.count, "text": NotchBotTally.countText($0.count)] as [String: Any] } ?? NSNull(),
             "visibleChipCount": slots.visibleChipCount, "hasOverflowChip": slots.hasOverflowChip,
             "slots": Dictionary(uniqueKeysWithValues: slots.namedSlots.map { ($0.name, rectObject($0.rect)) })]
        }
        let metrics = Self.metrics(of: screen)
        let windows = WindowListReader.readWindowInfos()
        let statusItems = Self.statusItemFrames(on: screen, displayID: displayID, windows: windows)
        let freeRight = Self.freeWidthRightOfNotch(on: screen, displayID: displayID, windows: windows)
        var layout = Self.layout(for: screen)
        layout.freeWidthRightOfNotch = freeRight.width
        let controller = current
        let sample = NotchGeometry.contentSlots(content: NotchContent(phase: .thinking, statusText: "thinking…"), layout: layout, isExpanded: false)
        // The live pill (none in a test profile: then a resting content, as the pill would be with nothing to say).
        let content = controller?.viewModel.content ?? NotchContent()
        let liveLayout = controller?.viewModel.layout ?? layout
        let isExpanded = controller?.viewModel.isExpanded ?? false
        let live = NotchGeometry.contentSlots(content: content, layout: liveLayout, isExpanded: isExpanded)
        return ["screenFrame": rectObject(screen.frame), "safeAreaTopInset": screen.safeAreaInsets.top,
                "auxiliaryTopLeftArea": rectObject(screen.auxiliaryTopLeftArea), "auxiliaryTopRightArea": rectObject(screen.auxiliaryTopRightArea),
                "simulated": metrics.safeAreaTopInset != screen.safeAreaInsets.top, "placement": ClickySettings.islandPlacement.rawValue,
                "hasPhysicalNotch": layout.hasPhysicalNotch, "notchRect": rectObject(layout.notchRect),
                "statusItemFrames": statusItems.map { rectObject($0) },
                "pillRunning": controller != nil,
                "isVisible": controller.map { $0.isPanelShown && $0.panel?.isVisible == true } ?? false, "isExpanded": isExpanded,
                "realPanelFrame": rectObject(controller?.panel?.frame), "pillFrame": rectObject(controller?.visiblePillFrame),
                "content": ["phase": content.phase.rawValue, "statusText": content.statusText, "statusIsFromBots": content.statusIsFromBots,
                            "chipLanes": content.botTally.chips.map { "\($0.lane.countWord):\($0.count)" },
                            "orbitingHelpers": content.orbitingAgentIDs.count],
                "isResting": NotchGeometry.isResting(content),
                // The collapsed island: its frame, wings, whose face in which state, the count chip, and the room right of the notch.
                "island": slotsObject(NotchGeometry.contentSlots(content: content, layout: liveLayout, isExpanded: false)),
                "freeWidthRightOfNotch": freeRight.width.map { $0 as Any } ?? NSNull(), "nearestStatusItem": rectObject(freeRight.nearestItem),
                "live": slotsObject(live), "sampleThinking": slotsObject(sample),
                // Back-compatible keys (the sample "thinking…" pill).
                "panelFrame": rectObject(sample.panelFrame), "slots": Dictionary(uniqueKeysWithValues: sample.namedSlots.map { ($0.name, rectObject($0.rect)) }),
                "overlapsNotch": sample.overlapsNotch, "windowLevel": NotchPanel.windowLevel.rawValue] as [String: Any]
    }

    private func refreshPlacementAndVisibility(recheckFullScreen: Bool = false) {
        guard let screen = targetScreen(), let displayID = Self.displayID(of: screen) else {
            hidePanel()
            return
        }
        let isEnabled = ClickySettings.isNotchEnabled
        let hidesOverFullScreen = ClickySettings.isNotchHiddenOverFullScreen
        // The window list is only read when the answer can matter: at most every 5 s, or at once on a Space or app change.
        let isCovering = isEnabled && hidesOverFullScreen ? readWindowList(screen: screen, displayID: displayID, recheck: recheckFullScreen) : false
        let isFullScreenAppCovering = hidesOverFullScreen && isCovering
        let shouldShow = NotchFullScreenPolicy.shouldShowNotch(isEnabled: isEnabled, hidesOverFullScreen: hidesOverFullScreen,
                                                               isFullScreenAppCovering: isFullScreenAppCovering)
        guard shouldShow else {
            hidePanel()
            return
        }

        let panel = panel ?? makePanel()
        observeStyleSettings()
        refreshStyle()
        if showsOverFullScreenApps != !hidesOverFullScreen {
            showsOverFullScreenApps = !hidesOverFullScreen
            panel.collectionBehavior = NotchPanel.collectionBehavior(showsOverFullScreenApps: showsOverFullScreenApps)
        }
        // Move to another display only while collapsed (never yank it from under the pointer).
        let newLayout = layoutWithStatusItems(for: screen)
        let placement = ClickySettings.islandPlacement
        if (displayID != currentDisplayID || newLayout != viewModel.layout || placement != lastPlacement) && !viewModel.isExpanded {
            lastPlacement = placement
            currentDisplayID = displayID
            viewModel.layout = newLayout
            applyPanelFrame(immediately: true)
        }
        if !isPanelShown {
            isPanelShown = true
            applyPanelFrame(immediately: true)
            panel.orderFrontRegardless()
        }
    }

    /// The cached window list answers while fresh, else a new read: whether a full-screen app covers the display.
    private func readWindowList(screen: NSScreen, displayID: CGDirectDisplayID, recheck: Bool) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if !recheck, let lastFullScreenCheck, lastFullScreenCheck.displayID == displayID,
           now - lastFullScreenCheck.checkedAt < Self.fullScreenRecheckSeconds {
            return lastFullScreenCheck.isCovering
        }
        let windows = WindowListReader.readWindowInfos()
        let isCovering = Self.isFullScreenAppCovering(displayID: displayID, cameraBandHeight: screen.safeAreaInsets.top, windows: windows)
        lastFullScreenCheck = (displayID, isCovering, now)
        // The same read tells how far the island's count wing may reach before the first status item.
        lastFreeWidthRightOfNotch = Self.freeWidthRightOfNotch(on: screen, displayID: displayID, windows: windows).width
        return isCovering
    }

    /// The free menu bar right of the notch: from the notch's right edge to the leftmost status item (layer 25) right of
    /// it, and that item. Nil without a notch or without a status item there (no limit).
    static func freeWidthRightOfNotch(on screen: NSScreen, displayID: CGDirectDisplayID, windows: [WindowInfo]) -> (width: CGFloat?, nearestItem: CGRect?) {
        let layout = Self.layout(for: screen)
        guard layout.hasPhysicalNotch else { return (nil, nil) }
        let nearest = statusItemFrames(on: screen, displayID: displayID, windows: windows)
            .filter { $0.minX >= layout.notchRect.maxX - 0.5 }
            .min { $0.minX < $1.minX }
        return (nearest.map { $0.minX - layout.notchRect.maxX }, nearest)
    }

    /// This screen's layout with the free width right of the notch from the last window list read.
    private func layoutWithStatusItems(for screen: NSScreen) -> NotchLayout {
        var layout = Self.layout(for: screen)
        if layout.hasPhysicalNotch, let displayID = Self.displayID(of: screen), lastFullScreenCheck?.displayID == displayID {
            layout.freeWidthRightOfNotch = lastFreeWidthRightOfNotch
        }
        return layout
    }

    /// Full screen on this display, from the on-screen window list (bounds,
    /// layers and owner pids; Clicky's own windows are left out).
    /// On a notched display a full-screen app stops below the camera band: covering everything under it counts.
    private static func isFullScreenAppCovering(displayID: CGDirectDisplayID, cameraBandHeight: CGFloat, windows: [WindowInfo]) -> Bool {
        let windowStack = WindowListReader.stack(from: windows, displays: ScreenTopology.current())
        return NotchFullScreenPolicy.isFullScreenAppCovering(displayBoundsCG: CGDisplayBounds(displayID), windows: windowStack.windows,
                                                             frontmostProcessIdentifier: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                                                             cameraBandHeight: cameraBandHeight,
                                                             isInNativeFullScreen: { Self.isInNativeFullScreen($0) })
    }

    /// Whether this window's app says the window is in full screen (AXFullScreen on its window with the same frame).
    /// Asked only for a window that fills a notched display below its menu bar, where a zoomed window and a full-screen
    /// one have the same bounds. A short timeout so a busy app never holds the main thread; no answer is "no".
    private static func isInNativeFullScreen(_ window: WindowInfo) -> Bool {
        let application = AXUIElementCreateApplication(window.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var windowsValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &windowsValue) == .success,
              let axWindows = windowsValue as? [AXUIElement] else { return false }
        for axWindow in axWindows.prefix(20) {
            var fullScreenValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axWindow, "AXFullScreen" as CFString, &fullScreenValue) == .success,
                  (fullScreenValue as? Bool) == true else { continue }
            var positionValue: CFTypeRef?
            var sizeValue: CFTypeRef?
            var position = CGPoint.zero
            var size = CGSize.zero
            if AXUIElementCopyAttributeValue(axWindow, kAXPositionAttribute as CFString, &positionValue) == .success,
               AXUIElementCopyAttributeValue(axWindow, kAXSizeAttribute as CFString, &sizeValue) == .success,
               let positionValue, let sizeValue,
               AXValueGetValue(positionValue as! AXValue, .cgPoint, &position), AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) {
                // AX frames are in the same top-left global space as the window list.
                let frame = CGRect(origin: position, size: size)
                if abs(frame.minX - window.boundsCG.minX) < 2, abs(frame.minY - window.boundsCG.minY) < 2,
                   abs(frame.width - window.boundsCG.width) < 2, abs(frame.height - window.boundsCG.height) < 2 { return true }
            } else {
                return true
            }
        }
        return false
    }

    private func hidePanel() {
        guard isPanelShown else { return }
        isPanelShown = false
        panel?.orderOut(nil)
        collapseCheckTask?.cancel()
        presentationStateMachine.reset()
        viewModel.isExpanded = false
        currentDisplayID = nil
    }

    private func makePanel() -> NotchPanel {
        let initialFrame = NotchGeometry.panelFrame(layout: viewModel.layout, size: NotchGeometry.collapsedSize(layout: viewModel.layout))
        let newPanel = NotchPanel.make(contentRect: initialFrame, showsOverFullScreenApps: showsOverFullScreenApps)
        let rootView = NotchRootView(viewModel: viewModel, actions: makeActions())
        let newHostingView = NotchHostingView(rootView: rootView)
        // The panel's frame is Clicky's to set; SwiftUI never resizes it.
        newHostingView.sizingOptions = []
        // The camera housing band is not "unsafe" for the pill: it is drawn exactly there, flush with the top edge.
        newHostingView.safeAreaRegions = []
        newHostingView.onPointerActivity = { [weak self] in self?.pointerActivity() }
        newHostingView.onDrag = { [weak self] delta in self?.dragPanel(by: delta) }
        newPanel.contentView = newHostingView
        panel = newPanel
        hostingView = newHostingView
        return newPanel
    }

    // MARK: - Frame

    /// Sizes the panel for the current presentation. Growing (or showing)
    /// sets the frame now and SwiftUI springs the pill into it; shrinking
    /// keeps the bigger frame until the spring has settled.
    private func applyPanelFrame(immediately: Bool = false) {
        guard let panel else { return }
        let layout = viewModel.layout
        let targetSize = NotchView.pillSize(content: viewModel.content, layout: layout, isExpanded: viewModel.isExpanded)
        // Beside a camera notch the collapsed pill is the drop (the notch's own x-extent, a row taller): its frame comes
        // from the drop plan; expanded it is centred on the notch, so the drop is its top centre.
        let growsFromCameraNotch = layout.hasPhysicalNotch && ClickySettings.islandPlacement == .notch
        let targetFrame = growsFromCameraNotch
            ? NotchGeometry.panelFrame(content: viewModel.content, layout: layout, isExpanded: viewModel.isExpanded)
            : frame(for: targetSize, layout: layout)
        visiblePillFrame = targetFrame
        panelShrinkTask?.cancel()

        let currentFrame = panel.frame
        let isShrinking = growsFromCameraNotch
            ? !targetFrame.insetBy(dx: -0.5, dy: -0.5).contains(currentFrame)
            : targetFrame.width < currentFrame.width - 0.5 || targetFrame.height < currentFrame.height - 0.5
        if immediately || !isShrinking || !isPanelShown {
            setPanelFrame(targetFrame, growsFromCameraNotch: growsFromCameraNotch)
            return
        }
        // Keep both frames until the spring has settled, so the shrinking (or moving) pill is never clipped.
        let holdingFrame = growsFromCameraNotch ? currentFrame.union(targetFrame) : frame(for: NotchGeometry.unionSize(currentFrame.size, targetSize), layout: layout)
        setPanelFrame(holdingFrame, growsFromCameraNotch: growsFromCameraNotch)
        panelShrinkTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(NotchView.springSettleSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.setPanelFrame(targetFrame, growsFromCameraNotch: growsFromCameraNotch)
        }
    }

    /// Sets the panel's frame and tells the view where the window's left edge is (only beside a camera notch; unchanged
    /// values are not written, so nothing redraws while resting).
    private func setPanelFrame(_ frame: CGRect, growsFromCameraNotch: Bool) {
        guard let panel else { return }
        let hostOriginX: CGFloat? = growsFromCameraNotch ? frame.minX : nil
        if viewModel.hostOriginX != hostOriginX { viewModel.hostOriginX = hostOriginX }
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    /// The panel frame for a pill size: under the notch, at the floating anchor, or in the top-right corner.
    private func frame(for size: CGSize, layout: NotchLayout) -> CGRect {
        let screenFrame = layout.screenFrame
        switch ClickySettings.islandPlacement {
        case .notch:
            return NotchGeometry.panelFrame(layout: layout, size: size)
        case .corner:
            let screen = NSScreen.screens.first { $0.frame == screenFrame }
            let visible = screen?.visibleFrame ?? screenFrame
            return CGRect(x: visible.maxX - size.width - 14, y: visible.maxY - size.height - 10, width: size.width, height: size.height)
        case .floating:
            let defaultAnchor = CGPoint(x: screenFrame.midX, y: (NSScreen.screens.first { $0.frame == screenFrame }?.visibleFrame.maxY ?? screenFrame.maxY) - 12)
            let anchor = ClickySettings.islandFloatingAnchor ?? defaultAnchor
            let onScreen = NSScreen.screens.first { $0.frame.contains(anchor) }?.frame ?? screenFrame
            var frame = CGRect(x: anchor.x - size.width / 2, y: anchor.y - size.height, width: size.width, height: size.height)
            // Near the bottom it opens upward instead.
            if frame.minY < onScreen.minY + 8 { frame.origin.y = min(anchor.y, onScreen.maxY - size.height) }
            // An anchor saved on a taller or unplugged display mustn't leave the pill above the top.
            frame.origin.y = min(frame.origin.y, onScreen.maxY - size.height - 4)
            frame.origin.x = min(max(frame.minX, onScreen.minX + 4), onScreen.maxX - size.width - 4)
            return frame
        }
    }

    /// The pill follows the colour theme (a dark theme's background; light themes keep it black,
    /// which the white text and the hardware notch need) and the cursor (the logo is the cursor's
    /// companion shape, and its glow colours the busy ring).
    private func refreshStyle() {
        let palette = ClickySettings.uiTheme.palette
        let cursor = ClickySettings.sparkStyle
        let isFloating = ClickySettings.islandPlacement != .notch
        let isDarkTheme = palette.map { (($0.background >> 16) & 0xFF) < 0x80 } ?? true
        let fill: UInt32 = isDarkTheme ? (palette?.background ?? 0) : 0x000000
        let style = NotchStyle(fillHex: fill, accentHex: cursor.glowHex,
                               isFloating: isFloating, iconStyle: cursor)
        if style != viewModel.style { viewModel.style = style }
    }

    /// Theme, cursor and placement live in UserDefaults; any change restyles the pill at once.
    private func observeStyleSettings() {
        guard styleSettingsObserver == nil else { return }
        styleSettingsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                                       object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshStyle() }
        }
    }

    /// Dragging a floating pill moves it; the spot is remembered.
    fileprivate func dragPanel(by delta: CGPoint) {
        guard ClickySettings.islandPlacement == .floating, let panel else { return }
        var origin = panel.frame.origin
        origin.x += delta.x
        origin.y += delta.y
        panel.setFrameOrigin(origin)
        visiblePillFrame = panel.frame
        ClickySettings.islandFloatingAnchor = CGPoint(x: panel.frame.midX, y: panel.frame.maxY)
    }

    /// Settings changed (placement or theme): re-lay out now.
    func placementDidChange() {
        guard let screen = targetScreen() else { return }
        viewModel.layout = layoutWithStatusItems(for: screen)
        refreshStyle()
        applyPanelFrame(immediately: true)
    }

    // MARK: - Hover and clicks

    /// From the tracking area (enter, exit, move). The pointer counts as on
    /// the pill only inside the pill's own frame, not the transparent rest of
    /// a panel that is still shrinking.
    private func pointerActivity() {
        // One point of slack above: a pointer pushed against the top edge reads as maxY.
        let hoverFrame = visiblePillFrame.insetBy(dx: 0, dy: -1)
        let isInside = hoverFrame.contains(NSEvent.mouseLocation)
        if isInside && !presentationStateMachine.isPointerInside {
            presentationStateMachine.pointerEntered()
            applyPresentation()
        } else if !isInside && presentationStateMachine.isPointerInside {
            presentationStateMachine.pointerExited()
            scheduleCollapseCheck()
        }
    }

    private func scheduleCollapseCheck() {
        collapseCheckTask?.cancel()
        guard let collapseDeadline = presentationStateMachine.collapseDeadline else { return }
        let delaySeconds = max(0, collapseDeadline - ProcessInfo.processInfo.systemUptime)
        collapseCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000) + 5_000_000)
            guard !Task.isCancelled, let self else { return }
            if self.presentationStateMachine.update() {
                self.applyPresentation()
            } else if self.presentationStateMachine.collapseDeadline != nil {
                self.scheduleCollapseCheck()
            }
        }
    }

    private func applyPresentation() {
        let isExpanded = presentationStateMachine.isExpanded
        guard viewModel.isExpanded != isExpanded else { return }
        if isExpanded { rebuildContent() }
        viewModel.isExpanded = isExpanded
        applyPanelFrame()
    }

    /// Every bot that's on, as the notch's board: needs the owner, failed, working, just finished, then ready
    /// (most urgent first, cut to what fits). Empty while the bots product is off. Pointer Assistant
    /// itself isn't on it: the notch's own logo is Pointer Assistant.
    static func botBoard(store: BotsStore, now: Date) -> NotchBots.Board {
        guard TheoProducts.isOn(.theo) else { return NotchBots.Board() }
        let lines = store.bots.filter(\.isOn).compactMap { bot in botLine(for: bot, store: store, now: now) }
        return NotchBots.board(from: lines)
    }

    /// One bot's line (a quiet bot is ready), or nil for a bot that's off.
    static func botLine(for bot: NativeBot, store: BotsStore, now: Date) -> NotchBotLine? {
        let state = store.pixelState(of: bot).state
        guard let lane = NotchBotLane.lane(forPixelState: state.rawValue) else { return nil }
        let sinceText = store.stateSince(of: bot).map { AgentRecord.elapsedText(seconds: max(0, now.timeIntervalSince($0))) }
        switch lane {
        case .needsYou:
            if let connector = ConnectorHealth.shared.blockingConnector(of: bot.id) {
                return NotchBotLine(botID: bot.id, name: bot.name, state: state.rawValue, lane: lane, line: "Sign in to \(connector.name)", button: "Sign in")
            }
            let isQuestion = store.openCall(of: bot.id) != nil || store.liveRun(of: bot.id)?.phase == "waiting"
            return NotchBotLine(botID: bot.id, name: bot.name, state: state.rawValue, lane: lane,
                                line: store.liveStatus(of: bot).replacingOccurrences(of: "Needs you · ", with: ""), button: isQuestion ? "Answer" : "Open")
        case .failed:
            return NotchBotLine(botID: bot.id, name: bot.name, state: state.rawValue, lane: lane,
                                line: bot.lastFailure?.firstSentence ?? "It stopped", button: "Fix")
        case .working:
            return NotchBotLine(botID: bot.id, name: bot.name, state: state.rawValue, lane: lane, line: store.liveStatus(of: bot), sinceText: sinceText)
        case .done:
            let last = store.conversation(bot.id).messages.last(where: { $0.author == bot.id }).map { BotsStore.firstLine($0.text) } ?? "Finished"
            return NotchBotLine(botID: bot.id, name: bot.name, state: state.rawValue, lane: lane, line: last.isEmpty ? "Finished" : last, button: "Open")
        case .ready:
            return NotchBotLine(botID: bot.id, name: bot.name, state: state.rawValue, lane: lane,
                                line: state == .idle ? "Asleep, nothing running" : "Nothing running", button: "Open")
        }
    }

    /// A bot's real avatar for the notch: 26 pt in the expanded rows, 24 pt (the "lite" tier) in the collapsed island,
    /// whose frame NotchView sets. Vello's own bot (`theo`) falls back to the starter look while the store has none.
    static func botFace(botID: String, state: String) -> AnyView {
        let bot = BotsStore.shared.bot(botID)
            ?? (botID == NotchContent.defaultSelfBotID ? BotImport.starter(on: BotImport.starterEngineBeforeAnyBrain) : nil)
        guard let bot else { return AnyView(EmptyView()) }
        return AnyView(GeometryReader { proxy in
            CrewAvatar(look: bot.crewLook, size: min(proxy.size.width, proxy.size.height), pose: PixelState(rawValue: state) ?? .awake, interactive: false,
                       name: bot.name, ring: .black)
                .environment(\.colorScheme, .dark)
        })
    }

    /// The bot's chat in the main window, where its card can be answered, fixed or retried.
    private func openBotChat(_ botID: String) {
        TheoHomeWindowController.show(companionManager: companionManager)
        NotificationCenter.default.post(name: .theoOpenBot, object: botID)
    }

    private func makeActions() -> NotchActions {
        var actions = NotchActions(
            expand: { [weak self] in
                guard let self else { return }
                self.presentationStateMachine.clicked()
                self.applyPresentation()
                self.scheduleCollapseCheck()
            },
            selectAgent: { [weak self] agentID in
                self?.selectedAgentID = agentID
                self?.rebuildContent()
            },
            cancelAgent: { [weak self] agentID in
                guard let agentsCenter = self?.companionManager.agentsCenter, let record = agentsCenter.record(agentID), agentsCenter.canCancel(record) else { return }
                agentsCenter.cancel(record)
            },
            openReview: { [weak self] agentID in
                _ = self?.companionManager.codeModeController.showActiveReview(agentID: agentID)
            },
            showAgentsWindow: { [weak self] in
                self?.companionManager.showAgentsDashboard(activatesClicky: true)
            },
            setCodeModeEnabled: { [weak self] isEnabled in
                // The menu bar panel's switch does exactly this.
                self?.companionManager.codeModeController.setEnabled(isEnabled)
            }
        )
        actions.botFace = { botID, state in Self.botFace(botID: botID, state: state) }
        actions.botLineAction = { [weak self] botID in
            guard let self else { return }
            let store = BotsStore.shared
            if let bot = store.bot(botID), let connector = ConnectorHealth.shared.blockingConnector(of: botID) {
                Task { _ = await ConnectorHealth.shared.signIn(connector, forBot: bot) }
                return
            }
            self.openBotChat(botID)
        }
        actions.openBot = { [weak self] botID in self?.openBotChat(botID) }
        return actions
    }
}

/// Re-renders on every view-model change.
struct NotchRootView: View {
    @ObservedObject var viewModel: NotchViewModel
    let actions: NotchActions

    var body: some View {
        let _ = OverlayPerfMonitor.shared.note(.notchBodyEvaluations)
        NotchView(content: viewModel.content, layout: viewModel.layout, isExpanded: viewModel.isExpanded, actions: actions, style: viewModel.style,
                  hostOriginX: viewModel.hostOriginX)
            .ignoresSafeArea()
    }
}

/// Hosts the pill. The panel is never key, so the first click must reach
/// SwiftUI directly; hover comes from an .activeAlways tracking area.
final class NotchHostingView: NSHostingView<NotchRootView> {
    var onPointerActivity: (() -> Void)?
    var onDrag: ((CGPoint) -> Void)?
    private var lastDragLocation: CGPoint?

    override func mouseDown(with event: NSEvent) {
        lastDragLocation = NSEvent.mouseLocation
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        let location = NSEvent.mouseLocation
        if let last = lastDragLocation { onDrag?(CGPoint(x: location.x - last.x, y: location.y - last.y)) }
        lastDragLocation = location
        super.mouseDragged(with: event)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for trackingArea in trackingAreas where trackingArea.owner === self && trackingArea.userInfo?["notch"] != nil {
            removeTrackingArea(trackingArea)
        }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: ["notch": true]))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onPointerActivity?()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onPointerActivity?()
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        onPointerActivity?()
    }
}
