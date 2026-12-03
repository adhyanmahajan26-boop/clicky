import AppKit
import Foundation
import SwiftUI
import Testing
@testable import ClickyCore

/// The MacBook Air the owner looked at (read from it running build 202612031024, Dark mode): 1470 × 956, top inset 32,
/// auxiliary areas x 0…646 and 825…1470 (the notch is 646…825, 179 × 32), status items starting at 869, 917, 951, 989,
/// 1029, 1065, 1098. The shipped pill sat at 560…911 there: 351 pt of black bar over the notch and the first status item.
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
    /// The Air's layout with the free widths the app reads from its window list.
    static var layout: NotchLayout {
        let layout = NotchGeometry.layout(for: metrics)
        let free = NotchGeometry.freeWidths(notchRect: layout.notchRect, statusItemFrames: statusItemFrames)
        return layout.withFreeWidths(left: free.left, right: free.right)
    }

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

    /// The picture states, shared by the pixel test and the proof pictures.
    static var showingStates: [(name: String, content: NotchContent)] {
        [("thinking", content(.thinking, status: "thinking…", board: board(ready: 5))),
         ("listening-long", content(.listening, status: "listening for what to do next…", board: board(ready: 5))),
         ("2needs-1failed", content(board: board(needs: 2, failed: 1, ready: 2))),
         ("needs-thinking", content(.thinking, status: "thinking…", board: board(needs: 1, ready: 4))),
         ("working-helpers", content(orbiting: ["w1", "w2"], board: board(working: 1, ready: 2)))]
    }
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

struct NotchWingPlanTests {
    static let roomy = NotchSlotTests.layout(width: 200, height: 37)

    @Test func restingIsExactlyTheNotch() {
        for layout in [Self.roomy, MacBookAirNotch.layout] {
            let content = MacBookAirNotch.content(board: MacBookAirNotch.board(ready: 5))
            let slots = NotchGeometry.contentSlots(content: content, layout: layout, isExpanded: false)
            #expect(slots.isResting)
            #expect(slots.panelFrame == layout.notchRect)
            #expect(slots.pillSize == layout.notchRect.size)
            #expect(slots.leftWing == nil && slots.rightWing == nil && slots.leftFlare == 0 && slots.rightFlare == 0)
        }
    }

    @Test func eachSideOnlyAsWideAsItsContent() throws {
        let layout = Self.roomy
        let notch = layout.notchRect
        // Chips, no status: a left wing only; the black ends flush at the notch's right edge.
        let chipsOnly = NotchGeometry.contentSlots(content: MacBookAirNotch.content(board: MacBookAirNotch.board(needs: 2, failed: 1)), layout: layout, isExpanded: false)
        #expect(chipsOnly.rightWing == nil && chipsOnly.rightFlare == 0)
        #expect(chipsOnly.panelFrame.maxX == notch.maxX)
        let expectedLeft = NotchGeometry.notchClearance + NotchGeometry.logoFrameWidth + NotchGeometry.wingOuterPadding
            + NotchGeometry.botChipsLeadingGap + NotchGeometry.botChipsWidth(chipCount: 2)
        #expect(chipsOnly.panelFrame.minX == notch.minX - expectedLeft - NotchGeometry.topFlareRadius)
        // Thinking with no bots: the logo on the left, "thinking…" on the right, each its own width.
        let thinking = NotchGeometry.contentSlots(content: MacBookAirNotch.content(.thinking, status: "thinking…"), layout: layout, isExpanded: false)
        let left = try #require(thinking.leftWing), right = try #require(thinking.rightWing)
        #expect(left.width == NotchGeometry.logoFrameWidth)
        #expect(abs(right.width - NotchGeometry.estimatedStatusWidth("thinking…")) < 0.001)
        #expect(thinking.wingStatusText == "thinking…")
        #expect(thinking.panelFrame.maxX == notch.maxX + NotchGeometry.notchClearance + right.width + NotchGeometry.wingOuterPadding + NotchGeometry.topFlareRadius)
        #expect(!thinking.overlapsNotch && !chipsOnly.overlapsNotch)
    }

    @Test func statusIsShortenedAtTheTailThenDropped() {
        let width = NotchGeometry.statusCharacterWidth
        #expect(NotchGeometry.fittedStatusText("thinking…", availableWidth: 9 * width) == "thinking…")
        #expect(NotchGeometry.fittedStatusText("listening for what to do next…", availableWidth: 8 * width) == "listeni…")
        #expect(NotchGeometry.fittedStatusText("a b c d", availableWidth: 5 * width) == "a b…")
        #expect(NotchGeometry.fittedStatusText("thinking…", availableWidth: 4 * width) == "thi…")
        #expect(NotchGeometry.fittedStatusText("thinking…", availableWidth: 4 * width - 0.5) == nil)
        #expect(NotchGeometry.fittedStatusText("", availableWidth: 300) == nil)
    }

    @Test func freeWidthsFromTheStatusItems() {
        let free = NotchGeometry.freeWidths(notchRect: MacBookAirNotch.notchRect, statusItemFrames: MacBookAirNotch.statusItemFrames)
        #expect(free.right == 44)
        #expect(free.left == nil)
        #expect(free.nearestRightItem == CGRect(x: 869, y: 924, width: 48, height: 32))
        // A status item left of the notch, or the app's menus, limit the left side.
        let withLeft = NotchGeometry.freeWidths(notchRect: MacBookAirNotch.notchRect, statusItemFrames: [CGRect(x: 540, y: 924, width: 30, height: 32)],
                                                appMenuMaxX: 500)
        #expect(withLeft.left == 76 && withLeft.right == nil)
        #expect(NotchGeometry.freeWidths(notchRect: MacBookAirNotch.notchRect, statusItemFrames: []).right == nil)
    }

    @Test func simulatedStatusItems() {
        let air = NotchScreenMetrics.simulatedStatusItemFrames(from: NotchScreenMetrics.defaultSimulatedStatusItems, screenFrame: MacBookAirNotch.screen, height: 32)
        #expect(air.map(\.minX) == [869, 917, 951])
        #expect(air.map(\.width) == [48, 34, NotchScreenMetrics.simulatedLastStatusItemWidth])
        // On a wider screen they keep their place relative to its centre (where the simulated notch is).
        let wide = NotchScreenMetrics.simulatedStatusItemFrames(from: "869", screenFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440), height: 32)
        #expect(wide.map(\.minX) == [869 + 545])
        #expect(NotchScreenMetrics.simulatedStatusItemFrames(from: "off", screenFrame: MacBookAirNotch.screen, height: 32).isEmpty)
    }

    /// The first status item anywhere from 0 to 200 pt right of the notch (and an app menu 0 to 200 pt left of it):
    /// no collapsed wing, top flare included, ever comes within the gap of it.
    @Test func freeWidthLimitsAreNeverExceeded() {
        let base = NotchGeometry.layout(for: MacBookAirNotch.metrics)
        var checkedCount = 0
        for distance in stride(from: CGFloat(0), through: 200, by: 1) {
            let layout = base.withFreeWidths(left: distance, right: distance)
            for state in MacBookAirNotch.showingStates {
                let plan = NotchGeometry.wingPlan(content: state.content, layout: layout)
                let limit = max(0, distance - NotchGeometry.menuBarItemGap)
                #expect(plan.rightWingWidth + plan.rightFlare <= limit + 0.001, "\(state.name) at \(distance): right \(plan.rightWingWidth)")
                #expect(plan.leftWingWidth + plan.leftFlare <= limit + 0.001, "\(state.name) at \(distance): left \(plan.leftWingWidth)")
                let slots = NotchGeometry.contentSlots(content: state.content, layout: layout, isExpanded: false)
                #expect(!slots.overlapsNotch, "\(state.name) at \(distance)")
                #expect(slots.panelFrame.maxX <= base.notchRect.maxX + limit + 0.001, "\(state.name) at \(distance)")
                if let rightWing = slots.rightWing {
                    // A shown status always keeps at least three characters and its ellipsis.
                    #expect(slots.wingStatusText.count >= NotchGeometry.minimumStatusCharacters, "\(state.name) at \(distance)")
                    #expect(rightWing.width + 0.001 >= NotchGeometry.estimatedStatusWidth(slots.wingStatusText))
                }
                checkedCount += 1
            }
        }
        #expect(checkedCount == 201 * MacBookAirNotch.showingStates.count)
    }

    /// The Air exactly: 44 pt from the notch to its first status item, so at most 38 pt of right wing; "thinking…"
    /// doesn't fit even shortened and is dropped (the spinning logo carries it); resting is the notch itself.
    @Test func theMacBookAirCase() throws {
        let layout = MacBookAirNotch.layout
        #expect(layout.notchRect == MacBookAirNotch.notchRect)
        #expect(layout.freeWidthRightOfNotch == 44)
        let resting = NotchGeometry.contentSlots(content: MacBookAirNotch.content(board: MacBookAirNotch.board(ready: 5)), layout: layout, isExpanded: false)
        #expect(resting.panelFrame == CGRect(x: 646, y: 924, width: 179, height: 32))
        for state in MacBookAirNotch.showingStates {
            let slots = NotchGeometry.contentSlots(content: state.content, layout: layout, isExpanded: false)
            #expect(slots.panelFrame.maxX <= 869 - NotchGeometry.menuBarItemGap, "\(state.name) \(slots.panelFrame)")
            #expect(slots.panelFrame.maxX - layout.notchRect.maxX <= 38, "\(state.name)")
            #expect(slots.rightWing == nil, "\(state.name): no status fits in 38 pt")
            #expect(slots.leftWing != nil, "\(state.name): the logo always shows")
        }
        let urgent = NotchGeometry.contentSlots(content: MacBookAirNotch.content(board: MacBookAirNotch.board(needs: 2, failed: 1, ready: 2)), layout: layout, isExpanded: false)
        #expect(urgent.visibleChipCount == 2 && !urgent.hasOverflowChip)
        #expect(urgent.panelFrame == CGRect(x: 543, y: 924, width: 282, height: 32))
        // With no status items read (nil limit), the status shows in full.
        let unlimited = NotchGeometry.contentSlots(content: MacBookAirNotch.content(.thinking, status: "thinking…"),
                                                   layout: NotchGeometry.layout(for: MacBookAirNotch.metrics), isExpanded: false)
        #expect(unlimited.wingStatusText == "thinking…")
    }

    /// The plain screen keeps today's pill: the wing plan isn't used there.
    @Test func plainScreenIsUntouched() {
        let layout = NotchGeometry.layout(for: NotchGeometryTests.ultrawide)
        let content = MacBookAirNotch.content(board: MacBookAirNotch.board(ready: 5))
        #expect(NotchGeometry.pillSize(content: content, layout: layout, isExpanded: false)
            == NotchGeometry.collapsedSize(layout: layout, isIdle: false, botChipCount: 1))
        #expect(NotchGeometry.panelFrame(content: content, layout: layout, isExpanded: false).midX == layout.notchRect.midX)
    }
}

/// The drawing itself on the Air's geometry, every pixel checked. The pill is rendered offscreen at its panel frame on a
/// dark desktop colour (no menu bar, no notch painted): resting, nothing at all may differ from the background outside
/// the notch; showing, nothing outside the pill's frame, nothing over a status item, and inside the pill every pixel
/// outside the content slots is pure black (#000), with only the shape's antialiased rim allowed to blend black into the
/// background. That is what proves there is no outline of any kind, and no glow or shadow.
@MainActor
struct NotchRestingPixelTests {
    static let background = (red: 31, green: 33, blue: 43)
    static let canvasWidth: CGFloat = 640
    static let scale: CGFloat = 2

    static func render(content: NotchContent, layout: NotchLayout) throws -> (bitmap: NSBitmapImageRep, canvasMinX: CGFloat, slots: NotchContentSlots) {
        let slots = NotchGeometry.contentSlots(content: content, layout: layout, isExpanded: false)
        let canvasMinX = layout.notchRect.midX - canvasWidth / 2
        let backgroundColor = Color(red: Double(background.red) / 255, green: Double(background.green) / 255, blue: Double(background.blue) / 255)
        let view = ZStack(alignment: .topLeading) {
            backgroundColor
            NotchView(content: content, layout: layout, isExpanded: false, actions: .inert, fixedAnimationDate: Date(timeIntervalSinceReferenceDate: 0))
                .frame(width: slots.pillSize.width, height: slots.pillSize.height)
                .offset(x: slots.panelFrame.minX - canvasMinX)
        }
        .frame(width: canvasWidth, height: 48, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
        var image: CGImage?
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: view)
            renderer.scale = scale
            image = renderer.cgImage
        }
        return (NSBitmapImageRep(cgImage: try #require(image)), canvasMinX, slots)
    }

    static func channels(_ bitmap: NSBitmapImageRep, _ pixelX: Int, _ pixelY: Int) -> (red: Int, green: Int, blue: Int) {
        var pixel = [Int](repeating: 0, count: 4)
        bitmap.getPixel(&pixel, atX: pixelX, y: pixelY)
        return (pixel[0], pixel[1], pixel[2])
    }

    static func isBackground(_ color: (red: Int, green: Int, blue: Int)) -> Bool {
        abs(color.red - background.red) <= 1 && abs(color.green - background.green) <= 1 && abs(color.blue - background.blue) <= 1
    }

    @Test func restingDrawsNothingOutsideTheNotch() throws {
        for content in [NotchContent(), MacBookAirNotch.content(board: MacBookAirNotch.board(ready: 5))] {
            let (bitmap, canvasMinX, slots) = try Self.render(content: content, layout: MacBookAirNotch.layout)
            #expect(slots.isResting)
            let notchLocal = MacBookAirNotch.notchRect.offsetBy(dx: -canvasMinX, dy: 0)
            var strayCount = 0
            var blackInsideCount = 0
            for pixelY in 0..<bitmap.pixelsHigh {
                for pixelX in 0..<bitmap.pixelsWide {
                    let point = CGPoint(x: (CGFloat(pixelX) + 0.5) / Self.scale, y: (CGFloat(pixelY) + 0.5) / Self.scale)
                    let color = Self.channels(bitmap, pixelX, pixelY)
                    if CGRect(x: notchLocal.minX, y: 0, width: notchLocal.width, height: notchLocal.height).contains(point) {
                        if color == (0, 0, 0) { blackInsideCount += 1 }
                    } else if !Self.isBackground(color) {
                        strayCount += 1
                    }
                }
            }
            #expect(strayCount == 0, "\(strayCount) pixels drawn outside the notch while resting")
            // And the notch itself is the black pill (most of it; the rounded corners blend).
            #expect(blackInsideCount > Int(notchLocal.width * notchLocal.height * Self.scale * Self.scale * 0.95))
        }
    }

    @Test func showingStaysInsideItsWingsBlackAndOffTheStatusItems() throws {
        let layouts: [(String, NotchLayout)] = [("air", MacBookAirNotch.layout), ("roomy", NotchSlotTests.layout(width: 200, height: 37))]
        for (layoutName, layout) in layouts {
            for state in MacBookAirNotch.showingStates {
                let (bitmap, canvasMinX, slots) = try Self.render(content: state.content, layout: layout)
                #expect(!slots.isResting)
                let label = "\(layoutName) \(state.name)"
                // Canvas points: x from the canvas's left edge, y down from the screen's top edge.
                let pill = CGRect(x: slots.panelFrame.minX - canvasMinX, y: 0, width: slots.panelFrame.width, height: slots.panelFrame.height)
                let pillLocalSlots = slots.namedSlots.map { $0.rect.offsetBy(dx: pill.minX, dy: 0) }
                let statusItems = layoutName == "air" ? MacBookAirNotch.statusItemFrames.map { CGRect(x: $0.minX - canvasMinX, y: 0, width: $0.width, height: $0.height) } : []
                // The rim where the shape's edge is antialiased: the body's sides and bottom, the bottom corners, the flares.
                let bodyMinX = pill.minX + slots.leftFlare, bodyMaxX = pill.maxX - slots.rightFlare
                let corner = NotchGeometry.hardwareNotchCornerRadius
                func isRim(_ point: CGPoint) -> Bool {
                    if point.x < bodyMinX + 1 || point.x > bodyMaxX - 1 || point.y > pill.maxY - 1 { return true }
                    if point.y > pill.maxY - corner - 1 && (point.x < bodyMinX + corner + 1 || point.x > bodyMaxX - corner - 1) { return true }
                    return point.y < NotchGeometry.topFlareRadius + 1 && (point.x < bodyMinX + 1 || point.x > bodyMaxX - 1)
                }
                var outsideCount = 0, overStatusItemCount = 0, notBlackCount = 0, brighterRimCount = 0
                var firstNotBlack: CGPoint?
                for pixelY in 0..<bitmap.pixelsHigh {
                    for pixelX in 0..<bitmap.pixelsWide {
                        let point = CGPoint(x: (CGFloat(pixelX) + 0.5) / Self.scale, y: (CGFloat(pixelY) + 0.5) / Self.scale)
                        let color = Self.channels(bitmap, pixelX, pixelY)
                        let isBackground = Self.isBackground(color)
                        if !pill.contains(point) {
                            if !isBackground { outsideCount += 1 }
                            continue
                        }
                        if statusItems.contains(where: { $0.contains(point) }), !isBackground { overStatusItemCount += 1 }
                        if pillLocalSlots.contains(where: { $0.contains(point) }) { continue }
                        if isRim(point) {
                            // Black blended into the background only: never brighter than the background in any channel.
                            if color.red > Self.background.red + 1 || color.green > Self.background.green + 1 || color.blue > Self.background.blue + 1 {
                                brighterRimCount += 1
                            }
                        } else if color != (0, 0, 0) {
                            notBlackCount += 1
                            if firstNotBlack == nil { firstNotBlack = point }
                        }
                    }
                }
                #expect(outsideCount == 0, "\(label): \(outsideCount) pixels outside the wings and notch")
                #expect(overStatusItemCount == 0, "\(label): \(overStatusItemCount) pixels over a status item")
                #expect(notBlackCount == 0, "\(label): \(notBlackCount) pixels not pure black outside the slots, first at \(String(describing: firstNotBlack))")
                #expect(brighterRimCount == 0, "\(label): \(brighterRimCount) rim pixels brighter than the background (an outline or glow)")
            }
        }
    }
}

/// The proof pictures for the Air (the AFTER set; the BEFORE set comes from the shipped code): the render with the black
/// notch painted on top, and the x-ray (notch see-through red, the clearance dashed yellow, the panel frame dashed cyan),
/// dark and light, with the Air's status items on the menu bar. Written to NOTCH_PROOF_DIR when set, else
/// ~/Library/Logs/Clicky/renders/notch-sim/.
@MainActor
struct NotchAirProofPictureTests {
    static var outputDirectory: URL {
        if let directory = ProcessInfo.processInfo.environment["NOTCH_PROOF_DIR"], !directory.isEmpty { return URL(fileURLWithPath: directory) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Clicky/renders/notch-sim", isDirectory: true)
    }

    @Test func writesTheAirPictures() throws {
        try FileManager.default.createDirectory(at: Self.outputDirectory, withIntermediateDirectories: true)
        let air = MacBookAirNotch.self
        let states: [(name: String, content: NotchContent, isExpanded: Bool)] = [
            ("resting-5ready", air.content(board: air.board(ready: 5)), false),
            ("thinking", air.content(.thinking, status: "thinking…", board: air.board(ready: 5)), false),
            ("listening-long", air.content(.listening, status: "listening for what to do next…", board: air.board(ready: 5)), false),
            ("2needs-1failed", air.content(board: air.board(needs: 2, failed: 1, ready: 2)), false),
            ("needs-thinking", air.content(.thinking, status: "thinking…", board: air.board(needs: 1, ready: 4)), false),
            ("expanded-2bots", NotchSimulationRender.sampleContent(isBusy: false, botCount: 2), true),
            ("expanded-6bots", NotchSimulationRender.sampleContent(isBusy: false, botCount: 6), true)
        ]
        // Also a roomy MacBook (no status item near the notch), where the status shows in its right wing.
        let roomy = NotchSlotTests.layout(width: 200, height: 37)
        for (layoutName, layout, statusItems) in [("air", air.layout, air.statusItemFrames), ("roomy", roomy, [CGRect]())] {
            for state in states where layoutName == "air" || !state.isExpanded {
                for isDark in [true, false] {
                    for isXRay in [false, true] {
                        let data = try #require(NotchSimulationRender.pngData(content: state.content, layout: layout, isExpanded: state.isExpanded,
                                                                              isXRay: isXRay, statusItemFrames: statusItems, isDark: isDark))
                        try data.write(to: Self.outputDirectory.appendingPathComponent("after-\(layoutName)-\(state.name)-\(isDark ? "dark" : "light")\(isXRay ? "-xray" : "").png"))
                    }
                }
            }
        }
    }
}
