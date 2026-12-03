//
//  VellionixMark.swift
//  ClickyCore
//
//  The Vellionix "split V": Vello's logo since December 2026, the same two strokes vellionix.com draws in its header
//  (a 32 by 32 box, the left stroke solid and the right one see-through). Every place that shows the brand draws it
//  from here: the app icon's source, the menu bar, the sidebar's wordmark, Setup, the companion style "Vellionix V"
//  and the notch logo that follows it.
//

import CoreGraphics
import SwiftUI

public enum VellionixMark {
    /// The site's ink, warm off-white and night black.
    public static let inkHex: UInt32 = 0x141414
    public static let paperHex: UInt32 = 0xF2F0EC
    public static let nightHex: UInt32 = 0x0D0D0D
    /// The right stroke is drawn at this opacity of the left one, as on the site.
    public static let rightStrokeOpacity: Double = 0.42

    /// The site's path points in its 32 by 32 box: left stroke `M2.5 4.5h7.2l7.8 20.6-3.6 3.9z`.
    static let leftStrokePoints: [CGPoint] = [CGPoint(x: 2.5, y: 4.5), CGPoint(x: 9.7, y: 4.5), CGPoint(x: 17.5, y: 25.1), CGPoint(x: 13.9, y: 29)]
    /// Right stroke `M29.5 4.5h-7.2L13.9 28.6h3.8z`.
    static let rightStrokePoints: [CGPoint] = [CGPoint(x: 29.5, y: 4.5), CGPoint(x: 22.3, y: 4.5), CGPoint(x: 13.9, y: 28.6), CGPoint(x: 17.7, y: 28.6)]

    /// The part of the 32 box the two strokes cover, so a mark can be fitted tightly where room is short.
    static let inkBounds = CGRect(x: 2.5, y: 4.5, width: 27, height: 24.5)

    /// The left stroke in `rect` (y-down, like SwiftUI). `tight` fits the strokes themselves to the rect instead of the
    /// site's 32 box with its margin.
    public static func leftStroke(in rect: CGRect, tight: Bool = false) -> CGPath {
        polygon(leftStrokePoints, in: rect, tight: tight)
    }

    public static func rightStroke(in rect: CGRect, tight: Bool = false) -> CGPath {
        polygon(rightStrokePoints, in: rect, tight: tight)
    }

    /// Both strokes as one filled path (one colour: the companion and the notch use this). It is their union, one
    /// outline, so a rim stroked round it (the companion's off-white edge) doesn't draw a line where they overlap.
    public static func path(in rect: CGRect, tight: Bool = false) -> CGPath {
        leftStroke(in: rect, tight: tight).union(rightStroke(in: rect, tight: tight), using: .winding)
    }

    private static func polygon(_ points: [CGPoint], in rect: CGRect, tight: Bool) -> CGPath {
        let source = tight ? inkBounds : CGRect(x: 0, y: 0, width: 32, height: 32)
        // Keep the mark's proportions and centre it in whatever rect it gets.
        let scale = min(rect.width / source.width, rect.height / source.height)
        let offsetX = rect.midX - source.midX * scale
        let offsetY = rect.midY - source.midY * scale
        let path = CGMutablePath()
        for (index, point) in points.enumerated() {
            let placed = CGPoint(x: offsetX + point.x * scale, y: offsetY + point.y * scale)
            if index == 0 { path.move(to: placed) } else { path.addLine(to: placed) }
        }
        path.closeSubpath()
        return path
    }
}

/// The split V in one colour, the right stroke see-through. `color` nil means the text colour around it.
public struct VellionixMarkView: View {
    public var color: Color?
    public var tight: Bool
    public init(color: Color? = nil, tight: Bool = false) {
        self.color = color
        self.tight = tight
    }

    public var body: some View {
        ZStack {
            VellionixStrokeShape(side: .left, tight: tight).fill(color ?? Color.primary)
            VellionixStrokeShape(side: .right, tight: tight).fill(color ?? Color.primary).opacity(VellionixMark.rightStrokeOpacity)
        }
        .accessibilityHidden(true)
    }
}

public struct VellionixStrokeShape: Shape {
    public enum Side: Sendable { case left, right }
    public let side: Side
    public var tight: Bool
    public init(side: Side, tight: Bool = false) {
        self.side = side
        self.tight = tight
    }

    public func path(in rect: CGRect) -> Path {
        Path(side == .left ? VellionixMark.leftStroke(in: rect, tight: tight) : VellionixMark.rightStroke(in: rect, tight: tight))
    }
}

/// The wordmark: the V and "VELLO" in wide heavy capitals with open spacing, the way vellionix.com sets its name
/// (Archivo at 125% width, weight 800, 0.14em apart). The system's expanded heavy face stands in for Archivo so
/// nothing has to be bundled.
public struct VelloWordmark: View {
    public var size: CGFloat
    public var color: Color?
    public var showsName: Bool
    public init(size: CGFloat = 15, color: Color? = nil, showsName: Bool = true) {
        self.size = size
        self.color = color
        self.showsName = showsName
    }

    public var body: some View {
        HStack(spacing: size * 0.62) {
            VellionixMarkView(color: color, tight: true).frame(width: size * 1.45, height: size * 1.32)
            if showsName {
                Text("VELLO")
                    .font(.system(size: size, weight: .heavy).width(.expanded))
                    .tracking(size * 0.14)
                    .foregroundColor(color ?? Color.primary)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Vello")
    }
}
