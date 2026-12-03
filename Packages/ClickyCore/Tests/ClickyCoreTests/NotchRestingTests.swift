import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ClickyCore

/// The MacBook Air the owner looked at (read from it running build 202612031024, Dark mode): 1470 × 956, top inset 32,
/// auxiliary areas x 0…646 and 825…1470 (the notch is 646…825, 179 × 32), status items starting at 869, 917, 951, 989,
/// 1029, 1065, 1098. Build 202612031024 drew a 351 pt bar across the notch ("behind the notch"); build 202612031253
/// rested as exactly the notch ("hides behind the notch"). The drop puts the content under the camera, inside the notch's width.
enum MacBookAirNotch {
    static let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
    static let notchRect = CGRect(x: 646, y: 924, width: 179, height: 32)
    static let statusItemXs: [CGFloat] = [869, 917, 951, 989, 1029, 1065, 1098]
    static var statusItemFrames: [CGRect] {
        let edges = statusItemXs + [1134]
        return statusItemXs.indices.map { CGRect(x: edges[$0], y: 924, width: edges[$0 + 1] - edges[$0], height: 32) }
    }
    static let metrics = NotchScreenMetrics(screenFrame: screen, safeAreaTopInset: 32,
                                            auxiliaryTopLeftArea: CGRect(x: 0, y: 924, width: 646, height: 32),
                                            auxiliaryTopRightArea: CGRect(x: 825, y: 924, width: 645, height: 32), menuBarHeight: 32)
    static var layout: NotchLayout { NotchGeometry.layout(for: metrics) }
    /// The three status items the test profile simulates (869, 917, 951).
    static var simulatedStatusItemFrames: [CGRect] { Array(statusItemFrames.prefix(3)) }

    static func board(needs: Int = 0, failed: Int = 0, working: Int = 0, ready: Int = 0) -> NotchBots.Board {
        var lines: [NotchBotLine] = []
        func add(_ lane: NotchBotLane, _ count: Int, _ state: String) {
            for _ in 0..<count {
                lines.append(NotchBotLine(botID: "b\(lines.count)", name: "Bot \(lines.count)", state: state, lane: lane, line: "Something", button: "Open"))
            }
        }
        add(.needsYou, needs, "needs")
        add(.failed, failed, "failed")
        add(.working, working, "working")
        add(.ready, ready, "awake")
        return NotchBots.board(from: lines)
    }

    static func content(_ phase: NotchCompanionPhase = .idle, status: String = "", orbiting: [String] = [], board: NotchBots.Board = board()) -> NotchContent {
        var content = NotchContent(phase: phase, statusText: status, orbitingAgentIDs: orbiting)
        content.apply(botBoard: board)
        return content
    }

    static var restingStates: [(name: String, content: NotchContent)] {
        [("rest-5ready", content(board: board(ready: 5))), ("rest-nobots", NotchContent())]
    }

    /// The picture states, shared by the pixel test and the proof pictures.
    static var showingStates: [(name: String, content: NotchContent)] {
        [("thinking", content(.thinking, status: "thinking…", board: board(ready: 5))),
         ("listening-long", content(.listening, status: "listening for what to do next…", board: board(ready: 5))),
         ("2needs-1failed", content(board: board(needs: 2, failed: 1, ready: 2))),
         ("needs-thinking", content(.thinking, status: "thinking…", board: board(needs: 1, ready: 4))),
         ("3working", content(board: board(working: 3))),
         ("working-helpers", content(orbiting: ["w1", "w2"], board: board(working: 1, ready: 2)))]
    }

    static var collapsedStates: [(name: String, content: NotchContent)] { restingStates + showingStates }
}

struct NotchRestingRuleTests {
    @Test func readyBotsAloneRest() {
        #expect(NotchGeometry.isResting(NotchContent()))
        let fiveReady = MacBookAirNotch.content(board: MacBookAirNotch.board(ready: 5))
        // The words "5 bots ready" are the board's, not the companion's: they don't wake the pill.
        #expect(fiveReady.statusText == "5 bots ready" && fiveReady.statusIsFromBots && fiveReady.wingStatusText.isEmpty)
        #expect(NotchGeometry.isResting(fiveReady))
        #expect(NotchGeometry.isResting(MacBookAirNotch.content(board: MacBookAirNotch.board(ready: 1))))
    }

    @Test func anythingToSayShows() {
        let showing: [(String, NotchContent)] = [
            ("needs you", MacBookAirNotch.content(board: MacBookAirNotch.board(needs: 1, ready: 3))),
            ("failed", MacBookAirNotch.content(board: MacBookAirNotch.board(failed: 1))),
            ("working", MacBookAirNotch.content(board: MacBookAirNotch.board(working: 2, ready: 1))),
            ("thinking", MacBookAirNotch.content(.thinking, status: "thinking…")),
            ("listening", MacBookAirNotch.content(.listening, status: "listening…")),
            ("speaking", MacBookAirNotch.content(.speaking, status: "speaking")),
            ("orbiting helpers", MacBookAirNotch.content(orbiting: ["w1"])),
            ("status text", MacBookAirNotch.content(status: "coding: clicky-scratch", board: MacBookAirNotch.board(ready: 2)))
        ]
        for (label, content) in showing {
            #expect(!NotchGeometry.isResting(content), "\(label)")
        }
    }

    /// The board's words never stick: once a bot stops needing you, its words go with it.
    @Test func boardWordsAreReplacedWhenTheBoardChanges() {
        var content = MacBookAirNotch.content(board: MacBookAirNotch.board(needs: 1))
        #expect(content.statusText == "Bot 0 needs you" && content.statusIsFromBots)
        content.apply(botBoard: MacBookAirNotch.board(ready: 3))
        #expect(content.statusText == "3 bots ready" && NotchGeometry.isResting(content))
    }
}

struct NotchDropPlanTests {
    static let air = MacBookAirNotch.self

    /// Every slot of a collapsed drop, in global x and pill-local y.
    static func check(_ slots: NotchContentSlots, layout: NotchLayout, label: String) {
        let notch = layout.notchRect
        // The drop is exactly the notch's x-extent, flush with the top, a row taller.
        #expect(slots.panelFrame.minX == notch.minX && slots.panelFrame.width == notch.width, "\(label) \(slots.panelFrame)")
        #expect(slots.panelFrame.maxY == layout.screenFrame.maxY, "\(label)")
        #expect(slots.rowHeight == (slots.isResting ? 16 : 24), "\(label)")
        #expect(slots.panelFrame.height == notch.height + slots.rowHeight, "\(label)")
        #expect(slots.headerLeft == nil && slots.headerRight == nil, "\(label)")
        for slot in slots.namedSlots {
            let globalMinX = slots.panelFrame.minX + slot.rect.minX, globalMaxX = slots.panelFrame.minX + slot.rect.maxX
            #expect(globalMinX >= notch.minX - 0.001 && globalMaxX <= notch.maxX + 0.001, "\(label) \(slot.name) \(slot.rect)")
            #expect(slot.rect.minY >= notch.height - 0.001, "\(label) \(slot.name) above the notch's bottom: \(slot.rect)")
            #expect(slot.rect.maxY <= slots.pillSize.height + 0.001, "\(label) \(slot.name) below the drop")
            if slot.name != "dropUrgencyLine" {
                // 10 pt side padding.
                #expect(slot.rect.minX >= NotchGeometry.dropSidePadding - 0.001 && slot.rect.maxX <= notch.width - NotchGeometry.dropSidePadding + 0.001,
                        "\(label) \(slot.name) inside the padding")
            }
        }
        #expect(!slots.overlapsNotch, "\(label)")
        #expect(slots.dropLogo != nil, "\(label): the logo always shows")
    }

    @Test func restIsThePeekRowWithTheLogoAndTheReadyCount() throws {
        let layout = Self.air.layout
        let fiveReady = Self.air.content(board: Self.air.board(ready: 5))
        let slots = NotchGeometry.contentSlots(content: fiveReady, layout: layout, isExpanded: false)
        #expect(slots.isResting && slots.rowHeight == NotchGeometry.dropPeekRowHeight)
        #expect(slots.panelFrame == CGRect(x: 646, y: 956 - 48, width: 179, height: 48))
        #expect(try #require(slots.dropLogo).width == NotchGeometry.dropPeekLogoSize)
        #expect(slots.dropChips != nil && slots.dropStatus == nil && slots.dropUrgencyLine == nil)
        let drawn = slots.drawnChips(of: fiveReady.botTally)
        #expect(drawn.chips.map(\.lane) == [.ready] && drawn.chips.first?.count == 5)
        Self.check(slots, layout: layout, label: "rest 5 ready")
        // No bots at all: the logo alone, still the peek row.
        let empty = NotchGeometry.contentSlots(content: NotchContent(), layout: layout, isExpanded: false)
        #expect(empty.isResting && empty.rowHeight == 16 && empty.dropChips == nil && empty.dropLogo != nil)
        Self.check(empty, layout: layout, label: "rest no bots")
        // The board's words ("5 bots ready") are never drawn in the drop: the chip says it.
        #expect(slots.dropStatusText.isEmpty)
    }

    @Test func showingIsTheFullRow() throws {
        for state in MacBookAirNotch.showingStates {
            let slots = NotchGeometry.contentSlots(content: state.content, layout: Self.air.layout, isExpanded: false)
            #expect(!slots.isResting && slots.rowHeight == NotchGeometry.dropShowingRowHeight, "\(state.name)")
            #expect(try #require(slots.dropLogo).width == NotchGeometry.dropShowingLogoSize, "\(state.name)")
            Self.check(slots, layout: Self.air.layout, label: state.name)
        }
        let thinking = NotchGeometry.contentSlots(content: Self.air.content(.thinking, status: "thinking…", board: Self.air.board(ready: 5)),
                                                  layout: Self.air.layout, isExpanded: false)
        #expect(thinking.dropStatusText == "thinking…")
        let long = NotchGeometry.contentSlots(content: Self.air.content(.listening, status: "listening for what to do next…", board: Self.air.board(ready: 5)),
                                              layout: Self.air.layout, isExpanded: false)
        #expect(long.dropStatusText.hasSuffix("…") && long.dropStatusText.count >= NotchGeometry.minimumStatusCharacters + 1)
        #expect(long.dropStatusText.hasPrefix("listening"))
        let urgent = NotchGeometry.contentSlots(content: Self.air.content(board: Self.air.board(needs: 2, failed: 1, ready: 2)),
                                                layout: Self.air.layout, isExpanded: false)
        let line = try #require(urgent.dropUrgencyLine)
        #expect(line.height == 2 && line.maxY == urgent.pillSize.height && line.minX == NotchGeometry.dropBottomCornerRadius)
        #expect(urgent.drawnChips(of: Self.air.content(board: Self.air.board(needs: 2, failed: 1, ready: 2)).botTally).chips.map(\.lane)
            == [.needsYou, .failed, .ready])
    }

    @Test func statusIsMeasuredShortenedAtTheTailThenDropped() {
        let full = NotchGeometry.statusTextWidth("thinking…")
        #expect(full > 30 && full < 80)
        #expect(NotchGeometry.fittedStatusText("thinking…", availableWidth: full) == "thinking…")
        let cut = NotchGeometry.fittedStatusText("listening for what to do next…", availableWidth: 70)
        #expect(cut?.hasPrefix("listen") == true && cut?.hasSuffix("…") == true)
        #expect(NotchGeometry.statusTextWidth(cut ?? "") <= 70)
        // Fewer than four characters would fit: dropped.
        #expect(NotchGeometry.fittedStatusText("thinking…", availableWidth: NotchGeometry.statusTextWidth("thin…") - 1) == nil)
        #expect(NotchGeometry.fittedStatusText("thinking…", availableWidth: NotchGeometry.statusTextWidth("thin…")) == "thin…")
        #expect(NotchGeometry.fittedStatusText("", availableWidth: 300) == nil)
    }

    /// Notch widths 140…260, heights 32/37/38, 0–12 bots across the lanes, idle/thinking/listening/long caption:
    /// every slot inside the notch's width and under it, the group centred under the camera, nothing beside the notch.
    @Test func sweepEveryNotchAndState() throws {
        let widths: [CGFloat] = Array(stride(from: CGFloat(140), through: 260, by: 10)) + [179, 185, 188, 224]
        let phases: [(String, NotchCompanionPhase, String)] = [("idle", .idle, ""), ("thinking", .thinking, "thinking…"),
                                                               ("listening", .listening, "listening…"),
                                                               ("caption", .speaking, "The middle one wins on battery by about two hours")]
        let boards: [(Int, Int, Int, Int)] = [(0, 0, 0, 0), (0, 0, 0, 5), (1, 0, 0, 0), (2, 1, 0, 2), (0, 0, 3, 0), (1, 1, 1, 1), (3, 3, 3, 3), (4, 2, 3, 3), (0, 12, 0, 0)]
        var checked = 0
        for width in widths {
            for height in [CGFloat(32), 37, 38] {
                let layout = NotchSlotTests.layout(width: width, height: height)
                for (phaseName, phase, status) in phases {
                    for (needs, failed, working, ready) in boards {
                        let content = Self.air.content(phase, status: status, board: Self.air.board(needs: needs, failed: failed, working: working, ready: ready))
                        let slots = NotchGeometry.contentSlots(content: content, layout: layout, isExpanded: false)
                        let label = "\(width)x\(height) \(phaseName) n\(needs) f\(failed) w\(working) r\(ready)"
                        Self.check(slots, layout: layout, label: label)
                        let plan = NotchGeometry.dropPlan(content: content, layout: layout)
                        #expect(abs(plan.contentGroup.midX - width / 2) <= 0.5, "\(label): group centre \(plan.contentGroup.midX)")
                        if !plan.statusText.isEmpty && plan.statusText != status {
                            #expect(plan.statusText.hasSuffix("…") && plan.statusText.count >= NotchGeometry.minimumStatusCharacters + 1, "\(label)")
                        }
                        // Every urgent lane is drawn or counted in "+N".
                        let urgentBots = needs + failed + working
                        let drawn = slots.drawnChips(of: content.botTally)
                        let drawnUrgent = drawn.chips.filter { $0.lane != .ready }.reduce(0) { $0 + $1.count }
                        #expect(drawnUrgent + drawn.overflowBotCount == urgentBots, "\(label)")
                        checked += 1
                    }
                }
            }
        }
        #expect(checked == widths.count * 3 * phases.count * boards.count)
    }

    /// A notch too narrow for the three urgent chips: they become a chip and "+N", never pushed outside the drop.
    @Test func narrowNotchTrimsChipsToPlusN() {
        let layout = NotchLayout(notchRect: CGRect(x: 650, y: 950, width: 100, height: 32), hasPhysicalNotch: true,
                                 screenFrame: CGRect(x: 0, y: 0, width: 1400, height: 982))
        let content = Self.air.content(.thinking, status: "thinking…", board: Self.air.board(needs: 2, failed: 1, working: 3))
        let slots = NotchGeometry.contentSlots(content: content, layout: layout, isExpanded: false)
        #expect(slots.visibleChipCount == 1 && slots.hasOverflowChip)
        let drawn = slots.drawnChips(of: content.botTally)
        #expect(drawn.chips.first?.lane == .needsYou && drawn.overflowBotCount == 4)
        #expect(slots.dropStatus == nil)
        Self.check(slots, layout: layout, label: "100 wide")
    }

    @Test func simulatedStatusItems() {
        let air = NotchScreenMetrics.simulatedStatusItemFrames(from: NotchScreenMetrics.defaultSimulatedStatusItems, screenFrame: MacBookAirNotch.screen, height: 32)
        #expect(air.map(\.minX) == [869, 917, 951])
        #expect(air.map(\.width) == [48, 34, NotchScreenMetrics.simulatedLastStatusItemWidth])
        let wide = NotchScreenMetrics.simulatedStatusItemFrames(from: "869", screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440), height: 32)
        #expect(wide.map(\.minX) == [869 + 545])
        #expect(NotchScreenMetrics.simulatedStatusItemFrames(from: "off", screenFrame: MacBookAirNotch.screen, height: 32).isEmpty)
    }

    /// The expansion opens out of the drop: the collapsed drop is the top centre of the expanded panel, and the
    /// expanded header is a row under the notch too.
    @Test func expandedOpensFromTheDrop() throws {
        for state in MacBookAirNotch.collapsedStates {
            let expandedSlots = NotchGeometry.contentSlots(content: state.content, layout: Self.air.layout, isExpanded: true)
            for slot in expandedSlots.namedSlots { #expect(slot.rect.minY >= 32, "\(state.name) \(slot.name) in the menu bar band") }
            #expect(!expandedSlots.overlapsNotch, "\(state.name)")
            let collapsed = NotchGeometry.panelFrame(content: state.content, layout: Self.air.layout, isExpanded: false)
            let expanded = NotchGeometry.panelFrame(content: state.content, layout: Self.air.layout, isExpanded: true)
            #expect(abs(expanded.midX - collapsed.midX) < 0.01 && expanded.maxY == collapsed.maxY, "\(state.name)")
            #expect(expanded.minX < collapsed.minX && expanded.maxX > collapsed.maxX && expanded.minY < collapsed.minY, "\(state.name)")
        }
    }

    /// The plain screen keeps today's pill: the drop isn't used there.
    @Test func plainScreenIsUntouched() {
        let layout = NotchGeometry.layout(for: NotchGeometryTests.ultrawide)
        let content = MacBookAirNotch.content(board: MacBookAirNotch.board(ready: 5))
        #expect(NotchGeometry.pillSize(content: content, layout: layout, isExpanded: false)
            == NotchGeometry.collapsedSize(layout: layout, isIdle: false, botChipCount: 1))
        #expect(NotchGeometry.panelFrame(content: content, layout: layout, isExpanded: false).midX == layout.notchRect.midX)
        let slots = NotchGeometry.contentSlots(content: content, layout: layout, isExpanded: false)
        #expect(slots.dropLogo == nil && slots.rowHeight == 0)
    }
}

/// The drawing itself on the Air's geometry (179 × 32 notch, status items at 869, 917, 951), dark and light, through
/// NotchSimulationRender with the hardware notch painted on top: compared pixel by pixel with the same canvas without the
/// pill. In the menu bar band nothing outside the notch differs (nothing beside the notch, ever); below it, only the drop
/// differs; inside the drop every pixel outside the content slots is pure black (the straight edges sit on pixel
/// boundaries, so only the two bottom corners may blend black into the background, never brighter than it): no outline,
/// glow or shadow. At rest the logo and the ready chip are visible.
@MainActor
struct NotchDropPixelTests {
    static let scale: CGFloat = 2

    static func bitmap(_ data: Data?) throws -> NSBitmapImageRep {
        let pngData = try #require(data)
        return try #require(NSBitmapImageRep(data: pngData))
    }

    static func channels(_ bitmap: NSBitmapImageRep, _ pixelX: Int, _ pixelY: Int) -> (red: Int, green: Int, blue: Int) {
        var pixel = [Int](repeating: 0, count: 4)
        bitmap.getPixel(&pixel, atX: pixelX, y: pixelY)
        return (pixel[0], pixel[1], pixel[2])
    }

    struct Findings {
        var besideNotch = 0, outsideDrop = 0, notBlack = 0, brighterCorner = 0
        var logoLit = 0, chipsLit = 0
        var firstNotBlack: CGPoint?
    }

    static func examine(content: NotchContent, isDark: Bool) throws -> (Findings, NotchContentSlots) {
        let layout = MacBookAirNotch.layout
        let items = MacBookAirNotch.simulatedStatusItemFrames
        let withPill = try bitmap(NotchSimulationRender.pngData(content: content, layout: layout, isExpanded: false, scale: scale,
                                                               statusItemFrames: items, isDark: isDark))
        let without = try bitmap(NotchSimulationRender.pngData(content: content, layout: layout, isExpanded: false, scale: scale,
                                                              statusItemFrames: items, isDark: isDark, drawsPill: false))
        #expect(withPill.pixelsWide == without.pixelsWide && withPill.pixelsHigh == without.pixelsHigh)
        let slots = NotchGeometry.contentSlots(content: content, layout: layout, isExpanded: false)
        let canvasWidth = CGFloat(withPill.pixelsWide) / scale
        let canvasMinX = layout.notchRect.midX - canvasWidth / 2
        let notch = CGRect(x: layout.notchRect.minX - canvasMinX, y: 0, width: layout.notchRect.width, height: layout.notchRect.height)
        let drop = CGRect(x: slots.panelFrame.minX - canvasMinX, y: 0, width: slots.panelFrame.width, height: slots.panelFrame.height)
        let slotRects = slots.namedSlots.map { (name: $0.name, rect: $0.rect.offsetBy(dx: drop.minX, dy: 0)) }
        let corner = NotchGeometry.dropBottomCornerRadius
        var findings = Findings()
        for pixelY in 0..<withPill.pixelsHigh {
            for pixelX in 0..<withPill.pixelsWide {
                let point = CGPoint(x: (CGFloat(pixelX) + 0.5) / scale, y: (CGFloat(pixelY) + 0.5) / scale)
                if notch.contains(point) { continue }
                let color = channels(withPill, pixelX, pixelY), background = channels(without, pixelX, pixelY)
                let same = abs(color.red - background.red) <= 1 && abs(color.green - background.green) <= 1 && abs(color.blue - background.blue) <= 1
                if point.y < notch.height {
                    if !same { findings.besideNotch += 1 }
                    continue
                }
                guard drop.contains(point) else {
                    if !same { findings.outsideDrop += 1 }
                    continue
                }
                if let slot = slotRects.first(where: { $0.rect.contains(point) }) {
                    if color != (0, 0, 0) {
                        if slot.name == "dropLogo" { findings.logoLit += 1 }
                        if slot.name == "dropChips" { findings.chipsLit += 1 }
                    }
                    continue
                }
                let inBottomCorner = point.y > drop.maxY - corner && (point.x < drop.minX + corner || point.x > drop.maxX - corner)
                if inBottomCorner {
                    if color.red > background.red + 1 || color.green > background.green + 1 || color.blue > background.blue + 1 { findings.brighterCorner += 1 }
                } else if color != (0, 0, 0) {
                    findings.notBlack += 1
                    if findings.firstNotBlack == nil { findings.firstNotBlack = point }
                }
            }
        }
        return (findings, slots)
    }

    @Test func dropDrawsOnlyUnderTheNotchAndIsPureBlack() throws {
        for state in MacBookAirNotch.collapsedStates {
            for isDark in [true, false] {
                let (findings, slots) = try Self.examine(content: state.content, isDark: isDark)
                let label = "\(state.name) \(isDark ? "dark" : "light")"
                #expect(findings.besideNotch == 0, "\(label): \(findings.besideNotch) pixels changed in the menu bar beside the notch")
                #expect(findings.outsideDrop == 0, "\(label): \(findings.outsideDrop) pixels changed outside the drop")
                #expect(findings.notBlack == 0, "\(label): \(findings.notBlack) drop pixels not pure black outside the slots, first at \(String(describing: findings.firstNotBlack))")
                #expect(findings.brighterCorner == 0, "\(label): \(findings.brighterCorner) corner pixels brighter than the background (an outline or glow)")
                #expect(findings.logoLit > 10, "\(label): the logo isn't visible (\(findings.logoLit) lit pixels)")
                if slots.dropChips != nil { #expect(findings.chipsLit > 10, "\(label): the chips aren't visible") }
            }
        }
    }

    /// At rest the drop is not empty: the logo and the ready chip are lit.
    @Test func restShowsTheLogoAndTheReadyChip() throws {
        for isDark in [true, false] {
            let (findings, slots) = try Self.examine(content: MacBookAirNotch.content(board: MacBookAirNotch.board(ready: 5)), isDark: isDark)
            #expect(slots.isResting && slots.dropChips != nil)
            #expect(findings.logoLit > 20 && findings.chipsLit > 40, "logo \(findings.logoLit), chips \(findings.chipsLit)")
        }
    }
}

/// The proof pictures for the Air (the AFTER set; the BEFORE set comes from the starting code 37776bc): the render with
/// the black notch and its camera dot painted on top, and the x-ray (notch see-through red, the clearance dashed yellow,
/// the panel frame dashed cyan), dark and light, with the Air's simulated status items. Written to NOTCH_PROOF_DIR when
/// set, else ~/Library/Logs/Clicky/renders/notch-sim/.
@MainActor
struct NotchAirProofPictureTests {
    static var outputDirectory: URL {
        if let directory = ProcessInfo.processInfo.environment["NOTCH_PROOF_DIR"], !directory.isEmpty { return URL(fileURLWithPath: directory) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Clicky/renders/notch-sim", isDirectory: true)
    }

    @Test func writesTheAirPictures() throws {
        try FileManager.default.createDirectory(at: Self.outputDirectory, withIntermediateDirectories: true)
        let air = MacBookAirNotch.self
        let states: [(name: String, content: NotchContent, isExpanded: Bool)] = MacBookAirNotch.collapsedStates.map { ($0.name, $0.content, false) } + [
            ("expanded-2bots", NotchSimulationRender.sampleContent(isBusy: false, botCount: 2), true),
            ("expanded-6bots", NotchSimulationRender.sampleContent(isBusy: false, botCount: 6), true)
        ]
        for state in states {
            for isDark in [true, false] {
                for isXRay in [false, true] {
                    let data = try #require(NotchSimulationRender.pngData(content: state.content, layout: air.layout, isExpanded: state.isExpanded,
                                                                          isXRay: isXRay, statusItemFrames: air.simulatedStatusItemFrames, isDark: isDark))
                    try data.write(to: Self.outputDirectory.appendingPathComponent("after-\(state.name)-\(isDark ? "dark" : "light")\(isXRay ? "-xray" : "").png"))
                }
            }
        }
    }
}
