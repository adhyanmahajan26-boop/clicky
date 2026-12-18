//
//  ScreenHighlight.swift
//  ClickyCore
//
//  Vello's on-screen highlight: a glowing box, ring or arrow marker drawn on top of anything on the owner's screen for a
//  few seconds, so people watching see exactly what Vello means by "this button" or "here". The app draws it in a small
//  click-through window over the target (`Overlay/HighlightOverlay.swift`); this file is the pure part: what a request
//  asks for, how long it stays and how it fades, and where everything goes on which display.
//
//  Reached three ways:
//    - the `vello_highlight` / `vello_clear_highlights` MCP tools (any agent, Vello's own bot) → control inbox `highlight`
//    - an `outline` step in an <actions> block (Vello on a call, Pointer Assistant)
//    - `[MARK:glow:target:label]` in a Pointer Assistant answer
//
//  Coordinates. "screen" space is macOS global points with the origin at the top-left of the main display and y going
//  down: the space of the Accessibility API, CGEvent, CGWindowList and `screencapture -R`. "screenshot" space is the
//  pixels of the image `claudia_see_screen` (or a [LOOK]) showed for SCREEN n, converted through that screen's
//  `CaptureFrame` (Retina and downscaled images included). AppKit's y-up space is only used for the window frame, through
//  `ScreenTopology`.
//

import CoreGraphics
import Foundation

// MARK: - What is asked for

/// The shape drawn.
public enum ScreenHighlightStyle: String, CaseIterable, Equatable, Sendable {
    /// A rounded box around the target.
    case box
    /// A circle around the target (the default for a point).
    case ring
    /// An arrow pointing at the target, with a small ring on it.
    case marker

    /// Lenient: the words a model reaches for. Nil for anything else.
    public static func parse(_ raw: String?) -> ScreenHighlightStyle? {
        guard let word = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !word.isEmpty else { return nil }
        switch word {
        case "box", "rect", "rectangle", "outline", "frame", "square", "glow": return .box
        case "ring", "circle", "dot", "round": return .ring
        case "marker", "arrow", "pointer", "pin", "mark": return .marker
        default: return nil
        }
    }
}

/// Which coordinates a rect or point is in.
public enum ScreenHighlightSpace: String, Equatable, Sendable {
    /// Global points, top-left of the main display, y down (Accessibility / CGEvent).
    case screen
    /// Pixels of SCREEN n's screenshot as the model was shown it.
    case screenshot

    public static func parse(_ raw: String?) -> ScreenHighlightSpace? {
        guard let word = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !word.isEmpty else { return nil }
        switch word {
        case "screen", "points", "point", "global", "cg", "ax", "accessibility": return .screen
        case "screenshot", "image", "pixels", "pixel", "px", "model": return .screenshot
        default: return nil
        }
    }
}

public enum ScreenHighlightTarget: Equatable, Sendable {
    /// An element's number from the last look at the screen (`claudia_see_screen`, [LOOK]).
    case element(Int)
    /// The words on the thing ("Equals", "Share"), found through the element list, then Accessibility.
    case text(String)
    case rect(CGRect, space: ScreenHighlightSpace, screen: Int)
    case point(CGPoint, space: ScreenHighlightSpace, screen: Int)

    /// Needs a fresh look at the screen to be found (an id, words, or screenshot pixels).
    public var needsLook: Bool {
        switch self {
        case .element, .text: return true
        case .rect(_, let space, _), .point(_, let space, _): return space == .screenshot
        }
    }

    public var isPoint: Bool {
        if case .point = self { return true }
        return false
    }

    /// For the tool's answer and the step log.
    public var shortDescription: String {
        func number(_ value: CGFloat) -> String { String(Int(value.rounded())) }
        switch self {
        case .element(let id): return "#\(id)"
        case .text(let words): return "\u{201C}\(words.count > 40 ? String(words.prefix(39)) + "…" : words)\u{201D}"
        case .rect(let rect, let space, let screen):
            return "\(number(rect.minX)),\(number(rect.minY)) \(number(rect.width))×\(number(rect.height))" + Self.spaceSuffix(space, screen)
        case .point(let point, let space, let screen):
            return "\(number(point.x)),\(number(point.y))" + Self.spaceSuffix(space, screen)
        }
    }

    private static func spaceSuffix(_ space: ScreenHighlightSpace, _ screen: Int) -> String {
        space == .screenshot ? " (screenshot \(screen))" : ""
    }
}

public struct ScreenHighlightSpec: Equatable, Sendable {
    public var target: ScreenHighlightTarget
    public var style: ScreenHighlightStyle
    /// A few words shown beside it, or nil.
    public var label: String?
    /// How long it stays, fades included (already clamped).
    public var seconds: Double

    public init(target: ScreenHighlightTarget, style: ScreenHighlightStyle? = nil, label: String? = nil, seconds: Double? = nil) {
        self.target = target
        self.style = style ?? (target.isPoint ? .ring : .box)
        self.label = ScreenHighlightRequest.cleanLabel(label)
        self.seconds = ScreenHighlightTiming.clampedSeconds(seconds)
    }
}

// MARK: - How long, how it fades

public enum ScreenHighlightTiming {
    public static let defaultSeconds: Double = 4
    public static let minimumSeconds: Double = 1
    public static let maximumSeconds: Double = 15
    public static let fadeInSeconds: Double = 0.25
    public static let fadeOutSeconds: Double = 0.6
    /// A clear fades quicker than the natural end.
    public static let clearFadeSeconds: Double = 0.2
    /// One breath of the pulse (scale and glow), out and back.
    public static let pulsePeriodSeconds: Double = 1.4
    /// How far the outline grows at the top of a breath.
    public static let pulseScale: Double = 1.045
    /// At most this many show at once; the oldest goes first.
    public static let maximumAtOnce = 8

    /// Nil, NaN or not positive → the default; else held to 1…15 s.
    public static func clampedSeconds(_ raw: Double?) -> Double {
        guard let raw, raw.isFinite, raw > 0 else { return defaultSeconds }
        return min(maximumSeconds, max(minimumSeconds, raw))
    }

    /// When the fade-out starts, counted from when it appeared.
    public static func fadeOutStart(seconds: Double) -> Double {
        max(fadeInSeconds, clampedSeconds(seconds) - fadeOutSeconds)
    }

    /// Opacity `elapsed` seconds after it appeared, for a highlight that stays `seconds`: up over the fade-in, held, down
    /// over the last `fadeOutSeconds`, 0 outside.
    public static func opacity(elapsed: Double, seconds: Double) -> Double {
        let total = clampedSeconds(seconds)
        guard elapsed > 0, elapsed < total else { return 0 }
        let fadeOutStart = fadeOutStart(seconds: total)
        if elapsed < fadeInSeconds { return min(1, elapsed / fadeInSeconds) }
        if elapsed > fadeOutStart { return max(0, (total - elapsed) / (total - fadeOutStart)) }
        return 1
    }

    /// The outline's scale at `elapsed`: a slow sine between 1 and `pulseScale`, starting at rest.
    public static func pulse(elapsed: Double) -> Double {
        guard elapsed > 0 else { return 1 }
        let phase = (1 - cos(2 * Double.pi * elapsed / pulsePeriodSeconds)) / 2
        return 1 + (pulseScale - 1) * phase
    }
}

// MARK: - Reading a request (tool arguments, a step's JSON)

public struct ScreenHighlightRequestError: Error, Equatable, Sendable {
    public var message: String
    public init(_ message: String) { self.message = message }
}

public enum ScreenHighlightRequest {
    public static let maximumLabelCharacters = 40
    public static let maximumTextCharacters = 120

    /// `vello_highlight`'s arguments (also an `outline` step's object):
    ///   rect {x, y, width, height} or [x, y, w, h] · point {x, y} or [x, y] · element: a number from the last look, or the
    ///   thing's words · space "screen" (default) or "screenshot" · screen N (screenshot space, default 1) · style box | ring |
    ///   marker · label · seconds 1–15 (default 4).
    /// Exactly one target is used: rect, else point, else element (also accepted as id / text).
    public static func parse(_ arguments: [String: Any]) -> Result<ScreenHighlightSpec, ScreenHighlightRequestError> {
        let space: ScreenHighlightSpace
        if let rawSpace = arguments["space"] ?? arguments["coordinates"] {
            guard let parsed = ScreenHighlightSpace.parse(rawSpace as? String) else {
                return .failure(ScreenHighlightRequestError("space must be \"screen\" (global points) or \"screenshot\" (pixels of a see_screen image)"))
            }
            space = parsed
        } else {
            space = .screen
        }
        let screen: Int
        if let rawScreen = arguments["screen"] {
            guard let parsed = screenNumber(rawScreen), (1...16).contains(parsed) else { return .failure(ScreenHighlightRequestError("screen must be 1 to 16")) }
            screen = parsed
        } else {
            screen = 1
        }

        var style: ScreenHighlightStyle?
        if let rawStyle = arguments["style"], !(rawStyle is NSNull) {
            guard let parsed = ScreenHighlightStyle.parse(rawStyle as? String) else { return .failure(ScreenHighlightRequestError("style must be box, ring or marker")) }
            style = parsed
        }
        let label = (arguments["label"] as? String) ?? (arguments["note"] as? String)
        let seconds = number(arguments["seconds"] ?? arguments["duration"])

        let target: ScreenHighlightTarget
        if let rawRect = arguments["rect"] ?? arguments["box"], !(rawRect is NSNull) {
            guard let rect = rect(rawRect) else { return .failure(ScreenHighlightRequestError("rect needs x, y, width and height (width and height above 0)")) }
            target = .rect(rect, space: space, screen: screen)
        } else if let rawPoint = arguments["point"], !(rawPoint is NSNull) {
            guard let point = point(rawPoint) else { return .failure(ScreenHighlightRequestError("point needs x and y")) }
            target = .point(point, space: space, screen: screen)
        } else if let x = number(arguments["x"]), let y = number(arguments["y"]) {
            // A step's flat form: {"x": 120, "y": 40, "width": 80, "height": 24, "screen": 2}.
            if let width = number(arguments["width"] ?? arguments["w"]), let height = number(arguments["height"] ?? arguments["h"]) {
                guard width > 0, height > 0 else { return .failure(ScreenHighlightRequestError("width and height must be above 0")) }
                target = .rect(CGRect(x: x, y: y, width: width, height: height), space: arguments["space"] == nil ? .screenshot : space, screen: screen)
            } else {
                target = .point(CGPoint(x: x, y: y), space: arguments["space"] == nil ? .screenshot : space, screen: screen)
            }
        } else if let rawElement = arguments["element"] ?? arguments["id"] ?? arguments["text"] ?? arguments["target"], !(rawElement is NSNull) {
            switch element(rawElement) {
            case .success(let parsed): target = parsed
            case .failure(let error): return .failure(error)
            }
        } else {
            return .failure(ScreenHighlightRequestError("give a rect, a point, or an element (its number from the screen's list, or its words)"))
        }
        return .success(ScreenHighlightSpec(target: target, style: style, label: label, seconds: seconds))
    }

    /// "#12", "12" or 12 → an element; anything else → its words.
    static func element(_ raw: Any) -> Result<ScreenHighlightTarget, ScreenHighlightRequestError> {
        if let number = raw as? NSNumber, !isBoolean(number) {
            let value = number.doubleValue
            guard value.isFinite, value >= 1, value == value.rounded() else { return .failure(ScreenHighlightRequestError("an element number must be a whole number from 1")) }
            return .success(.element(Int(value)))
        }
        guard let text = raw as? String else { return .failure(ScreenHighlightRequestError("element must be a number or the thing's words")) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D}"))
        guard !trimmed.isEmpty else { return .failure(ScreenHighlightRequestError("element is empty")) }
        let digits = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        if !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber), let id = Int(digits) { return .success(.element(id)) }
        guard trimmed.count <= maximumTextCharacters else { return .failure(ScreenHighlightRequestError("element words over \(maximumTextCharacters) characters")) }
        return .success(.text(trimmed))
    }

    /// One line, at most 40 characters ("…" when cut), nil when empty.
    public static func cleanLabel(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let flattened = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !flattened.isEmpty else { return nil }
        return flattened.count > maximumLabelCharacters ? String(flattened.prefix(maximumLabelCharacters - 1)) + "…" : flattened
    }

    static func number(_ raw: Any?) -> Double? {
        switch raw {
        case let value as NSNumber where !isBoolean(value): return value.doubleValue.isFinite ? value.doubleValue : nil
        case let value as String: return Double(value.trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite ? $0 : nil }
        default: return nil
        }
    }

    /// JSON's true/false arrive as NSNumber too (and `is Bool` is true for any 0 or 1).
    static func isBoolean(_ number: NSNumber) -> Bool { CFGetTypeID(number) == CFBooleanGetTypeID() }

    static func screenNumber(_ raw: Any) -> Int? {
        if let value = number(raw), value == value.rounded() { return Int(value) }
        if let text = (raw as? String)?.lowercased().replacingOccurrences(of: " ", with: ""), text.hasPrefix("screen") { return Int(text.dropFirst(6)) }
        return nil
    }

    static func rect(_ raw: Any) -> CGRect? {
        var values: [Double] = []
        if let dictionary = raw as? [String: Any] {
            guard let x = number(dictionary["x"]), let y = number(dictionary["y"]),
                  let width = number(dictionary["width"] ?? dictionary["w"]), let height = number(dictionary["height"] ?? dictionary["h"]) else { return nil }
            values = [x, y, width, height]
        } else if let array = raw as? [Any] {
            values = array.compactMap { number($0) }
            guard values.count == 4, array.count == 4 else { return nil }
        } else {
            return nil
        }
        guard values[2] > 0, values[3] > 0 else { return nil }
        return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
    }

    static func point(_ raw: Any) -> CGPoint? {
        if let dictionary = raw as? [String: Any], let x = number(dictionary["x"]), let y = number(dictionary["y"]) { return CGPoint(x: x, y: y) }
        if let array = raw as? [Any], array.count == 2 {
            let values = array.compactMap { number($0) }
            return values.count == 2 ? CGPoint(x: values[0], y: values[1]) : nil
        }
        return nil
    }
}

// MARK: - Where it goes

/// Where a label sits relative to its shape.
public enum ScreenHighlightLabelSide: String, Equatable, Sendable {
    case below, above, inside
}

/// Everything the window needs, in CG global points (y down). `windowCG` holds the whole drawing with room for the glow
/// and the pulse, and never leaves the display the target is on.
public struct ScreenHighlightLayout: Equatable, Sendable {
    public var style: ScreenHighlightStyle
    public var displayID: CGDirectDisplayID
    /// The box, or the square the ring is drawn in.
    public var outlineCG: CGRect
    public var cornerRadius: CGFloat
    /// Marker only: the arrow's tail and tip.
    public var arrowTailCG: CGPoint?
    public var arrowTipCG: CGPoint?
    /// The label's box (top-left, size as measured), or nil with no label.
    public var labelCG: CGRect?
    public var labelSide: ScreenHighlightLabelSide?
    public var windowCG: CGRect
}

public enum ScreenHighlightGeometry {
    /// Space between the target and the box.
    public static let boxPadding: CGFloat = 6
    /// A ring is never smaller than this, so a point gets a visible circle.
    public static let minimumRingDiameter: CGFloat = 44
    /// A box is never smaller than this on either side.
    public static let minimumBoxSide: CGFloat = 24
    /// Room around the drawing for the stroke, halo, glow and pulse.
    public static let glowMargin: CGFloat = 30
    /// The marker's arrow length.
    public static let arrowLength: CGFloat = 84
    /// Gap between a shape and its label.
    public static let labelGap: CGFloat = 8

    /// The target in CG global points. Screenshot-space targets go through that screen's frame; nil when there's no
    /// frame for it (the screen wasn't in the last look). A point becomes a zero-size rect.
    public static func targetRectCG(_ target: ScreenHighlightTarget, framesByScreenNumber: [Int: CaptureFrame]) -> CGRect? {
        switch target {
        case .rect(let rect, .screen, _): return rect.standardized
        case .point(let point, .screen, _): return CGRect(origin: point, size: .zero)
        case .rect(let rect, .screenshot, let screen):
            guard let frame = framesByScreenNumber[screen] else { return nil }
            return frame.cgRect(fromModelPxRect: rect.standardized)
        case .point(let point, .screenshot, let screen):
            guard let frame = framesByScreenNumber[screen] else { return nil }
            return CGRect(origin: frame.cg(fromModelPx: point), size: .zero)
        case .element, .text:
            return nil
        }
    }

    /// The display the target is on: the one holding most of it, for a point the one containing it, else the nearest.
    public static func display(for rectCG: CGRect, in displays: [DisplayInfo]) -> DisplayInfo? {
        guard !displays.isEmpty else { return nil }
        let center = CGPoint(x: rectCG.midX, y: rectCG.midY)
        if rectCG.width > 0, rectCG.height > 0 {
            let best = displays.map { ($0, area($0.boundsCG.intersection(rectCG))) }.max { $0.1 < $1.1 }
            if let best, best.1 > 0 { return best.0 }
        }
        if let containing = displays.first(where: { $0.boundsCG.contains(center) }) { return containing }
        return displays.min { distance(center, to: $0.boundsCG) < distance(center, to: $1.boundsCG) }
    }

    /// How much of the target is on some display (0…1; a point is 1 on a display, 0 off all of them). A hidden Dock's
    /// icons and an element scrolled out of its window are below the screen's edge: a box clipped to a sliver of them
    /// would point at nothing, so they're refused (seen live on 18 Dec with an auto-hidden Dock).
    public static func visibleFraction(of rectCG: CGRect, on displays: [DisplayInfo]) -> CGFloat {
        let target = rectCG.standardized
        if target.width <= 0 || target.height <= 0 {
            return displays.contains { $0.boundsCG.contains(target.origin) } ? 1 : 0
        }
        let visibleArea = displays.reduce(CGFloat(0)) { $0 + area($1.boundsCG.intersection(target)) }
        return min(1, visibleArea / (target.width * target.height))
    }

    /// Below this, the target counts as off screen.
    public static let minimumVisibleFraction: CGFloat = 0.3

    /// Lays a highlight out on `display`. `labelSize` is the measured label (nil when there's none).
    public static func layout(targetCG: CGRect, style: ScreenHighlightStyle, display: DisplayInfo, labelSize: CGSize? = nil) -> ScreenHighlightLayout {
        let bounds = display.boundsCG
        // The part of the target on this display (a point is moved onto it).
        var target = targetCG.standardized
        if target.width > 0, target.height > 0 {
            let clipped = target.intersection(bounds)
            target = clipped.isNull || clipped.isEmpty ? CGRect(origin: clamp(CGPoint(x: target.midX, y: target.midY), to: bounds), size: .zero) : clipped
        } else {
            target = CGRect(origin: clamp(target.origin, to: bounds), size: .zero)
        }
        let center = CGPoint(x: target.midX, y: target.midY)

        var outline: CGRect
        var cornerRadius: CGFloat
        switch style {
        case .box:
            outline = target.insetBy(dx: -boxPadding, dy: -boxPadding)
            if outline.width < minimumBoxSide { outline = outline.insetBy(dx: -(minimumBoxSide - outline.width) / 2, dy: 0) }
            if outline.height < minimumBoxSide { outline = outline.insetBy(dx: 0, dy: -(minimumBoxSide - outline.height) / 2) }
            // A target at the screen's edge keeps its whole stroke on screen.
            let onScreen = outline.intersection(bounds.insetBy(dx: ScreenHighlightLook.haloWidth / 2, dy: ScreenHighlightLook.haloWidth / 2))
            if !onScreen.isNull, onScreen.width >= minimumBoxSide / 2, onScreen.height >= minimumBoxSide / 2 { outline = onScreen }
            cornerRadius = min(12, max(6, min(outline.width, outline.height) * 0.18))
        case .ring, .marker:
            // The circle round the target's box (its diagonal), a little roomier, never tiny. A marker's ring is smaller.
            let fullDiameter = max(minimumRingDiameter, (target.width * target.width + target.height * target.height).squareRoot() + boxPadding * 2)
            let diameter = style == .marker ? max(28, min(fullDiameter, 64)) : fullDiameter
            outline = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
            // A ring on a menu bar item or at a screen's edge slides inward so the whole circle shows.
            let room = bounds.insetBy(dx: ScreenHighlightLook.haloWidth / 2, dy: ScreenHighlightLook.haloWidth / 2)
            if outline.width <= room.width, outline.height <= room.height {
                outline.origin.x = min(max(outline.minX, room.minX), room.maxX - outline.width)
                outline.origin.y = min(max(outline.minY, room.minY), room.maxY - outline.height)
            }
            cornerRadius = diameter / 2
        }

        var arrowTail: CGPoint?
        var arrowTip: CGPoint?
        if style == .marker {
            // The arrow comes in at 45° from the upper left, or from whichever side has room on this display.
            let step = arrowLength / 2.squareRoot()
            let room = glowMargin + 8
            let fromLeft = outline.minX - step - room >= bounds.minX
            let fromAbove = outline.minY - step - room >= bounds.minY
            let directionX: CGFloat = fromLeft ? -1 : 1
            let directionY: CGFloat = fromAbove ? -1 : 1
            let radius = outline.width / 2
            let tip = CGPoint(x: center.x + directionX * radius / 2.squareRoot(), y: center.y + directionY * radius / 2.squareRoot())
            arrowTip = tip
            arrowTail = CGPoint(x: tip.x + directionX * step, y: tip.y + directionY * step)
        }

        var drawing = outline
        if let arrowTail { drawing = drawing.union(CGRect(origin: arrowTail, size: .zero)) }

        var labelRect: CGRect?
        var labelSide: ScreenHighlightLabelSide?
        if let labelSize, labelSize.width > 0, labelSize.height > 0 {
            let size = CGSize(width: min(labelSize.width, bounds.width - 16), height: labelSize.height)
            let visible = display.visibleCG.isEmpty ? bounds : display.visibleCG
            var origin: CGPoint
            if let arrowTail {
                // At the arrow's tail, beyond it.
                let x = arrowTail.x < center.x ? arrowTail.x - size.width + 10 : arrowTail.x - 10
                let y = arrowTail.y < center.y ? arrowTail.y - size.height - 4 : arrowTail.y + 4
                origin = CGPoint(x: x, y: y)
                labelSide = arrowTail.y < center.y ? .above : .below
            } else if outline.maxY + labelGap + size.height <= visible.maxY {
                origin = CGPoint(x: outline.midX - size.width / 2, y: outline.maxY + labelGap)
                labelSide = .below
            } else if outline.minY - labelGap - size.height >= visible.minY {
                origin = CGPoint(x: outline.midX - size.width / 2, y: outline.minY - labelGap - size.height)
                labelSide = .above
            } else {
                // A target that fills the screen: the label goes inside, at its top.
                origin = CGPoint(x: outline.midX - size.width / 2, y: max(outline.minY, visible.minY) + labelGap)
                labelSide = .inside
            }
            origin.x = min(max(origin.x, bounds.minX + 8), bounds.maxX - 8 - size.width)
            origin.y = min(max(origin.y, bounds.minY + 4), bounds.maxY - 4 - size.height)
            let rect = CGRect(origin: origin, size: size)
            labelRect = rect
            drawing = drawing.union(rect)
        }

        var window = drawing.insetBy(dx: -glowMargin, dy: -glowMargin).intersection(bounds)
        if window.isNull || window.isEmpty { window = bounds }
        return ScreenHighlightLayout(style: style, displayID: display.displayID, outlineCG: outline, cornerRadius: cornerRadius,
                                     arrowTailCG: arrowTail, arrowTipCG: arrowTip, labelCG: labelRect, labelSide: labelSide,
                                     windowCG: window.integral.intersection(bounds))
    }

    /// The window's frame for `NSWindow.setFrame` (AppKit, y up). `flipH` is the main display's height.
    public static func windowFrameAppKit(_ layout: ScreenHighlightLayout, flipH: CGFloat) -> CGRect {
        ScreenTopology.appKit(fromCG: layout.windowCG, flipH: flipH)
    }

    /// A CG global point inside the window, top-left origin.
    public static func local(_ pointCG: CGPoint, in layout: ScreenHighlightLayout) -> CGPoint {
        CGPoint(x: pointCG.x - layout.windowCG.minX, y: pointCG.y - layout.windowCG.minY)
    }

    public static func local(_ rectCG: CGRect, in layout: ScreenHighlightLayout) -> CGRect {
        CGRect(origin: local(rectCG.origin, in: layout), size: rectCG.size)
    }

    /// A CG global point in the window's own layer space: bottom-left origin, y up, as AppKit sets up a window's root
    /// layer (it resets `isGeometryFlipped` on a content view's layer, so nothing here relies on a flip).
    public static func layerPoint(_ pointCG: CGPoint, in layout: ScreenHighlightLayout) -> CGPoint {
        CGPoint(x: pointCG.x - layout.windowCG.minX, y: layout.windowCG.maxY - pointCG.y)
    }

    /// A CG global rect in the window's layer space (y up): its top edge in CG is its maxY there.
    public static func layerRect(_ rectCG: CGRect, in layout: ScreenHighlightLayout) -> CGRect {
        CGRect(x: rectCG.minX - layout.windowCG.minX, y: layout.windowCG.maxY - rectCG.maxY, width: rectCG.width, height: rectCG.height)
    }

    private static func area(_ rect: CGRect) -> CGFloat { rect.isNull || rect.isEmpty ? 0 : rect.width * rect.height }

    private static func clamp(_ point: CGPoint, to rect: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, rect.minX), rect.maxX - 1), y: min(max(point.y, rect.minY), rect.maxY - 1))
    }

    private static func distance(_ point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}

// MARK: - How it looks

public enum ScreenHighlightLook {
    /// The bright stroke: the owner's accent as it looks on black (Vellionix's warm off-white by default; ember, indigo…
    /// when picked). Drawn over a dark halo, so it reads on white pages and dark apps alike.
    public static func strokeHex(accentID: String) -> UInt32 { TheoPalette.accent(accentID, dark: true) }
    /// The halo under the stroke and the label's fill: Vellionix ink.
    public static let haloHex: UInt32 = 0x0B0B0C
    public static let strokeWidth: CGFloat = 4
    public static let haloWidth: CGFloat = 10
    public static let glowRadius: CGFloat = 14
    public static let labelFontSize: CGFloat = 14
    public static let labelPadding = CGSize(width: 10, height: 5)
}

// MARK: - When Vello's own bot is reminded

public enum ScreenHighlightWords {
    private static let phrases = ["screen", "show me", "where is", "where's", "wheres", "which button", "this button", "that button",
                                  "highlight", "point at", "point to", "point out", "present", "demo", "walk me through", "walk us through",
                                  "on my mac", "click", "find the", "look at"]

    /// The owner's words are about something on their screen, so Vello's bot is told how to highlight on this turn.
    public static func mentionsTheScreen(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return phrases.contains { lowered.contains($0) }
    }
}
