//
//  HighlightOverlay.swift
//  leanring-buddy
//
//  Draws Vello's on-screen highlights: a glowing rounded box, ring or arrow marker (with an optional label) over anything
//  on any display, held a few seconds and faded out, so people watching see exactly what Vello means. Each highlight is
//  its own small borderless panel over its target: click-through, never key or main, on every Space and over full-screen
//  apps, and visible to screen recording and sharing. Everything animates in Core Animation (the render server), so a
//  highlight costs no app CPU while it pulses.
//
//  The pure parts (requests, timing, display choice, coordinates) are ClickyCore `ScreenHighlight.swift`.
//

import AppKit
import ClickyCore
import QuartzCore

/// One highlight on screen, as the tools report it.
struct ShownHighlight {
    let id: UUID
    let layout: ScreenHighlightLayout
    let displayName: String
    let seconds: Double
    let label: String?
    let shownAt: Date

    var summary: [String: Any] {
        let outline = layout.outlineCG
        return ["id": id.uuidString.prefix(8).lowercased(), "style": layout.style.rawValue, "screen": displayName,
                "rect": ["x": Int(outline.minX.rounded()), "y": Int(outline.minY.rounded()),
                         "width": Int(outline.width.rounded()), "height": Int(outline.height.rounded())],
                "seconds": seconds, "label": label ?? NSNull()]
    }
}

@MainActor
final class HighlightOverlayController {
    static let shared = HighlightOverlayController()

    private struct Live {
        let window: HighlightWindow
        let shown: ShownHighlight
        var removal: DispatchWorkItem?
    }

    private var live: [Live] = []
    private var screenObserver: NSObjectProtocol?

    private init() {
        // A display coming or going moves windows around: drop highlights rather than leave one on the wrong screen.
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.clear() }
        }
    }

    var shownHighlights: [ShownHighlight] { live.map(\.shown) }

    /// Shows one highlight around `targetCG` (CG global points; zero size for a point) for `spec.seconds`, or says why not
    /// (no display, or the target is off every screen: a hidden Dock, an element scrolled away).
    @discardableResult
    func show(targetCG: CGRect, spec: ScreenHighlightSpec) -> Result<ShownHighlight, ScreenHighlightRequestError> {
        let displays = ScreenTopology.current()
        guard ScreenHighlightGeometry.visibleFraction(of: targetCG, on: displays) >= ScreenHighlightGeometry.minimumVisibleFraction else {
            return .failure(ScreenHighlightRequestError("that's off the screen right now (a hidden Dock, or scrolled out of view), so there's nothing to highlight"))
        }
        guard let display = ScreenHighlightGeometry.display(for: targetCG, in: displays),
              let screen = NSScreen.screens.first(where: { $0.displayID == display.displayID }) else {
            return .failure(ScreenHighlightRequestError("no display to draw on"))
        }
        let labelText = spec.label.map { NSAttributedString(string: $0, attributes: HighlightView.labelAttributes) }
        let labelSize = labelText.map { text -> CGSize in
            let size = text.size()
            return CGSize(width: ceil(size.width) + ScreenHighlightLook.labelPadding.width * 2, height: ceil(size.height) + ScreenHighlightLook.labelPadding.height * 2)
        }
        let layout = ScreenHighlightGeometry.layout(targetCG: targetCG, style: spec.style, display: display, labelSize: labelSize)

        // The oldest goes first when there are too many.
        while live.count >= ScreenHighlightTiming.maximumAtOnce { remove(live[0].shown.id, fadeSeconds: ScreenHighlightTiming.clearFadeSeconds) }

        let frame = ScreenHighlightGeometry.windowFrameAppKit(layout, flipH: ScreenTopology.mainDisplayHeight)
        let window = HighlightWindow(frame: frame)
        let accentID = UserDefaults.standard.string(forKey: TheoAccent.settingKey) ?? TheoPalette.defaultAccentID
        let view = HighlightView(frame: CGRect(origin: .zero, size: frame.size), layout: layout, label: spec.label,
                                 strokeColor: NSColor(hex: ScreenHighlightLook.strokeHex(accentID: accentID)),
                                 scale: screen.backingScaleFactor, seconds: spec.seconds)
        window.contentView = view
        window.setFrame(frame, display: false)
        window.orderFrontRegardless()
        view.start()

        let shown = ShownHighlight(id: UUID(), layout: layout, displayName: screen.localizedName, seconds: spec.seconds, label: spec.label, shownAt: Date())
        var entry = Live(window: window, shown: shown)
        let identifier = shown.id
        let removal = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.forget(identifier) }
        }
        entry.removal = removal
        live.append(entry)
        // The layer fades itself out at the end; the window goes once it has.
        DispatchQueue.main.asyncAfter(deadline: .now() + spec.seconds + 0.05, execute: removal)
        return .success(shown)
    }

    /// Fades every highlight out quickly. Returns how many there were.
    @discardableResult
    func clear() -> Int {
        let count = live.count
        for entry in live { remove(entry.shown.id, fadeSeconds: ScreenHighlightTiming.clearFadeSeconds) }
        return count
    }

    private func remove(_ identifier: UUID, fadeSeconds: Double) {
        guard let index = live.firstIndex(where: { $0.shown.id == identifier }) else { return }
        let entry = live.remove(at: index)
        entry.removal?.cancel()
        let window = entry.window
        (window.contentView as? HighlightView)?.fadeOut(seconds: fadeSeconds)
        DispatchQueue.main.asyncAfter(deadline: .now() + fadeSeconds + 0.05) {
            window.orderOut(nil)
            window.close()
        }
    }

    /// The natural end: the layer has already faded.
    private func forget(_ identifier: UUID) {
        guard let index = live.firstIndex(where: { $0.shown.id == identifier }) else { return }
        let entry = live.remove(at: index)
        entry.window.orderOut(nil)
        entry.window.close()
    }
}

// MARK: - The window

/// Click-through, never key, on every Space and over full-screen apps; seen by screen recording and sharing.
final class HighlightWindow: NSPanel {
    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // Just under the spark's overlay (.screenSaver), so the spark can sit on top of a highlight it points at.
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - The drawing

final class HighlightView: NSView {
    static var labelAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: ScreenHighlightLook.labelFontSize, weight: .semibold),
         .foregroundColor: NSColor(hex: 0xF2F0EC)]
    }

    private let layout: ScreenHighlightLayout
    private let label: String?
    private let strokeColor: NSColor
    private let scale: CGFloat
    private let seconds: Double
    private let root = CALayer()
    /// Everything that fades.
    private let content = CALayer()

    init(frame: CGRect, layout: ScreenHighlightLayout, label: String?, strokeColor: NSColor, scale: CGFloat, seconds: Double) {
        self.layout = layout
        self.label = label
        self.strokeColor = strokeColor
        self.scale = scale
        self.seconds = seconds
        super.init(frame: frame)
        // Layer-hosting, y up like the window (AppKit resets a flip on a content view's layer): every frame comes from
        // ClickyCore's `layerRect` / `layerPoint`, which flip CG's y-down coordinates into this space.
        root.frame = bounds
        root.contentsScale = scale
        layer = root
        wantsLayer = true
        content.frame = bounds
        content.contentsScale = scale
        content.opacity = 0
        root.addSublayer(content)
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func build() {
        let outlineLocal = ScreenHighlightGeometry.layerRect(layout.outlineCG, in: layout)
        // The outline sits in its own layer, centred on the shape, so the pulse grows it about its middle.
        let shapeHolder = CALayer()
        shapeHolder.frame = outlineLocal
        shapeHolder.contentsScale = scale
        let shapeBounds = CGRect(origin: .zero, size: outlineLocal.size)
        let outlinePath: CGPath
        if layout.style == .box {
            outlinePath = CGPath(roundedRect: shapeBounds, cornerWidth: layout.cornerRadius, cornerHeight: layout.cornerRadius, transform: nil)
        } else {
            outlinePath = CGPath(ellipseIn: shapeBounds, transform: nil)
        }
        for strokeLayer in strokeLayers(for: outlinePath) { shapeHolder.addSublayer(strokeLayer) }
        content.addSublayer(shapeHolder)
        addPulse(to: shapeHolder)

        if let tail = layout.arrowTailCG, let tip = layout.arrowTipCG {
            let path = Self.arrowPath(from: ScreenHighlightGeometry.layerPoint(tail, in: layout), to: ScreenHighlightGeometry.layerPoint(tip, in: layout))
            let arrowHolder = CALayer()
            arrowHolder.frame = content.bounds
            arrowHolder.contentsScale = scale
            for strokeLayer in strokeLayers(for: path) { arrowHolder.addSublayer(strokeLayer) }
            content.addSublayer(arrowHolder)
        }

        if let label, let labelCG = layout.labelCG {
            let pill = CALayer()
            pill.frame = ScreenHighlightGeometry.layerRect(labelCG, in: layout)
            pill.backgroundColor = NSColor(hex: ScreenHighlightLook.haloHex).withAlphaComponent(0.9).cgColor
            pill.cornerRadius = min(10, pill.frame.height / 2)
            pill.borderWidth = 1.5
            pill.borderColor = strokeColor.withAlphaComponent(0.9).cgColor
            pill.contentsScale = scale
            let text = CATextLayer()
            text.string = NSAttributedString(string: label, attributes: Self.labelAttributes)
            text.contentsScale = scale
            text.alignmentMode = .center
            text.truncationMode = .end
            text.isWrapped = false
            text.frame = pill.bounds.insetBy(dx: ScreenHighlightLook.labelPadding.width - 2, dy: ScreenHighlightLook.labelPadding.height)
            pill.addSublayer(text)
            content.addSublayer(pill)
        }
    }

    /// Dark halo, soft accent glow, bright accent stroke: readable on white pages and on dark apps.
    private func strokeLayers(for path: CGPath) -> [CAShapeLayer] {
        func shape(_ color: NSColor, width: CGFloat) -> CAShapeLayer {
            let layer = CAShapeLayer()
            layer.path = path
            layer.fillColor = nil
            layer.strokeColor = color.cgColor
            layer.lineWidth = width
            layer.lineCap = .round
            layer.lineJoin = .round
            layer.contentsScale = scale
            return layer
        }
        let halo = shape(NSColor(hex: ScreenHighlightLook.haloHex).withAlphaComponent(0.55), width: ScreenHighlightLook.haloWidth)
        let glow = shape(strokeColor.withAlphaComponent(0.6), width: ScreenHighlightLook.strokeWidth + 2)
        glow.shadowColor = strokeColor.cgColor
        glow.shadowRadius = ScreenHighlightLook.glowRadius
        glow.shadowOpacity = 0.9
        glow.shadowOffset = .zero
        glow.shadowPath = path.copy(strokingWithWidth: ScreenHighlightLook.strokeWidth + 2, lineCap: .round, lineJoin: .round, miterLimit: 10)
        let breathe = CABasicAnimation(keyPath: "shadowOpacity")
        breathe.fromValue = 0.45
        breathe.toValue = 1.0
        breathe.duration = ScreenHighlightTiming.pulsePeriodSeconds / 2
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        glow.add(breathe, forKey: "breathe")
        let stroke = shape(strokeColor, width: ScreenHighlightLook.strokeWidth)
        return [halo, glow, stroke]
    }

    private func addPulse(to layer: CALayer) {
        let pulse = CABasicAnimation(keyPath: "transform.scale")
        pulse.fromValue = 1.0
        pulse.toValue = ScreenHighlightTiming.pulseScale
        pulse.duration = ScreenHighlightTiming.pulsePeriodSeconds / 2
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(pulse, forKey: "pulse")
    }

    /// A line with an open arrowhead at `tip`.
    static func arrowPath(from tail: CGPoint, to tip: CGPoint) -> CGPath {
        let path = CGMutablePath()
        path.move(to: tail)
        path.addLine(to: tip)
        let angle = atan2(tip.y - tail.y, tip.x - tail.x)
        let headLength: CGFloat = 16
        for spread in [CGFloat.pi * 0.82, -CGFloat.pi * 0.82] {
            path.move(to: tip)
            path.addLine(to: CGPoint(x: tip.x + headLength * cos(angle + spread), y: tip.y + headLength * sin(angle + spread)))
        }
        return path
    }

    /// Fade in now, hold, fade out at the end of `seconds` (ClickyCore `ScreenHighlightTiming`).
    func start() {
        let fadeOutStart = ScreenHighlightTiming.fadeOutStart(seconds: seconds)
        let opacity = CAKeyframeAnimation(keyPath: "opacity")
        opacity.values = [0, 1, 1, 0]
        opacity.keyTimes = [0, ScreenHighlightTiming.fadeInSeconds / seconds, fadeOutStart / seconds, 1].map { NSNumber(value: $0) }
        opacity.duration = seconds
        opacity.fillMode = .forwards
        opacity.isRemovedOnCompletion = false
        content.opacity = 0
        content.add(opacity, forKey: "life")
    }

    /// A clear: from wherever the fade is now down to nothing.
    func fadeOut(seconds: Double) {
        let current = content.presentation()?.opacity ?? content.opacity
        content.removeAnimation(forKey: "life")
        content.opacity = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = current
        fade.toValue = 0
        fade.duration = seconds
        content.add(fade, forKey: "clear")
    }
}
