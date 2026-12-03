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

/// Whose face lives in the notch: needs you, failed, Vello busy, working, else Vello resting.
struct NotchFaceChoiceTests {
    static let air = MacBookAirNotch.self

    static func choice(_ content: NotchContent) -> NotchFaceChoice { NotchFaceChoice.choose(for: content) }

    @Test func restIsVellosOwnFaceAwake() {
        for content in [NotchContent(), Self.air.content(board: Self.air.board(ready: 5))] {
            #expect(Self.choice(content) == NotchFaceChoice(botID: "theo", state: "awake", reason: .rest))
        }
        var renamed = NotchContent()
        renamed.selfBotID = "vello-primary"
        #expect(Self.choice(renamed).botID == "vello-primary")
    }

    @Test func velloBusyShowsVelloInThatState() {
        #expect(Self.choice(Self.air.content(.thinking, status: "thinking…")) == NotchFaceChoice(botID: "theo", state: "thinking", reason: .companionBusy))
        #expect(Self.choice(Self.air.content(.listening, status: "listening…")).state == "listening")
        #expect(Self.choice(Self.air.content(.speaking, status: "speaking")).state == "talking")
        #expect(Self.choice(Self.air.content(orbiting: ["w1"])) == NotchFaceChoice(botID: "theo", state: "working", reason: .companionBusy))
    }

    @Test func priorityNeedsYouThenFailedThenVelloThenWorking() {
        // Everything at once: the first bot that needs you.
        let all = Self.air.content(.thinking, status: "thinking…", orbiting: ["w1"], board: Self.air.board(needs: 2, failed: 2, working: 2, ready: 2))
        #expect(Self.choice(all) == NotchFaceChoice(botID: "b0", state: "needs", reason: .needsYou))
        // No one needs you: the first that failed, even while Vello thinks.
        let failed = Self.air.content(.thinking, status: "thinking…", board: Self.air.board(failed: 3, working: 1))
        #expect(Self.choice(failed) == NotchFaceChoice(botID: "b0", state: "failed", reason: .failed))
        // Vello busy beats a bot working.
        let busy = Self.air.content(.listening, status: "listening…", board: Self.air.board(working: 2))
        #expect(Self.choice(busy).reason == .companionBusy && Self.choice(busy).botID == "theo")
        // Vello quiet: the first bot working.
        let working = Self.air.content(board: Self.air.board(working: 3, ready: 1))
        #expect(Self.choice(working) == NotchFaceChoice(botID: "b0", state: "working", reason: .working))
    }

    /// Several bots in one lane: the board's order decides (the first given is the face).
    @Test func severalInOneLaneTakesTheFirstOnTheBoard() {
        let lines = [NotchBotLine(botID: "ready1", name: "R", state: "awake", lane: .ready, line: ""),
                     NotchBotLine(botID: "scout", name: "Scout", state: "needs", lane: .needsYou, line: ""),
                     NotchBotLine(botID: "ledger", name: "Ledger", state: "needs", lane: .needsYou, line: ""),
                     NotchBotLine(botID: "builder", name: "Builder", state: "failed", lane: .failed, line: "")]
        var content = NotchContent()
        content.apply(botBoard: NotchBots.board(from: lines))
        #expect(Self.choice(content).botID == "scout")
        content.apply(botBoard: NotchBots.board(from: Array(lines.dropFirst(1).dropFirst(1))))
        #expect(Self.choice(content).botID == "ledger")
    }

    @Test func chipIsTheLaneThatMattersMost() {
        #expect(NotchFaceChoice.chip(for: NotchBotTally()) == nil)
        #expect(NotchFaceChoice.chip(for: NotchBotTally(needsYou: 1, failed: 2, working: 3, ready: 4)) == NotchBotChip(lane: .needsYou, count: 1))
        #expect(NotchFaceChoice.chip(for: NotchBotTally(failed: 2, working: 3, ready: 4)) == NotchBotChip(lane: .failed, count: 2))
        #expect(NotchFaceChoice.chip(for: NotchBotTally(working: 3, ready: 4)) == NotchBotChip(lane: .working, count: 3))
        #expect(NotchFaceChoice.chip(for: NotchBotTally(ready: 12)) == NotchBotChip(lane: .ready, count: 12))
        #expect(NotchBotTally.countText(12) == "9+" && NotchBotTally.countText(9) == "9")
    }
}

/// The island on the Air (notch 646…825 × 32, status items from 869): x 606…865, the notch's height, the face in the
/// left wing, one count in the right wing, nothing in the notch, nothing below it.
struct NotchIslandGeometryTests {
    static let air = MacBookAirNotch.self

    static func airLayout(freeRight: CGFloat? = 44) -> NotchLayout {
        var layout = air.layout
        layout.freeWidthRightOfNotch = freeRight
        return layout
    }

    /// Every slot in a wing (global x), inside the island's height, none in the notch.
    static func check(_ slots: NotchContentSlots, layout: NotchLayout, label: String) {
        let notch = layout.notchRect
        #expect(slots.panelFrame.maxY == layout.screenFrame.maxY && slots.panelFrame.height == notch.height, "\(label)")
        #expect(slots.panelFrame.minX == notch.minX - NotchGeometry.islandWingWidth, "\(label) \(slots.panelFrame)")
        #expect(slots.panelFrame.maxX == notch.maxX + slots.rightWingWidth, "\(label)")
        for slot in slots.namedSlots {
            let globalMinX = slots.panelFrame.minX + slot.rect.minX, globalMaxX = slots.panelFrame.minX + slot.rect.maxX
            let inLeftWing = globalMinX >= slots.panelFrame.minX - 0.001 && globalMaxX <= notch.minX + 0.001
            let inRightWing = globalMinX >= notch.maxX - 0.001 && globalMaxX <= slots.panelFrame.maxX + 0.001
            #expect(inLeftWing || inRightWing, "\(label) \(slot.name) \(slot.rect) not in a wing")
            #expect(slot.rect.minY >= -0.001 && slot.rect.maxY <= notch.height + 0.001, "\(label) \(slot.name) outside the notch's height")
        }
        #expect(!slots.overlapsNotch, "\(label)")
        let face = slots.islandFace ?? .zero
        #expect(face.size == CGSize(width: NotchGeometry.islandFaceSize, height: NotchGeometry.islandFaceSize), "\(label)")
        #expect(abs(face.midY - notch.height / 2) < 0.001, "\(label): face centred vertically")
        #expect(slots.headerLeft == nil && slots.headerRight == nil && slots.body == nil, "\(label)")
    }

    @Test func airIslandFrame() throws {
        let layout = Self.airLayout()
        let rest = NotchGeometry.contentSlots(content: Self.air.content(board: Self.air.board(ready: 5)), layout: layout, isExpanded: false)
        #expect(rest.panelFrame == CGRect(x: 606, y: 924, width: 259, height: 32))
        #expect(rest.leftWingWidth == 40 && rest.rightWingWidth == 40)
        #expect(abs(rest.panelFrame.midX - layout.notchRect.midX) < 0.001, "centred on the camera")
        #expect(rest.islandFace == CGRect(x: 8, y: 4, width: 24, height: 24))
        #expect(try #require(rest.islandChip) == CGRect(x: 40 + 179 + 8, y: 8, width: 24, height: 16))
        #expect(rest.islandChipLane == NotchBotChip(lane: .ready, count: 5))
        #expect(rest.faceChoice == NotchFaceChoice(botID: "theo", state: "awake", reason: .rest))
        Self.check(rest, layout: layout, label: "rest")
        // No bots: the notch and the face wing only.
        let none = NotchGeometry.contentSlots(content: NotchContent(), layout: layout, isExpanded: false)
        #expect(none.panelFrame == CGRect(x: 606, y: 924, width: 219, height: 32) && none.islandChip == nil && none.rightWingWidth == 0)
        Self.check(none, layout: layout, label: "no bots")
        for state in MacBookAirNotch.collapsedStates {
            Self.check(NotchGeometry.contentSlots(content: state.content, layout: layout, isExpanded: false), layout: layout, label: state.name)
        }
    }

    /// The right wing never reaches a status item: wing ≤ free − 4, dropped when the chip (24 + 2 × 6) can't fit.
    @Test func rightWingKeepsClearOfTheStatusItems() {
        #expect(NotchGeometry.islandRightWingWidth(freeWidthRightOfNotch: 44) == 40)
        #expect(NotchGeometry.islandRightWingWidth(freeWidthRightOfNotch: nil) == 40)
        #expect(NotchGeometry.islandRightWingWidth(freeWidthRightOfNotch: 40) == 36)
        #expect(NotchGeometry.islandRightWingWidth(freeWidthRightOfNotch: 39) == 0)
        #expect(NotchGeometry.islandRightWingWidth(freeWidthRightOfNotch: 30) == 0)
        let content = Self.air.content(board: Self.air.board(working: 2))
        for (free, expectedWing) in [(CGFloat(44), CGFloat(40)), (39, 0), (30, 0)] {
            let layout = Self.airLayout(freeRight: free)
            let slots = NotchGeometry.contentSlots(content: content, layout: layout, isExpanded: false)
            #expect(slots.rightWingWidth == expectedWing, "free \(free)")
            #expect((slots.islandChip == nil) == (expectedWing == 0), "free \(free)")
            #expect(slots.panelFrame.maxX <= layout.notchRect.maxX + free - NotchGeometry.islandStatusItemGap + 0.001, "free \(free)")
            Self.check(slots, layout: layout, label: "free \(free)")
        }
        let unknown = NotchGeometry.contentSlots(content: content, layout: Self.airLayout(freeRight: nil), isExpanded: false)
        #expect(unknown.rightWingWidth == 40)
        // On the Air the wing ends at 865, 4 pt before the first status item at 869.
        #expect(NotchGeometry.panelFrame(content: content, layout: Self.airLayout(), isExpanded: false).maxX == 865)
    }

    /// Notch widths 140…260 × heights 32/37/38, every state: the face stays 24 pt, centred vertically, the island the
    /// notch's height, every slot in a wing.
    @Test func sweepEveryNotchAndState() {
        let widths: [CGFloat] = Array(stride(from: CGFloat(140), through: 260, by: 10)) + [179, 185, 188, 224]
        let boards: [(Int, Int, Int, Int)] = [(0, 0, 0, 0), (0, 0, 0, 5), (1, 0, 0, 0), (2, 1, 0, 2), (0, 0, 3, 0), (3, 3, 3, 3), (0, 12, 0, 0)]
        let phases: [(NotchCompanionPhase, String)] = [(.idle, ""), (.thinking, "thinking…"), (.listening, "listening…"), (.speaking, "speaking")]
        var checked = 0
        for width in widths {
            for height in [CGFloat(32), 37, 38] {
                var layout = NotchSlotTests.layout(width: width, height: height)
                layout.freeWidthRightOfNotch = 44
                for (phase, status) in phases {
                    for (needs, failed, working, ready) in boards {
                        let content = Self.air.content(phase, status: status, board: Self.air.board(needs: needs, failed: failed, working: working, ready: ready))
                        let slots = NotchGeometry.contentSlots(content: content, layout: layout, isExpanded: false)
                        let label = "\(width)x\(height) \(phase) n\(needs) f\(failed) w\(working) r\(ready)"
                        Self.check(slots, layout: layout, label: label)
                        #expect((slots.islandChip != nil) == (needs + failed + working + ready > 0), "\(label)")
                        if slots.islandChip != nil { #expect(abs(slots.panelFrame.midX - layout.notchRect.midX) < 0.001, "\(label)") }
                        checked += 1
                    }
                }
            }
        }
        #expect(checked == widths.count * 3 * phases.count * boards.count)
    }

    @Test func simulatedStatusItems() {
        let air = NotchScreenMetrics.simulatedStatusItemFrames(from: NotchScreenMetrics.defaultSimulatedStatusItems, screenFrame: MacBookAirNotch.screen, height: 32)
        #expect(air.map(\.minX) == [869, 917, 951])
        #expect(air.map(\.width) == [48, 34, NotchScreenMetrics.simulatedLastStatusItemWidth])
        let wide = NotchScreenMetrics.simulatedStatusItemFrames(from: "869", screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440), height: 32)
        #expect(wide.map(\.minX) == [869 + 545])
        #expect(NotchScreenMetrics.simulatedStatusItemFrames(from: "off", screenFrame: MacBookAirNotch.screen, height: 32).isEmpty)
    }

    /// Opening looks like the notch growing: the collapsed island lies inside the top band of the expanded panel, both
    /// flush with the top; expanded, the header is still a row under the notch.
    @Test func expandedOpensFromTheIsland() {
        for state in MacBookAirNotch.collapsedStates {
            let expandedSlots = NotchGeometry.contentSlots(content: state.content, layout: Self.airLayout(), isExpanded: true)
            for slot in expandedSlots.namedSlots { #expect(slot.rect.minY >= 32, "\(state.name) \(slot.name) in the menu bar band") }
            #expect(!expandedSlots.overlapsNotch, "\(state.name)")
            let collapsed = NotchGeometry.panelFrame(content: state.content, layout: Self.airLayout(), isExpanded: false)
            let expanded = NotchGeometry.panelFrame(content: state.content, layout: Self.airLayout(), isExpanded: true)
            #expect(expanded.maxY == collapsed.maxY && expanded.minX <= collapsed.minX && expanded.maxX >= collapsed.maxX, "\(state.name)")
            #expect(abs(expanded.midX - Self.air.notchRect.midX) < 0.01, "\(state.name)")
        }
    }

    /// The plain screen keeps today's pill: the island isn't used there.
    @Test func plainScreenIsUntouched() {
        let layout = NotchGeometry.layout(for: NotchGeometryTests.ultrawide)
        let content = MacBookAirNotch.content(board: MacBookAirNotch.board(ready: 5))
        #expect(NotchGeometry.pillSize(content: content, layout: layout, isExpanded: false)
            == NotchGeometry.collapsedSize(layout: layout, isIdle: false, botChipCount: 1))
        #expect(NotchGeometry.panelFrame(content: content, layout: layout, isExpanded: false).midX == layout.notchRect.midX)
        let slots = NotchGeometry.contentSlots(content: content, layout: layout, isExpanded: false)
        #expect(slots.islandFace == nil && slots.islandChip == nil && slots.faceChoice == nil)
    }
}

/// The drawing itself on the Air's geometry (179 × 32 notch, status items at 869, 917, 951), dark and light, through
/// NotchSimulationRender with the hardware notch painted on top, compared pixel by pixel with the same canvas without
/// the pill: below the notch's bottom edge every pixel is the background (nothing hangs below, ever); in the menu bar
/// band only the island differs; inside the island every pixel outside the face and chip slots is pure black (only the
/// two outer bottom corners may blend black into the background, never brighter); no pixel over a status item changes;
/// the face slot is lit at rest.
@MainActor
struct NotchIslandPixelTests {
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
        var belowNotch = 0, outsideIsland = 0, overStatusItem = 0, notBlack = 0, brighterCorner = 0
        var faceLit = 0, chipLit = 0
        var firstNotBlack: CGPoint?
    }

    /// `doctor` may paint on the pill's bitmap before it is examined (pixel rect of the island), to prove a stroke is caught.
    static func examine(content: NotchContent, isDark: Bool, doctor: ((NSBitmapImageRep, CGRect) -> Void)? = nil) throws -> (Findings, NotchContentSlots) {
        var layout = MacBookAirNotch.layout
        layout.freeWidthRightOfNotch = 44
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
        let island = CGRect(x: slots.panelFrame.minX - canvasMinX, y: 0, width: slots.panelFrame.width, height: slots.panelFrame.height)
        doctor?(withPill, CGRect(x: island.minX * scale, y: island.minY * scale, width: island.width * scale, height: island.height * scale))
        let statusItems = items.map { CGRect(x: $0.minX - canvasMinX, y: 0, width: $0.width, height: notch.height) }
        let slotRects = slots.namedSlots.map { (name: $0.name, rect: $0.rect.offsetBy(dx: island.minX, dy: 0)) }
        let corner = NotchGeometry.islandBottomCornerRadius
        var findings = Findings()
        for pixelY in 0..<withPill.pixelsHigh {
            for pixelX in 0..<withPill.pixelsWide {
                let point = CGPoint(x: (CGFloat(pixelX) + 0.5) / scale, y: (CGFloat(pixelY) + 0.5) / scale)
                let color = channels(withPill, pixelX, pixelY), background = channels(without, pixelX, pixelY)
                let same = abs(color.red - background.red) <= 1 && abs(color.green - background.green) <= 1 && abs(color.blue - background.blue) <= 1
                if point.y >= notch.height {
                    if !same { findings.belowNotch += 1 }
                    continue
                }
                if notch.contains(point) { continue }
                if statusItems.contains(where: { $0.contains(point) }) && !same { findings.overStatusItem += 1 }
                guard island.contains(point) else {
                    if !same { findings.outsideIsland += 1 }
                    continue
                }
                if let slot = slotRects.first(where: { $0.rect.contains(point) }) {
                    if color != (0, 0, 0) {
                        if slot.name == "islandFace" { findings.faceLit += 1 }
                        if slot.name == "islandChip" { findings.chipLit += 1 }
                    }
                    continue
                }
                let inBottomCorner = point.y > island.maxY - corner && (point.x < island.minX + corner || point.x > island.maxX - corner)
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

    static var states: [(name: String, content: NotchContent)] {
        MacBookAirNotch.collapsedStates + [("1working", MacBookAirNotch.content(board: MacBookAirNotch.board(working: 1, ready: 2)))]
    }

    @Test func islandIsTheNotchsHeightPureBlackAndClearOfTheStatusItems() throws {
        for state in Self.states {
            for isDark in [true, false] {
                let (findings, slots) = try Self.examine(content: state.content, isDark: isDark)
                let label = "\(state.name) \(isDark ? "dark" : "light")"
                #expect(findings.belowNotch == 0, "\(label): \(findings.belowNotch) pixels changed below the notch's bottom edge")
                #expect(findings.outsideIsland == 0, "\(label): \(findings.outsideIsland) pixels changed in the menu bar outside the island")
                #expect(findings.overStatusItem == 0, "\(label): \(findings.overStatusItem) pixels changed over a status item")
                #expect(findings.notBlack == 0, "\(label): \(findings.notBlack) island pixels not pure black outside the slots, first at \(String(describing: findings.firstNotBlack))")
                #expect(findings.brighterCorner == 0, "\(label): \(findings.brighterCorner) corner pixels brighter than the background")
                #expect(findings.faceLit > 20, "\(label): the face isn't visible (\(findings.faceLit) lit pixels)")
                if slots.islandChip != nil { #expect(findings.chipLit > 10, "\(label): the chip isn't visible") }
            }
        }
    }

    /// The check catches an outline: a 14 % white 1 pt stroke round the island makes it fail.
    @Test func aFaintStrokeIsCaught() throws {
        let (findings, _) = try Self.examine(content: MacBookAirNotch.content(board: MacBookAirNotch.board(ready: 5)), isDark: true) { bitmap, islandPixels in
            // 14 % white over black is 36 of 255: a 1 pt (2 px) line along the island's sides and bottom edge.
            var stroke = [36, 36, 36, 255]
            let minX = Int(islandPixels.minX), maxX = Int(islandPixels.maxX) - 1, maxY = Int(islandPixels.maxY) - 1
            for pixelX in minX...maxX { for pixelY in (maxY - 1)...maxY { bitmap.setPixel(&stroke, atX: pixelX, y: pixelY) } }
            for pixelY in 0...maxY {
                for pixelX in [minX, minX + 1, maxX - 1, maxX] { bitmap.setPixel(&stroke, atX: pixelX, y: pixelY) }
            }
        }
        #expect(findings.notBlack > 50, "a 14 % stroke must be caught (\(findings.notBlack))")
    }

    @Test func restShowsVellosFaceAndTheReadyCount() throws {
        for isDark in [true, false] {
            let (findings, slots) = try Self.examine(content: MacBookAirNotch.content(board: MacBookAirNotch.board(ready: 5)), isDark: isDark)
            #expect(slots.isResting && slots.islandChip != nil)
            #expect(findings.faceLit > 100 && findings.chipLit > 40, "face \(findings.faceLit), chip \(findings.chipLit)")
        }
    }
}

/// The proof pictures for the Air (fallback faces; the app's `uiPixel {action: notchFaces}` draws the real ones): the render
/// with the black notch and its camera dot painted on top, and the x-ray, dark and light, with the Air's simulated status
/// items. Written to NOTCH_PROOF_DIR when set, else ~/Library/Logs/Clicky/renders/notch-sim/.
@MainActor
struct NotchAirProofPictureTests {
    static var outputDirectory: URL {
        if let directory = ProcessInfo.processInfo.environment["NOTCH_PROOF_DIR"], !directory.isEmpty { return URL(fileURLWithPath: directory) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Clicky/renders/notch-sim", isDirectory: true)
    }

    @Test func writesTheAirPictures() throws {
        try FileManager.default.createDirectory(at: Self.outputDirectory, withIntermediateDirectories: true)
        var layout = MacBookAirNotch.layout
        layout.freeWidthRightOfNotch = 44
        let states: [(name: String, content: NotchContent, isExpanded: Bool)] = NotchIslandPixelTests.states.map { ($0.name, $0.content, false) } + [
            ("expanded-2bots", NotchSimulationRender.sampleContent(isBusy: false, botCount: 2), true),
            ("expanded-6bots", NotchSimulationRender.sampleContent(isBusy: false, botCount: 6), true)
        ]
        for state in states {
            for isDark in [true, false] {
                for isXRay in [false, true] {
                    let data = try #require(NotchSimulationRender.pngData(content: state.content, layout: layout, isExpanded: state.isExpanded,
                                                                          isXRay: isXRay, statusItemFrames: MacBookAirNotch.simulatedStatusItemFrames, isDark: isDark))
                    try data.write(to: Self.outputDirectory.appendingPathComponent("island-\(state.name)-\(isDark ? "dark" : "light")\(isXRay ? "-xray" : "").png"))
                }
            }
        }
    }
}

