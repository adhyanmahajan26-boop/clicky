import CoreGraphics
import Foundation
import Testing
@testable import ClickyCore

/// 18 Dec: Vello's on-screen highlight (`vello_highlight`, the `outline` step, [MARK:glow:…]): a glowing box, ring or
/// arrow held a few seconds so people watching see what "this button" means. The pure parts: requests, timing, which
/// display, and every coordinate conversion.
struct ScreenHighlightTests {
    // Three displays, CG global points (top-left of the main display, y down):
    //   main    1512×982 Retina laptop at the origin
    //   left    2560×1440 external, left of main, its top 300 pt above main's top
    //   above   1920×1080 external sitting above main
    static let flipH: CGFloat = 982
    static func display(_ id: CGDirectDisplayID, _ name: String, _ boundsCG: CGRect, menuBar: CGFloat = 0) -> DisplayInfo {
        DisplayInfo(displayID: id, localizedName: name, boundsCG: boundsCG,
                    visibleCG: CGRect(x: boundsCG.minX, y: boundsCG.minY + menuBar, width: boundsCG.width, height: boundsCG.height - menuBar),
                    frameAppKit: ScreenTopology.appKit(fromCG: boundsCG, flipH: flipH), isMain: id == 1)
    }
    static let main = display(1, "Built-in Retina Display", CGRect(x: 0, y: 0, width: 1512, height: 982), menuBar: 37)
    static let left = display(2, "DELL U2723QE", CGRect(x: -2560, y: -300, width: 2560, height: 1440))
    static let above = display(3, "LG HDR", CGRect(x: 0, y: -1080, width: 1920, height: 1080))
    static let displays = [main, left, above]

    static func json(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    static func spec(_ text: String) -> ScreenHighlightSpec? {
        if case .success(let spec) = ScreenHighlightRequest.parse(json(text)) { return spec }
        return nil
    }

    static func problem(_ text: String) -> String? {
        if case .failure(let error) = ScreenHighlightRequest.parse(json(text)) { return error.message }
        return nil
    }

    static func close(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.01) -> Bool { abs(a - b) <= tolerance }
    static func close(_ a: CGRect, _ b: CGRect, _ tolerance: CGFloat = 0.01) -> Bool {
        close(a.minX, b.minX, tolerance) && close(a.minY, b.minY, tolerance) && close(a.width, b.width, tolerance) && close(a.height, b.height, tolerance)
    }

    // MARK: How long it stays

    @Test func durationDefaultsToFourSecondsAndIsHeldBetweenOneAndFifteen() {
        #expect(ScreenHighlightTiming.clampedSeconds(nil) == 4)
        #expect(ScreenHighlightTiming.clampedSeconds(0) == 4)
        #expect(ScreenHighlightTiming.clampedSeconds(-3) == 4)
        #expect(ScreenHighlightTiming.clampedSeconds(.nan) == 4)
        #expect(ScreenHighlightTiming.clampedSeconds(.infinity) == 4)
        #expect(ScreenHighlightTiming.clampedSeconds(0.2) == 1)
        #expect(ScreenHighlightTiming.clampedSeconds(30) == 15)
        #expect(ScreenHighlightTiming.clampedSeconds(7.5) == 7.5)
        #expect(Self.spec(#"{"point":{"x":1,"y":2},"seconds":60}"#)?.seconds == 15)
        #expect(Self.spec(#"{"point":{"x":1,"y":2},"seconds":"6"}"#)?.seconds == 6)
        #expect(Self.spec(#"{"point":{"x":1,"y":2}}"#)?.seconds == 4)
    }

    @Test func itFadesInHoldsAndFadesOutInsideItsSeconds() {
        let timing = ScreenHighlightTiming.self
        #expect(timing.opacity(elapsed: 0, seconds: 4) == 0)
        #expect(Self.close(timing.opacity(elapsed: 0.125, seconds: 4), 0.5))
        #expect(timing.opacity(elapsed: 0.25, seconds: 4) == 1)
        #expect(timing.opacity(elapsed: 2, seconds: 4) == 1)
        #expect(timing.fadeOutStart(seconds: 4) == 3.4)
        #expect(timing.opacity(elapsed: 3.4, seconds: 4) == 1)
        #expect(Self.close(timing.opacity(elapsed: 3.7, seconds: 4), 0.5))
        #expect(timing.opacity(elapsed: 4, seconds: 4) == 0)
        #expect(timing.opacity(elapsed: 9, seconds: 4) == 0)
        // The shortest highlight still fades in and out, and is fully up in between.
        #expect(Self.close(timing.fadeOutStart(seconds: 1), 0.4))
        #expect(timing.opacity(elapsed: 0.3, seconds: 1) == 1)
        #expect(Self.close(timing.opacity(elapsed: 0.7, seconds: 1), 0.5))
        // Seconds past the cap end at the cap.
        #expect(timing.opacity(elapsed: 14.9, seconds: 40) > 0)
        #expect(timing.opacity(elapsed: 15, seconds: 40) == 0)
    }

    @Test func thePulseBreathesBetweenRestAndItsPeak() {
        let timing = ScreenHighlightTiming.self
        #expect(timing.pulse(elapsed: 0) == 1)
        #expect(Self.close(timing.pulse(elapsed: timing.pulsePeriodSeconds / 2), timing.pulseScale, 0.0001))
        #expect(Self.close(timing.pulse(elapsed: timing.pulsePeriodSeconds), 1, 0.0001))
        for step in 0...40 {
            let value = timing.pulse(elapsed: Double(step) * 0.1)
            #expect(value >= 1 && value <= timing.pulseScale + 0.0001)
        }
    }

    // MARK: What a request asks for

    @Test func aRectAPointOrAnElementIsTheTarget() {
        #expect(Self.spec(#"{"rect":{"x":10,"y":20,"width":30,"height":40}}"#)?.target == .rect(CGRect(x: 10, y: 20, width: 30, height: 40), space: .screen, screen: 1))
        #expect(Self.spec(#"{"rect":[10,20,30,40],"space":"screenshot","screen":2}"#)?.target == .rect(CGRect(x: 10, y: 20, width: 30, height: 40), space: .screenshot, screen: 2))
        #expect(Self.spec(#"{"point":{"x":5,"y":6}}"#)?.target == .point(CGPoint(x: 5, y: 6), space: .screen, screen: 1))
        #expect(Self.spec(#"{"point":[5,6],"screen":"screen3","space":"pixels"}"#)?.target == .point(CGPoint(x: 5, y: 6), space: .screenshot, screen: 3))
        #expect(Self.spec(#"{"element":12}"#)?.target == .element(12))
        #expect(Self.spec(##"{"element":"#12"}"##)?.target == .element(12))
        #expect(Self.spec(#"{"element":" 7 "}"#)?.target == .element(7))
        #expect(Self.spec(#"{"element":1}"#)?.target == .element(1))
        #expect(Self.spec(#"{"element":"Equals"}"#)?.target == .text("Equals"))
        #expect(Self.spec(#"{"element":"\u201cAdd to cart\u201d"}"#)?.target == .text("Add to cart"))
        #expect(Self.spec(#"{"text":"Share"}"#)?.target == .text("Share"))
        // A rect wins over a point, a point over an element.
        #expect(Self.spec(#"{"rect":[1,2,3,4],"point":[9,9],"element":3}"#)?.target == .rect(CGRect(x: 1, y: 2, width: 3, height: 4), space: .screen, screen: 1))
    }

    @Test func badRequestsSayWhatIsWrong() {
        #expect(Self.problem("{}")?.contains("give a rect, a point, or an element") == true)
        #expect(Self.problem(#"{"rect":{"x":1,"y":2,"width":0,"height":5}}"#)?.contains("rect needs") == true)
        #expect(Self.problem(#"{"rect":[1,2,3]}"#)?.contains("rect needs") == true)
        #expect(Self.problem(#"{"point":{"x":1}}"#)?.contains("point needs") == true)
        #expect(Self.problem(#"{"element":true}"#) != nil)
        #expect(Self.problem(#"{"element":"   "}"#) != nil)
        #expect(Self.problem(#"{"element":2.5}"#) != nil)
        #expect(Self.problem(#"{"point":[1,2],"style":"sparkles"}"#)?.contains("box, ring or marker") == true)
        #expect(Self.problem(#"{"point":[1,2],"space":"inches"}"#) != nil)
        #expect(Self.problem(#"{"point":[1,2],"screen":40}"#) != nil)
    }

    @Test func styleDefaultsToABoxAndARingForAPoint() {
        #expect(Self.spec(#"{"rect":[1,2,3,4]}"#)?.style == .box)
        #expect(Self.spec(#"{"element":"Save"}"#)?.style == .box)
        #expect(Self.spec(#"{"point":[1,2]}"#)?.style == .ring)
        #expect(Self.spec(#"{"point":[1,2],"style":"arrow"}"#)?.style == .marker)
        #expect(Self.spec(#"{"element":4,"style":"Circle"}"#)?.style == .ring)
        #expect(Self.spec(#"{"element":4,"style":"marker"}"#)?.style == .marker)
    }

    @Test func labelsAreOneShortLine() {
        #expect(Self.spec(#"{"point":[1,2],"label":"  Click\n this   first "}"#)?.label == "Click this first")
        #expect(Self.spec(#"{"point":[1,2],"label":"   "}"#)?.label == nil)
        let long = Self.spec(#"{"point":[1,2],"label":"The button that saves everything you've typed into the form so far"}"#)?.label
        #expect(long?.count == ScreenHighlightRequest.maximumLabelCharacters)
        #expect(long?.hasSuffix("…") == true)
    }

    // MARK: Coordinates

    @Test func screenPointsPassStraightThrough() {
        let rect = CGRect(x: -2000, y: 100, width: 80, height: 30)
        #expect(ScreenHighlightGeometry.targetRectCG(.rect(rect, space: .screen, screen: 1), framesByScreenNumber: [:]) == rect)
        #expect(ScreenHighlightGeometry.targetRectCG(.point(CGPoint(x: 5, y: -500), space: .screen, screen: 1), framesByScreenNumber: [:]) == CGRect(x: 5, y: -500, width: 0, height: 0))
        #expect(ScreenHighlightGeometry.targetRectCG(.element(3), framesByScreenNumber: [:]) == nil)
    }

    @Test func screenshotPixelsBecomePointsOnTheirOwnRetinaScreen() {
        // The laptop: 1512×982 pt captured at 2× (3024×1964 px) and sent to the model at half the points (756×491).
        let laptop = CaptureFrame(display: Self.main, screenNumber: 1, native: PixelSize(width: 3024, height: 1964), model: PixelSize(width: 756, height: 491))
        // The external on the left, negative x: seen at 1280×720.
        let external = CaptureFrame(display: Self.left, screenNumber: 2, native: PixelSize(width: 2560, height: 1440), model: PixelSize(width: 1280, height: 720))
        let frames = [1: laptop, 2: external]
        let onLaptop = ScreenHighlightGeometry.targetRectCG(.rect(CGRect(x: 100, y: 50, width: 20, height: 10), space: .screenshot, screen: 1), framesByScreenNumber: frames)
        #expect(onLaptop.map { Self.close($0, CGRect(x: 200, y: 100, width: 40, height: 20)) } == true)
        let onExternal = ScreenHighlightGeometry.targetRectCG(.rect(CGRect(x: 640, y: 360, width: 100, height: 50), space: .screenshot, screen: 2), framesByScreenNumber: frames)
        #expect(onExternal.map { Self.close($0, CGRect(x: -1280, y: 420, width: 200, height: 100)) } == true)
        // A pixel names its centre: pixel (639, 359) of screen 2 is the point (-1281, 419).
        let point = ScreenHighlightGeometry.targetRectCG(.point(CGPoint(x: 639, y: 359), space: .screenshot, screen: 2), framesByScreenNumber: frames)
        #expect(point.map { Self.close($0.origin.x, -1281) && Self.close($0.origin.y, 419) && $0.size == .zero } == true)
        // A screen that wasn't in the look has no frame.
        #expect(ScreenHighlightGeometry.targetRectCG(.point(CGPoint(x: 1, y: 1), space: .screenshot, screen: 3), framesByScreenNumber: frames) == nil)
    }

    @Test func theWindowFrameFlipsIntoAppKitOnEveryDisplay() {
        // A box on the display above main: CG y is negative there, AppKit y is above the main display's height.
        let layout = ScreenHighlightGeometry.layout(targetCG: CGRect(x: 400, y: -600, width: 100, height: 40), style: .box, display: Self.above)
        let frame = ScreenHighlightGeometry.windowFrameAppKit(layout, flipH: Self.flipH)
        #expect(frame.minX == layout.windowCG.minX)
        #expect(frame.minY == Self.flipH - layout.windowCG.maxY)
        #expect(frame.size == layout.windowCG.size)
        #expect(frame.minY > Self.flipH)
        // Back again gives the same CG rect: the flip is its own inverse.
        #expect(ScreenTopology.cg(fromAppKit: frame, flipH: Self.flipH) == layout.windowCG)
        // The left display sits partly above main's top: its window is still inside it in AppKit too.
        let leftLayout = ScreenHighlightGeometry.layout(targetCG: CGRect(x: -2500, y: -280, width: 60, height: 60), style: .box, display: Self.left)
        let leftFrame = ScreenHighlightGeometry.windowFrameAppKit(leftLayout, flipH: Self.flipH)
        #expect(Self.left.frameAppKit.contains(leftFrame))
    }

    @Test func localCoordinatesAreMeasuredFromTheWindowsTopLeft() {
        let layout = ScreenHighlightGeometry.layout(targetCG: CGRect(x: 300, y: 200, width: 120, height: 32), style: .box, display: Self.main)
        let localOutline = ScreenHighlightGeometry.local(layout.outlineCG, in: layout)
        #expect(localOutline.minX == layout.outlineCG.minX - layout.windowCG.minX)
        #expect(localOutline.minY == layout.outlineCG.minY - layout.windowCG.minY)
        #expect(localOutline.size == layout.outlineCG.size)
        #expect(CGRect(origin: .zero, size: layout.windowCG.size).contains(localOutline))
    }

    /// Seen live on 18 Dec: a window's root layer is y up whatever it's told, so a label laid out below its box drew above
    /// it and the box slid down by the label's height. The layer space flips CG's y explicitly.
    @Test func layerSpaceIsYUpInsideTheWindow() {
        let layout = ScreenHighlightGeometry.layout(targetCG: CGRect(x: 800, y: 500, width: 420, height: 160), style: .box, display: Self.main,
                                                    labelSize: CGSize(width: 200, height: 26))
        guard let labelCG = layout.labelCG else { Issue.record("no label"); return }
        #expect(layout.labelSide == .below)
        let box = ScreenHighlightGeometry.layerRect(layout.outlineCG, in: layout)
        let label = ScreenHighlightGeometry.layerRect(labelCG, in: layout)
        // Below on screen = lower y in the layer.
        #expect(label.maxY <= box.minY)
        // The box's top edge is the glow margin from the window's top.
        #expect(box.maxY == layout.windowCG.height - ScreenHighlightGeometry.glowMargin)
        #expect(box.minX == ScreenHighlightGeometry.glowMargin)
        let window = CGRect(origin: .zero, size: layout.windowCG.size)
        #expect(window.contains(box), "\(box) not in \(window)")
        #expect(window.contains(label), "\(label) not in \(window) (outline \(layout.outlineCG), label \(labelCG), window \(layout.windowCG))")
        // A point: the window's top-left corner in CG is (0, height) in the layer.
        #expect(ScreenHighlightGeometry.layerPoint(CGPoint(x: layout.windowCG.minX, y: layout.windowCG.minY), in: layout) == CGPoint(x: 0, y: layout.windowCG.height))
    }

    // MARK: Which display

    @Test func theDisplayHoldingMostOfTheTargetGetsIt() {
        let displays = Self.displays
        #expect(ScreenHighlightGeometry.display(for: CGRect(x: 100, y: 100, width: 50, height: 50), in: displays)?.displayID == 1)
        #expect(ScreenHighlightGeometry.display(for: CGRect(x: -1000, y: 500, width: 50, height: 50), in: displays)?.displayID == 2)
        #expect(ScreenHighlightGeometry.display(for: CGRect(x: 100, y: -500, width: 50, height: 50), in: displays)?.displayID == 3)
        // Straddling the left/main edge, mostly on main.
        #expect(ScreenHighlightGeometry.display(for: CGRect(x: -20, y: 400, width: 100, height: 20), in: displays)?.displayID == 1)
        // A point goes to the display containing it.
        #expect(ScreenHighlightGeometry.display(for: CGRect(x: -1, y: 10, width: 0, height: 0), in: displays)?.displayID == 2)
        // Off every display: the nearest one.
        #expect(ScreenHighlightGeometry.display(for: CGRect(x: 1600, y: 500, width: 10, height: 10), in: displays)?.displayID == 1)
        #expect(ScreenHighlightGeometry.display(for: CGRect(x: 1, y: 1, width: 1, height: 1), in: []) == nil)
    }

    @Test func aTargetOffEveryScreenIsRefused() {
        let displays = Self.displays
        // An auto-hidden Dock's icon: below main's bottom edge (982), only a sliver on screen.
        #expect(ScreenHighlightGeometry.visibleFraction(of: CGRect(x: 700, y: 975, width: 53, height: 65), on: displays) < ScreenHighlightGeometry.minimumVisibleFraction)
        #expect(ScreenHighlightGeometry.visibleFraction(of: CGRect(x: 700, y: 2000, width: 50, height: 50), on: displays) == 0)
        #expect(ScreenHighlightGeometry.visibleFraction(of: CGRect(x: 100, y: 100, width: 50, height: 50), on: displays) == 1)
        // Across two displays it's all on screen.
        #expect(ScreenHighlightGeometry.visibleFraction(of: CGRect(x: -50, y: 100, width: 100, height: 50), on: displays) == 1)
        #expect(ScreenHighlightGeometry.visibleFraction(of: CGRect(x: 10, y: 10, width: 0, height: 0), on: displays) == 1)
        #expect(ScreenHighlightGeometry.visibleFraction(of: CGRect(x: 5000, y: 10, width: 0, height: 0), on: displays) == 0)
    }

    // MARK: Where it goes

    @Test func aBoxIsPaddedAndItsWindowLeavesRoomForTheGlow() {
        let target = CGRect(x: 300, y: 200, width: 120, height: 32)
        let layout = ScreenHighlightGeometry.layout(targetCG: target, style: .box, display: Self.main)
        #expect(layout.outlineCG == target.insetBy(dx: -6, dy: -6))
        #expect(layout.windowCG == layout.outlineCG.insetBy(dx: -30, dy: -30))
        #expect(layout.displayID == 1)
        #expect(layout.labelCG == nil)
    }

    @Test func aTinyTargetStillGetsAVisibleBox() {
        let layout = ScreenHighlightGeometry.layout(targetCG: CGRect(x: 500, y: 500, width: 4, height: 4), style: .box, display: Self.main)
        #expect(layout.outlineCG.width >= ScreenHighlightGeometry.minimumBoxSide)
        #expect(layout.outlineCG.height >= ScreenHighlightGeometry.minimumBoxSide)
        #expect(Self.close(layout.outlineCG.midX, 502) && Self.close(layout.outlineCG.midY, 502))
    }

    @Test func aPointGetsARingCentredOnIt() {
        let layout = ScreenHighlightGeometry.layout(targetCG: CGRect(x: 700, y: 400, width: 0, height: 0), style: .ring, display: Self.main)
        #expect(layout.outlineCG.width == ScreenHighlightGeometry.minimumRingDiameter)
        #expect(layout.outlineCG.width == layout.outlineCG.height)
        #expect(layout.outlineCG.midX == 700 && layout.outlineCG.midY == 400)
        #expect(layout.cornerRadius == layout.outlineCG.width / 2)
        // On a menu bar item it slides down so the whole circle is on screen (seen live on 18 Dec, cut off at the top).
        let menu = ScreenHighlightGeometry.layout(targetCG: CGRect(x: 320, y: 0, width: 48, height: 29), style: .ring, display: Self.main)
        #expect(menu.outlineCG.minY >= Self.main.boundsCG.minY)
        #expect(menu.outlineCG.midX == 344)
        #expect(menu.windowCG.contains(menu.outlineCG))
        // A ring round a wide button holds the whole button.
        let wide = ScreenHighlightGeometry.layout(targetCG: CGRect(x: 600, y: 400, width: 200, height: 40), style: .ring, display: Self.main)
        #expect(wide.outlineCG.width > 200)
    }

    @Test func theWindowNeverSpillsOntoAnotherDisplay() {
        // A button in main's top-left corner: the glow margin would reach onto the left and above displays.
        let layout = ScreenHighlightGeometry.layout(targetCG: CGRect(x: 0, y: 0, width: 40, height: 20), style: .box, display: Self.main)
        #expect(Self.main.boundsCG.contains(layout.windowCG))
        // A target crossing onto the left display is cut to main's part.
        let crossing = ScreenHighlightGeometry.layout(targetCG: CGRect(x: -50, y: 300, width: 150, height: 30), style: .box, display: Self.main)
        #expect(crossing.outlineCG.minX >= 0)
        // A box at the right edge keeps its whole stroke on the screen.
        let rightEdge = ScreenHighlightGeometry.layout(targetCG: CGRect(x: 1400, y: 500, width: 112, height: 30), style: .box, display: Self.main)
        #expect(rightEdge.outlineCG.maxX <= Self.main.boundsCG.maxX - ScreenHighlightLook.haloWidth / 2)
        #expect(rightEdge.windowCG.contains(rightEdge.outlineCG))
        #expect(Self.main.boundsCG.contains(crossing.windowCG))
    }

    @Test func theLabelSitsBelowUnlessThereIsNoRoom() {
        let size = CGSize(width: 90, height: 26)
        let middle = ScreenHighlightGeometry.layout(targetCG: CGRect(x: 600, y: 400, width: 80, height: 30), style: .box, display: Self.main, labelSize: size)
        #expect(middle.labelSide == .below)
        #expect(middle.labelCG.map { $0.minY >= middle.outlineCG.maxY } == true)
        #expect(middle.labelCG.map { Self.close($0.midX, middle.outlineCG.midX) } == true)
        #expect(middle.labelCG.map { middle.windowCG.contains($0) } == true)
        // At the bottom of the screen it goes above.
        let bottom = ScreenHighlightGeometry.layout(targetCG: CGRect(x: 600, y: 950, width: 80, height: 24), style: .box, display: Self.main, labelSize: size)
        #expect(bottom.labelSide == .above)
        #expect(bottom.labelCG.map { $0.maxY <= bottom.outlineCG.minY } == true)
        // Near the right edge it's pulled back on screen.
        let edge = ScreenHighlightGeometry.layout(targetCG: CGRect(x: 1490, y: 400, width: 20, height: 20), style: .box, display: Self.main, labelSize: size)
        #expect(edge.labelCG.map { $0.maxX <= Self.main.boundsCG.maxX } == true)
        // A target that fills the screen keeps its label inside.
        let full = ScreenHighlightGeometry.layout(targetCG: Self.main.boundsCG, style: .box, display: Self.main, labelSize: size)
        #expect(full.labelSide == .inside)
        #expect(full.labelCG.map { Self.main.boundsCG.contains($0) } == true)
    }

    @Test func theMarkerArrowComesFromWhereThereIsRoom() {
        let middle = ScreenHighlightGeometry.layout(targetCG: CGRect(x: 700, y: 500, width: 0, height: 0), style: .marker, display: Self.main)
        guard let tail = middle.arrowTailCG, let tip = middle.arrowTipCG else { Issue.record("no arrow"); return }
        // From the upper left, pointing down-right at the target, tip on the ring.
        #expect(tail.x < tip.x && tail.y < tip.y)
        #expect(Self.close(hypot(tip.x - 700, tip.y - 500), middle.outlineCG.width / 2, 0.5))
        #expect(Self.close(hypot(tip.x - tail.x, tip.y - tail.y), ScreenHighlightGeometry.arrowLength, 0.5))
        #expect(middle.windowCG.contains(tail))
        // In main's top-left corner it comes from the lower right instead, and stays on main.
        let corner = ScreenHighlightGeometry.layout(targetCG: CGRect(x: 20, y: 50, width: 0, height: 0), style: .marker, display: Self.main)
        guard let cornerTail = corner.arrowTailCG else { Issue.record("no arrow"); return }
        #expect(cornerTail.x > 20 && cornerTail.y > 50)
        #expect(Self.main.boundsCG.contains(corner.windowCG))
    }

    // MARK: The other ways in

    @Test func anOutlineStepParsesInAnActionsBlock() throws {
        let block = #"{"goal":"show the share button","steps":[{"do":"outline","id":12,"label":"Share","seconds":5},{"do":"outline","text":"Equals","style":"ring"},{"do":"outline","x":400,"y":120,"screen":2},{"do":"box","x":10,"y":20,"width":30,"height":40}]}"#
        guard case .success(let plan) = ActionDSL.parse(block) else { Issue.record("didn't parse"); return }
        #expect(plan.steps.count == 4)
        #expect(plan.steps[0] == .outline(ScreenHighlightSpec(target: .element(12), label: "Share", seconds: 5)))
        #expect(plan.steps[1] == .outline(ScreenHighlightSpec(target: .text("Equals"), style: .ring)))
        #expect(plan.steps[2] == .outline(ScreenHighlightSpec(target: .point(CGPoint(x: 400, y: 120), space: .screenshot, screen: 2))))
        #expect(plan.steps[3] == .outline(ScreenHighlightSpec(target: .rect(CGRect(x: 10, y: 20, width: 30, height: 40), space: .screenshot, screen: 1))))
        #expect(plan.steps[0].verb == "outline")
        #expect(plan.steps[0].referencedElementIDs == [12])
        #expect(plan.steps[1].referencedElementIDs.isEmpty)
        #expect(!plan.steps[0].changesScreen)
        #expect(plan.steps[0].shortDescription == "outline #12 (\u{201C}Share\u{201D})")
        #expect(ActionTaskLoop.repeatKey(for: plan.steps[0]) == nil)
        let decision = ActionTierClassifier.classify(plan.steps[0], target: nil, context: ActionTurnContext(ownerTranscript: "show me the share button"))
        #expect(decision.tier == .free)
        // Drawing over a protected or unknown target is still only drawing.
        #expect(ActionTierClassifier.classify(plan.steps[3], target: nil, context: ActionTurnContext(ownerTranscript: "show me")).tier == .free)
    }

    @Test func anOutlineWithNoTargetIsRejectedWithAReason() {
        guard case .success(let plan) = ActionDSL.parse(#"{"goal":"g","steps":[{"do":"outline"},{"do":"wait","seconds":1}]}"#) else { Issue.record("didn't parse"); return }
        #expect(plan.steps == [.wait(seconds: 1)])
        #expect(plan.rejectedSteps.first?.reason.hasPrefix("outline:") == true)
    }

    @Test func aGlowMarkIsAHighlightNotAMark() {
        let tag = MarkTagParser.parse("[MARK:glow:#57:Share|this one]")
        #expect(tag?.glows == true)
        #expect(tag?.style == .box)
        #expect(tag?.target == .element(id: 57, hint: nil))
        #expect(tag?.name == "Share")
        #expect(tag?.note == "this one")
        #expect(MarkTagParser.parse("[MARK:Glow:\"Equals\":screen2]")?.glows == true)
        #expect(MarkTagParser.parse("[MARK:glow:\"Equals\":screen2]")?.screenNumber == 2)
        #expect(MarkTagParser.parse("[MARK:box:#57:Share]")?.glows == false)
        #expect(MarkTagParser.parse("[POINT:#57:Share]")?.glows == false)
        // Never spoken.
        let extraction = MarkTagParser.extractAll("press this one [MARK:glow:#57:Share] and you're done")
        #expect(extraction.tags.count == 1)
        #expect(!extraction.speechText.contains("MARK"))
    }

    @Test func vellosInstructionsTellItToHighlightWhatItMeans() {
        let call = CallHands.howTo(owner: "Addy", leavesSafariAlone: false)
        #expect(call.contains("outline {id"))
        #expect(call.contains("\"this button\""))
        let guide = HarnessGuide.markdown(owner: "Addy")
        #expect(guide.contains("vello_highlight"))
        #expect(guide.contains("vello_clear_highlights"))
        #expect(!guide.contains("  "))
        #expect(BotProtocol.highlightHowTo(owner: "Addy").contains("nothing is clicked"))
        #expect(SystemPromptBuilder.mainSystemPrompt().contains("glow is a bright pulsing box"))
    }

    @Test func vellosBotIsRemindedOnlyWhenTheWordsAreAboutTheScreen() {
        #expect(ScreenHighlightWords.mentionsTheScreen("Where's the export button?"))
        #expect(ScreenHighlightWords.mentionsTheScreen("show me how to do this in Figma"))
        #expect(ScreenHighlightWords.mentionsTheScreen("Walk us through the dashboard"))
        #expect(!ScreenHighlightWords.mentionsTheScreen("What did the accountant say yesterday?"))
        #expect(!ScreenHighlightWords.mentionsTheScreen("Write a haiku about rain"))
    }

    @Test func theStrokeIsTheOwnersAccentAsItLooksOnBlack() {
        #expect(ScreenHighlightLook.strokeHex(accentID: TheoPalette.defaultAccentID) == 0xF2F0EC)
        #expect(ScreenHighlightLook.strokeHex(accentID: "ember") == 0xFF7A45)
        #expect(ScreenHighlightLook.strokeHex(accentID: "no such swatch") == 0xF2F0EC)
    }
}
