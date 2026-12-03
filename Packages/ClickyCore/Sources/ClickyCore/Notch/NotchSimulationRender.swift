//
//  NotchSimulationRender.swift
//  ClickyCore
//
//  Proof pictures for the pill on a camera notch, made on a Mac without one.
//  The pill's own view is rendered offscreen (ImageRenderer: no window, no
//  screen capture) on a menu bar strip, and a black notch, with ~9 pt bottom
//  corners, is painted over it exactly where the hardware notch would sit.
//  Whatever the black shape covers is what a notched Mac hides; a small grey
//  camera dot marks it, so the notch reads apart from the drop. The x-ray
//  variant paints the notch see-through red instead, with the clearance the
//  layout keeps around it outlined, so content under it is visible.
//  Used by the test-profile `uiPixel notchSim` command and the render tests.
//

#if canImport(AppKit)
import AppKit
import SwiftUI

@MainActor
public enum NotchSimulationRender {
    /// The bottom corners of the drawn notch (the hardware's are about this round).
    public static let notchBottomCornerRadius: CGFloat = NotchGeometry.hardwareNotchCornerRadius
    /// The grey camera dot painted in the middle of the notch (not in the x-ray).
    public static let cameraDotDiameter: CGFloat = 6

    /// Bot names for sample boards.
    private static let sampleBotNames = ["Researcher", "Builder", "Ledger", "Scout", "Editor", "Planner", "Writer", "Tester", "Mailer", "Analyst"]
    /// Lanes handed out in turn, so 2 bots make 2 chips and 4 or more make all four.
    private static let sampleLanes: [NotchBotLane] = [.needsYou, .failed, .working, .ready]

    /// Sample content: `isBusy` is the companion thinking with a status; `botCount` bots spread over the lanes.
    public static func sampleContent(isBusy: Bool, botCount: Int) -> NotchContent {
        var content = isBusy ? NotchContent(phase: .thinking, statusText: "thinking…") : NotchContent()
        guard botCount > 0 else { return content }
        let lines = (0..<botCount).map { botIndex -> NotchBotLine in
            let lane = sampleLanes[botIndex % sampleLanes.count]
            let name = sampleBotNames[botIndex % sampleBotNames.count] + (botIndex >= sampleBotNames.count ? " \(botIndex / sampleBotNames.count + 1)" : "")
            switch lane {
            case .needsYou: return NotchBotLine(botID: "bot\(botIndex)", name: name, state: "needs", lane: lane, line: "Sign in to Notion", button: "Sign in")
            case .failed: return NotchBotLine(botID: "bot\(botIndex)", name: name, state: "failed", lane: lane, line: "GitHub sign-in expired", button: "Fix")
            case .working: return NotchBotLine(botID: "bot\(botIndex)", name: name, state: "working", lane: lane, line: "Reading 6 sources", sinceText: "4:12")
            case .done, .ready: return NotchBotLine(botID: "bot\(botIndex)", name: name, state: "awake", lane: .ready, line: "Nothing running", button: "Open")
            }
        }
        content.apply(botBoard: NotchBots.board(from: lines))
        return content
    }

    /// The notch outline: square top (it is the screen's edge), rounded bottom corners.
    public struct NotchCutoutShape: Shape {
        public var bottomCornerRadius: CGFloat

        public init(bottomCornerRadius: CGFloat) {
            self.bottomCornerRadius = bottomCornerRadius
        }

        public func path(in rect: CGRect) -> Path {
            let corner = min(bottomCornerRadius, rect.width / 2, rect.height)
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - corner))
            path.addQuadCurve(to: CGPoint(x: rect.minX + corner, y: rect.maxY), control: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX - corner, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY - corner), control: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.closeSubpath()
            return path
        }
    }

    /// The picture: a menu bar strip as tall as the notch (or 24 pt without one), the pill hanging from the top edge
    /// where the panel would put it, and the notch painted over it. `clearance` is the gap outlined in the x-ray.
    /// `hardwareNotchRect` is where the hardware notch is (default: the layout's, when it has one), so a layout that
    /// misses the notch can be drawn with the real one over it. `statusItemFrames` (global x) are painted as light glyph
    /// boxes on the menu bar, under the pill like the real ones (one level below it), so any overlap shows. `isDark`: the
    /// menu bar and desktop of Dark mode (the pill is black in both). `pillFrameOverride`: where the pill goes instead of
    /// the current layout rules (the BEFORE pictures pass the shipped code's frame). `drawsPill` false: the same canvas
    /// without the pill (the pixel tests compare against it).
    public static func pngData(content: NotchContent, layout: NotchLayout, isExpanded: Bool, style: NotchStyle = .default,
                               actions: NotchActions = .inert, hardwareNotchRect: CGRect? = nil, isXRay: Bool = false,
                               clearance: CGFloat = 8, scale: CGFloat = 2, statusItemFrames: [CGRect] = [], isDark: Bool = false,
                               pillFrameOverride: CGRect? = nil, showsCameraDot: Bool = true, drawsPill: Bool = true) -> Data? {
        let panelFrame = pillFrameOverride ?? NotchGeometry.panelFrame(content: content, layout: layout, isExpanded: isExpanded)
        let pillSize = panelFrame.size
        let paintedNotchRect = hardwareNotchRect ?? (layout.hasPhysicalNotch ? layout.notchRect : nil)
        let notchRect = paintedNotchRect ?? layout.notchRect
        let canvasWidth = max(600, pillSize.width + 160)
        let canvasHeight = pillSize.height + 28
        // The canvas is centred on the notch; everything else sits at its global x relative to the canvas's left edge.
        let canvasMinX = notchRect.midX - canvasWidth / 2
        let menuBarHeight = paintedNotchRect?.height ?? 24
        let desktopColor = isDark ? Color(red: 0.12, green: 0.13, blue: 0.17) : Color(red: 0.78, green: 0.84, blue: 0.93)
        let menuBarColor = isDark ? Color(red: 0.16, green: 0.17, blue: 0.2).opacity(0.85) : Color(white: 0.93)
        let glyphColor = isDark ? Color(white: 0.82) : Color(white: 0.35)
        let view = ZStack(alignment: .topLeading) {
            desktopColor
            menuBarColor.frame(width: canvasWidth, height: menuBarHeight)
            ForEach(Array(statusItemFrames.enumerated()), id: \.offset) { _, itemFrame in
                RoundedRectangle(cornerRadius: 3)
                    .fill(glyphColor)
                    .frame(width: max(4, itemFrame.width - 14), height: min(14, menuBarHeight - 8))
                    .frame(width: itemFrame.width, height: menuBarHeight)
                    .offset(x: itemFrame.minX - canvasMinX)
            }
            if drawsPill {
                NotchView(content: content, layout: layout, isExpanded: isExpanded, actions: actions,
                          fixedAnimationDate: Date(timeIntervalSinceReferenceDate: 0), style: style)
                    .frame(width: pillSize.width, height: pillSize.height)
                    .offset(x: panelFrame.minX - canvasMinX)
            }
            if paintedNotchRect != nil {
                if isXRay {
                    Rectangle()
                        .stroke(Color(red: 1, green: 0.85, blue: 0.2), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        .frame(width: notchRect.width + 2 * clearance, height: notchRect.height + clearance)
                        .offset(x: notchRect.minX - canvasMinX - clearance)
                    NotchCutoutShape(bottomCornerRadius: notchBottomCornerRadius)
                        .fill(Color.red.opacity(0.45))
                        .frame(width: notchRect.width, height: notchRect.height)
                        .offset(x: notchRect.minX - canvasMinX)
                    // The panel's frame, so its extent is visible even where it is black on black.
                    Rectangle()
                        .stroke(Color(red: 0.2, green: 0.9, blue: 1), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                        .frame(width: panelFrame.width, height: panelFrame.height)
                        .offset(x: panelFrame.minX - canvasMinX)
                } else {
                    NotchCutoutShape(bottomCornerRadius: notchBottomCornerRadius)
                        .fill(Color.black)
                        .frame(width: notchRect.width, height: notchRect.height)
                        .offset(x: notchRect.minX - canvasMinX)
                    if showsCameraDot {
                        // The camera, so a viewer can tell the hardware notch from the drop under it.
                        Circle()
                            .fill(Color(white: 0.32))
                            .frame(width: cameraDotDiameter, height: cameraDotDiameter)
                            .offset(x: notchRect.midX - canvasMinX - cameraDotDiameter / 2, y: notchRect.height / 2 - cameraDotDiameter / 2)
                    }
                }
            }
        }
        .frame(width: canvasWidth, height: canvasHeight, alignment: .topLeading)
        .environment(\.colorScheme, isDark ? .dark : .light)
        var data: Data?
        NSAppearance(named: isDark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: view)
            renderer.scale = scale
            if let cgImage = renderer.cgImage {
                data = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
            }
        }
        return data
    }
}
#endif
