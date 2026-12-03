//
//  NotchGeometry.swift
//  ClickyCore
//
//  Where the notch pill sits and how big it is. A display with a camera
//  housing (NSScreen.safeAreaInsets.top > 0) gets a pill that grows out of
//  the real notch: a "wing" on each side for the logo, the bot chips and
//  the status, and nothing at all drawn inside the notch widened by
//  `notchClearance` (the notch's rounded bottom corners would clip it). The
//  housing comes from the auxiliary top areas; when a screen reports the
//  inset without them, a centred notch `assumedNotchWidth` wide is assumed,
//  never the small centred pill, which a real notch would hide whole. Any
//  other display (the owner's ultrawide) gets a virtual notch flush with
//  the top edge. Collapsed beside a real notch the pill rests as exactly the
//  notch while there is nothing to say (`isResting`), and otherwise grows each
//  side only as far as its own content (`wingPlan`), never closer than
//  `menuBarItemGap` to the menu bar's items (`freeWidths`), so it may sit
//  off-centre. The expanded panel grows downward from the notch and stays
//  centred on it. Everything is in AppKit global points (y up); the panel
//  frame's top is always the screen's top edge, except `NotchContentSlots`,
//  which are pill-local (origin top-left, y down) like the SwiftUI drawing.
//  Pure CoreGraphics: the app passes in the NSScreen values.
//

import CoreGraphics
import Foundation

/// The NSScreen values the notch needs, copied out so this stays pure.
public struct NotchScreenMetrics: Equatable, Sendable {
    /// NSScreen.frame (AppKit global points).
    public var screenFrame: CGRect
    /// NSScreen.safeAreaInsets.top (0 without a camera housing).
    public var safeAreaTopInset: CGFloat
    /// NSScreen.auxiliaryTopLeftArea / auxiliaryTopRightArea: the menu bar
    /// space left and right of the housing (nil without one).
    public var auxiliaryTopLeftArea: CGRect?
    public var auxiliaryTopRightArea: CGRect?
    /// This display's menu bar height (frame top minus visible-frame top; 0 when it auto-hides).
    public var menuBarHeight: CGFloat

    public init(screenFrame: CGRect, safeAreaTopInset: CGFloat = 0, auxiliaryTopLeftArea: CGRect? = nil, auxiliaryTopRightArea: CGRect? = nil,
                menuBarHeight: CGFloat = 0) {
        self.screenFrame = screenFrame
        self.safeAreaTopInset = safeAreaTopInset
        self.menuBarHeight = menuBarHeight
        self.auxiliaryTopLeftArea = auxiliaryTopLeftArea
        self.auxiliaryTopRightArea = auxiliaryTopRightArea
    }

    /// These metrics as a MacBook with a centred camera notch `width` × `height` would report them: the top inset and,
    /// unless `includesAuxiliaryAreas` is off, the menu bar space left and right of it. For tests on a Mac without one.
    public func simulatingNotch(width: CGFloat, height: CGFloat, includesAuxiliaryAreas: Bool = true) -> NotchScreenMetrics {
        var simulated = self
        simulated.safeAreaTopInset = height
        simulated.menuBarHeight = height
        guard includesAuxiliaryAreas else {
            simulated.auxiliaryTopLeftArea = nil
            simulated.auxiliaryTopRightArea = nil
            return simulated
        }
        let sideWidth = max(0, (screenFrame.width - width) / 2)
        simulated.auxiliaryTopLeftArea = CGRect(x: screenFrame.minX, y: screenFrame.maxY - height, width: sideWidth, height: height)
        simulated.auxiliaryTopRightArea = CGRect(x: screenFrame.maxX - sideWidth, y: screenFrame.maxY - height, width: sideWidth, height: height)
        return simulated
    }

    /// "200x37" (the test default `test.notch.simulate`) as a notch size; nil for anything else ("", "off").
    public static func simulatedNotchSize(from text: String?) -> CGSize? {
        guard let parts = text?.lowercased().split(separator: "x"), parts.count == 2,
              let width = Double(parts[0].trimmingCharacters(in: .whitespaces)), let height = Double(parts[1].trimmingCharacters(in: .whitespaces)),
              width >= 40, width <= 600, height >= 10, height <= 80 else { return nil }
        return CGSize(width: width, height: height)
    }

    /// The test default `test.notch.simulateStatusItemsAt`: where the MacBook Air (1470 pt wide, notch 646…825)
    /// had its first three status items.
    public static let defaultSimulatedStatusItems = "869,917,951"
    /// The simulated status items' x values are on a screen this wide (the Air's), centred on the real one.
    public static let simulatedStatusItemsReferenceScreenWidth: CGFloat = 1470
    /// The width given to the last simulated status item (the others reach to the next one).
    public static let simulatedLastStatusItemWidth: CGFloat = 36

    /// "869,917,951" as status item frames (x and width only matter; y is the screen's top band), placed on
    /// `screenFrame` as they were on a `simulatedStatusItemsReferenceScreenWidth`-wide screen centred on it. Empty for "off".
    public static func simulatedStatusItemFrames(from text: String?, screenFrame: CGRect, height: CGFloat) -> [CGRect] {
        guard let text, text.lowercased() != "off" else { return [] }
        let referenceXs = text.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }.map { CGFloat($0) }.sorted()
        let shift = screenFrame.midX - simulatedStatusItemsReferenceScreenWidth / 2
        return referenceXs.enumerated().map { index, referenceX in
            let width = index + 1 < referenceXs.count ? referenceXs[index + 1] - referenceX : simulatedLastStatusItemWidth
            return CGRect(x: referenceX + shift, y: screenFrame.maxY - height, width: width, height: height)
        }
    }
}

/// The notch the pill is drawn around, on one screen.
public struct NotchLayout: Equatable, Sendable {
    /// The hardware notch, or the virtual one, in AppKit global points.
    public let notchRect: CGRect
    public let hasPhysicalNotch: Bool
    public let screenFrame: CGRect
    /// Logo / status wings beside a real notch, scaled to that notch.
    public let wingWidth: CGFloat
    /// The widest a wing may grow for the bot chips: half the free menu bar on the narrower side.
    public let maximumWingWidth: CGFloat
    /// Points from the notch's left / right edge to the nearest menu bar item on that side (an app menu or a status
    /// item), read from the on-screen window list; nil when not known (no limit beyond `maximumWingWidth`). A collapsed
    /// wing, its top flare included, stays `NotchGeometry.menuBarItemGap` short of it.
    public var freeWidthLeftOfNotch: CGFloat?
    public var freeWidthRightOfNotch: CGFloat?

    public init(notchRect: CGRect, hasPhysicalNotch: Bool, screenFrame: CGRect, wingWidth: CGFloat = NotchGeometry.physicalNotchWingWidth,
                maximumWingWidth: CGFloat = NotchGeometry.physicalNotchWingWidth * 2) {
        self.notchRect = notchRect
        self.hasPhysicalNotch = hasPhysicalNotch
        self.screenFrame = screenFrame
        self.wingWidth = wingWidth
        self.maximumWingWidth = max(wingWidth, maximumWingWidth)
    }

    /// This layout with the free menu bar widths beside the notch (`NotchGeometry.freeWidths`).
    public func withFreeWidths(left: CGFloat?, right: CGFloat?) -> NotchLayout {
        var limited = self
        limited.freeWidthLeftOfNotch = left
        limited.freeWidthRightOfNotch = right
        return limited
    }

    /// The height of the collapsed pill and of the expanded panel's header row.
    public var headerHeight: CGFloat { notchRect.height }

    /// Where nothing may be drawn (global points): the notch widened by the clearance on both sides and below. Nil without a notch.
    public var notchKeepOutRect: CGRect? {
        guard hasPhysicalNotch else { return nil }
        let clearance = NotchGeometry.notchClearance
        return CGRect(x: notchRect.minX - clearance, y: notchRect.minY - clearance, width: notchRect.width + 2 * clearance,
                      height: notchRect.height + clearance)
    }

    /// A sample layout for previews and renders.
    public static func sample(hasPhysicalNotch: Bool) -> NotchLayout {
        if hasPhysicalNotch {
            let screenFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
            return NotchGeometry.layout(for: NotchScreenMetrics(screenFrame: screenFrame, safeAreaTopInset: 32,
                                                                auxiliaryTopLeftArea: CGRect(x: 0, y: 950, width: 662, height: 32),
                                                                auxiliaryTopRightArea: CGRect(x: 850, y: 950, width: 662, height: 32)))
        }
        return NotchGeometry.layout(for: NotchScreenMetrics(screenFrame: CGRect(x: 0, y: 0, width: 3440, height: 1440)))
    }
}

public enum NotchGeometry {
    /// The drawn notch on a display without one.
    public static let virtualNotchSize = CGSize(width: 200, height: 32)
    /// Logo on the left wing, status on the right, around a real notch: the wing's width from the notch's edge
    /// (clearance, a status this wide, the outer padding).
    public static let physicalNotchWingWidth: CGFloat = notchClearance + wingStatusMinimumWidth + wingOuterPadding
    /// Nothing is drawn this close to a real notch, beside it or under it: its rounded bottom corners would clip it.
    public static let notchClearance: CGFloat = 8
    /// A screen with a top inset but no auxiliary areas: a centred notch this wide (real ones are 185–260 pt).
    public static let assumedNotchWidth: CGFloat = 220
    /// Between a wing's content and the pill's outer edge.
    public static let wingOuterPadding: CGFloat = 8
    /// The narrowest status beside a real notch.
    public static let wingStatusMinimumWidth: CGFloat = 64
    /// With nothing to report the wings only hold the logo, so the pill stays off the menu bar: the wing from the notch's edge.
    public static let idleWingWidth: CGFloat = notchClearance + logoFrameWidth + wingOuterPadding
    /// The small outward curves where the pill meets the screen's top edge
    /// (NotchShape), added on both sides of the body.
    public static let topFlareRadius: CGFloat = 6
    public static let collapsedBottomCornerRadius: CGFloat = 10
    public static let expandedBottomCornerRadius: CGFloat = 22

    // Expanded panel. NotchView lays its rows out at exactly these heights,
    // so the computed size and the drawn content always agree.
    public static let expandedBodyWidth: CGFloat = 380
    public static let maximumAgentRows = 4
    public static let expandedHorizontalPadding: CGFloat = 16
    public static let expandedTopPadding: CGFloat = 6
    public static let expandedBottomPadding: CGFloat = 14
    public static let sectionSpacing: CGFloat = 10
    public static let captionHeight: CGFloat = 54
    public static let agentRowHeight: CGFloat = 36
    public static let agentRowSpacing: CGFloat = 2
    public static let noAgentsLineHeight: CGFloat = 22
    public static let moreAgentsLineHeight: CGFloat = 16
    public static let actionsRowHeight: CGFloat = 28
    /// P7: the action task's step list card (one line each, plus padding).
    public static let maximumActionStepLines = 4
    public static let actionStepLineHeight: CGFloat = 15
    public static let actionStepsVerticalPadding: CGFloat = 12

    /// Height of the step list card for this many lines (0 lines: no card).
    public static func actionStepsHeight(lineCount: Int) -> CGFloat {
        let visibleLineCount = min(max(0, lineCount), maximumActionStepLines)
        return visibleLineCount == 0 ? 0 : CGFloat(visibleLineCount) * actionStepLineHeight + actionStepsVerticalPadding
    }

    /// The notch on this screen: the hardware one whenever the screen reports a top safe-area inset (from the
    /// auxiliary areas, or a centred `assumedNotchWidth` one without them), otherwise the virtual one.
    public static func layout(for metrics: NotchScreenMetrics) -> NotchLayout {
        let screenFrame = metrics.screenFrame
        if metrics.safeAreaTopInset > 0 {
            let notchHeight = metrics.safeAreaTopInset
            var notchRect = CGRect(x: screenFrame.midX - assumedNotchWidth / 2, y: screenFrame.maxY - notchHeight, width: assumedNotchWidth, height: notchHeight)
            if let leftArea = metrics.auxiliaryTopLeftArea, let rightArea = metrics.auxiliaryTopRightArea {
                // Only the widths are used: the housing is whatever the two
                // auxiliary areas leave uncovered in the middle of the top edge.
                let notchWidth = screenFrame.width - leftArea.width - rightArea.width
                if notchWidth > 0 {
                    notchRect = CGRect(x: screenFrame.minX + leftArea.width, y: screenFrame.maxY - notchHeight, width: notchWidth, height: notchHeight)
                }
            }
            // Never wider than half the free menu bar on the narrower side.
            let freeMenuBarWidth = min(notchRect.minX - screenFrame.minX, screenFrame.maxX - notchRect.maxX)
            let maximumWingWidth = max(0, freeMenuBarWidth * 0.5)
            return NotchLayout(notchRect: notchRect, hasPhysicalNotch: true, screenFrame: screenFrame,
                               wingWidth: min(physicalNotchWingWidth, maximumWingWidth), maximumWingWidth: maximumWingWidth)
        }
        // No notch: a virtual one in proportion to the display, as tall as its menu bar.
        let size = virtualNotchSize(screenWidth: screenFrame.width, menuBarHeight: metrics.menuBarHeight)
        let notchRect = CGRect(x: screenFrame.midX - size.width / 2, y: screenFrame.maxY - size.height, width: size.width, height: size.height)
        return NotchLayout(notchRect: notchRect, hasPhysicalNotch: false, screenFrame: screenFrame)
    }

    /// 12 % of the display's width (160–260 pt), as tall as its menu bar (24–40 pt; 32 when the bar auto-hides).
    public static func virtualNotchSize(screenWidth: CGFloat, menuBarHeight: CGFloat) -> CGSize {
        let width = min(max(screenWidth * 0.06, 116), 170)
        let height = menuBarHeight > 0 ? min(max(menuBarHeight - 4, 24), 30) : 28
        return CGSize(width: width.rounded(), height: height.rounded())
    }

    // The bot chips that are always on the collapsed pill: one per lane with bots in it
    // (needs you, failed, working, ready), a coloured dot and a number.
    public static let botChipWidth: CGFloat = 24
    public static let botChipSpacing: CGFloat = 3
    /// Between the logo and the chips beside a real notch, and between the status and the chips on a virtual one.
    public static let botChipsLeadingGap: CGFloat = 4
    /// After the chips, before the wing's or the pill's edge.
    public static let botChipsTrailingPadding: CGFloat = 8

    /// The width of `chipCount` chips side by side (0 for none).
    public static func botChipsWidth(chipCount: Int) -> CGFloat {
        // Every lane but done has a chip.
        let visibleChipCount = min(max(0, chipCount), NotchBotLane.allCases.count - 1)
        guard visibleChipCount > 0 else { return 0 }
        return CGFloat(visibleChipCount) * botChipWidth + CGFloat(visibleChipCount - 1) * botChipSpacing
    }

    /// One wing beside a real notch, measured from the notch's edge: the clearance, the content, the outer padding.
    /// Slim while idle (only the logo), wide enough for the status otherwise. With bot chips the left wing holds the
    /// logo and the chips, and both wings grow to match so the pill stays centred on the notch. Never wider than the
    /// layout allows; chips that don't fit are trimmed (`fittedChips`).
    public static func collapsedWingWidth(layout: NotchLayout, isIdle: Bool, botChipCount: Int = 0) -> CGFloat {
        if isIdle { return min(idleWingWidth, layout.maximumWingWidth) }
        var contentWidth = max(logoFrameWidth, wingStatusMinimumWidth)
        if botChipCount > 0 {
            contentWidth = max(contentWidth, logoFrameWidth + botChipsLeadingGap + botChipsWidth(chipCount: botChipCount))
        }
        return min(notchClearance + contentWidth + wingOuterPadding, layout.maximumWingWidth)
    }

    /// How many lane chips fit in `availableWidth`, and whether a "+N" chip stands for the rest (it takes a chip's place).
    public static func fittedChips(chipCount: Int, availableWidth: CGFloat) -> (visibleCount: Int, hasOverflowChip: Bool) {
        let chipCount = min(max(0, chipCount), NotchBotLane.allCases.count - 1)
        if botChipsWidth(chipCount: chipCount) <= availableWidth + 0.001 { return (chipCount, false) }
        var visibleCount = chipCount - 1
        while visibleCount > 0 && botChipsWidth(chipCount: visibleCount + 1) > availableWidth + 0.001 { visibleCount -= 1 }
        return botChipsWidth(chipCount: 1) <= availableWidth + 0.001 ? (visibleCount, true) : (0, false)
    }

    /// Nothing to show beside the logo: no status, no helpers orbiting it, no bot working, failed or waiting.
    public static func isIdle(_ content: NotchContent) -> Bool {
        content.phase == .idle && content.statusText.isEmpty && content.orbitingAgentIDs.isEmpty && content.botTally.isEmpty
    }

    // MARK: - Beside a camera notch: resting, or growing only as far as there is something to say

    /// The hardware notch's own bottom corners (the collapsed pill's outer corners beside it use the same radius).
    public static let hardwareNotchCornerRadius: CGFloat = 9
    /// A collapsed wing (and its flare) ends at least this far from the nearest menu bar item.
    public static let menuBarItemGap: CGFloat = 6
    /// The right wing's status is measured at this many points a character (11.5 pt semibold rounded is ~5.5–6.5).
    public static let statusCharacterWidth: CGFloat = 6.6
    /// A shortened status keeps at least this many characters before its "…"; shorter, the right wing is dropped.
    public static let minimumStatusCharacters = 3
    /// "Needs you" / "failed" in the collapsed pill beside a notch: a line this tall inside the left wing's bottom edge.
    public static let urgencyUnderlineHeight: CGFloat = 2

    /// Beside a camera notch, collapsed, with nothing to say: the pill is exactly the notch (invisible on the hardware).
    /// Ready or asleep bots don't count (their chips are for the expanded panel); a bot that needs you, failed or is
    /// working does, and so do the companion's phase, its own status, and orbiting helpers.
    public static func isResting(_ content: NotchContent) -> Bool {
        content.phase == .idle && content.wingStatusText.isEmpty && content.orbitingAgentIDs.isEmpty
            && content.botTally.needsYou == 0 && content.botTally.failed == 0 && content.botTally.working == 0
    }

    /// The free menu bar beside a notch (AppKit/CG global x; the two share x): to the right, up to the nearest status
    /// item that starts at or after the notch's right edge; to the left, back to the furthest-right status item that ends
    /// at or before its left edge, or the front app's menus (`appMenuMaxX`), whichever is nearer. Nil: nothing found there.
    public static func freeWidths(notchRect: CGRect, statusItemFrames: [CGRect], appMenuMaxX: CGFloat? = nil)
        -> (left: CGFloat?, right: CGFloat?, nearestRightItem: CGRect?) {
        let nearestRightItem = statusItemFrames.filter { $0.minX >= notchRect.maxX - 0.5 }.min { $0.minX < $1.minX }
        let leftItemEdges = statusItemFrames.filter { $0.maxX <= notchRect.minX + 0.5 }.map(\.maxX) + (appMenuMaxX.map { [$0] } ?? [])
        let nearestLeftEdge = leftItemEdges.filter { $0 <= notchRect.minX + 0.5 }.max()
        return (nearestLeftEdge.map { max(0, notchRect.minX - $0) }, nearestRightItem.map { max(0, $0.minX - notchRect.maxX) }, nearestRightItem)
    }

    /// The status's width as the right wing measures it.
    public static func estimatedStatusWidth(_ text: String) -> CGFloat { CGFloat(text.count) * statusCharacterWidth }

    /// The status as it fits in `availableWidth`: whole, or cut at the tail with "…" down to `minimumStatusCharacters`;
    /// nil when even that doesn't fit (the right wing is dropped and the spinning logo carries it).
    public static func fittedStatusText(_ text: String, availableWidth: CGFloat) -> String? {
        guard !text.isEmpty else { return nil }
        if estimatedStatusWidth(text) <= availableWidth + 0.001 { return text }
        let keptCount = Int(((availableWidth + 0.001) / statusCharacterWidth).rounded(.down)) - 1
        guard keptCount >= minimumStatusCharacters else { return nil }
        var kept = String(text.prefix(keptCount))
        while kept.last?.isWhitespace == true { kept.removeLast() }
        return kept.count >= minimumStatusCharacters ? kept + "…" : nil
    }

    /// The widest a collapsed wing's black body may be on one side: half the menu bar's free side, and short of the
    /// nearest menu bar item by the gap and the wing's top flare.
    static func collapsedWingLimit(layout: NotchLayout, freeWidth: CGFloat?) -> CGFloat {
        let itemLimit = freeWidth.map { max(0, $0 - menuBarItemGap - topFlareRadius) } ?? .greatestFiniteMagnitude
        return min(layout.maximumWingWidth, itemLimit)
    }

    /// The collapsed pill beside a camera notch: how far each side grows past the notch, and what it holds.
    public static func wingPlan(content: NotchContent, layout: NotchLayout) -> NotchWingPlan {
        var plan = NotchWingPlan(isResting: isResting(content))
        guard !plan.isResting else { return plan }
        // Left: the logo, then the chips of the lanes that aren't "ready" (needs you, failed, working).
        let leftLimit = collapsedWingLimit(layout: layout, freeWidth: layout.freeWidthLeftOfNotch)
        let logoWingWidth = notchClearance + logoFrameWidth + wingOuterPadding
        if logoWingWidth <= leftLimit + 0.001 {
            let chipCount = content.botTally.chips.filter { $0.lane != .ready }.count
            let fitted = chipCount > 0
                ? fittedChips(chipCount: chipCount, availableWidth: max(0, leftLimit - logoWingWidth - botChipsLeadingGap))
                : (visibleCount: 0, hasOverflowChip: false)
            let drawnChipCount = fitted.visibleCount + (fitted.hasOverflowChip ? 1 : 0)
            plan.leftWingWidth = logoWingWidth + (drawnChipCount > 0 ? botChipsLeadingGap + botChipsWidth(chipCount: drawnChipCount) : 0)
            plan.visibleChipCount = fitted.visibleCount
            plan.hasOverflowChip = fitted.hasOverflowChip
        }
        // Right: the companion's status only, shortened to fit before the first status item, or no wing at all.
        let rightLimit = collapsedWingLimit(layout: layout, freeWidth: layout.freeWidthRightOfNotch)
        let statusPadding = notchClearance + wingOuterPadding
        if let fittedStatus = fittedStatusText(content.wingStatusText, availableWidth: rightLimit - statusPadding) {
            plan.statusText = fittedStatus
            plan.rightWingWidth = statusPadding + estimatedStatusWidth(fittedStatus)
        }
        plan.leftFlare = plan.leftWingWidth > 0 ? topFlareRadius : 0
        plan.rightFlare = plan.rightWingWidth > 0 ? topFlareRadius : 0
        return plan
    }

    /// The collapsed pill beside a notch, flares included: the notch plus whatever each side grows.
    public static func collapsedNotchedSize(plan: NotchWingPlan, layout: NotchLayout) -> CGSize {
        CGSize(width: plan.leftFlare + plan.leftWingWidth + layout.notchRect.width + plan.rightWingWidth + plan.rightFlare,
               height: layout.notchRect.height)
    }

    /// Its panel frame: starts where the left wing's flare does, so the notch sits exactly over the hardware one.
    public static func collapsedNotchedPanelFrame(plan: NotchWingPlan, layout: NotchLayout) -> CGRect {
        let size = collapsedNotchedSize(plan: plan, layout: layout)
        let screenFrame = layout.screenFrame
        var originX = layout.notchRect.minX - plan.leftWingWidth - plan.leftFlare
        originX = min(max(originX, screenFrame.minX), screenFrame.maxX - size.width)
        return CGRect(x: originX, y: screenFrame.maxY - size.height, width: size.width, height: size.height)
    }

    /// The panel's frame for this content: the collapsed pill beside a notch grows from it (possibly off-centre),
    /// anything else is centred on the notch (`panelFrame(layout:size:)`).
    public static func panelFrame(content: NotchContent, layout: NotchLayout, isExpanded: Bool) -> CGRect {
        if layout.hasPhysicalNotch && !isExpanded {
            return collapsedNotchedPanelFrame(plan: wingPlan(content: content, layout: layout), layout: layout)
        }
        return panelFrame(layout: layout, size: pillSize(content: content, layout: layout, isExpanded: isExpanded))
    }

    /// The pill's size for this content (the panel is sized the same way).
    public static func pillSize(content: NotchContent, layout: NotchLayout, isExpanded: Bool) -> CGSize {
        guard isExpanded else {
            if layout.hasPhysicalNotch { return collapsedNotchedSize(plan: wingPlan(content: content, layout: layout), layout: layout) }
            return collapsedSize(layout: layout, isIdle: isIdle(content), botChipCount: content.botTally.chips.count)
        }
        return expandedSize(layout: layout, agentRowCount: content.agentRows.count, hasMoreAgentsLine: content.hiddenAgentCount > 0,
                            hasCaption: content.captionText != nil, actionStepLineCount: content.actionStepLines.count,
                            botRowCount: content.botLines.count, hasMoreBotsLine: content.hiddenBotCount > 0, botChipCount: content.botTally.chips.count)
    }

    /// The logo's frame (NotchLogoView.frameDiameter), for the wing maths.
    public static let logoFrameWidth: CGFloat = 26

    /// The black body of the collapsed pill (without the top flares). A virtual notch grows on the
    /// right by the width of the bot chips, so the logo and status keep their places.
    public static func collapsedBodySize(layout: NotchLayout, isIdle: Bool = false, botChipCount: Int = 0) -> CGSize {
        let bodyWidth: CGFloat
        if layout.hasPhysicalNotch {
            bodyWidth = layout.notchRect.width + 2 * collapsedWingWidth(layout: layout, isIdle: isIdle, botChipCount: botChipCount)
        } else {
            let chipsWidth = botChipsWidth(chipCount: botChipCount)
            bodyWidth = layout.notchRect.width + (chipsWidth > 0 ? chipsWidth + botChipsLeadingGap : 0)
        }
        return CGSize(width: bodyWidth, height: layout.notchRect.height)
    }

    /// The collapsed pill including its flares (the panel's collapsed size).
    public static func collapsedSize(layout: NotchLayout, isIdle: Bool = false, botChipCount: Int = 0) -> CGSize {
        let bodySize = collapsedBodySize(layout: layout, isIdle: isIdle, botChipCount: botChipCount)
        return CGSize(width: bodySize.width + 2 * topFlareRadius, height: bodySize.height)
    }

    /// Height of the agents section for this many rows (0 rows: the "No agents" line).
    public static func agentsSectionHeight(agentRowCount: Int, hasMoreAgentsLine: Bool) -> CGFloat {
        let visibleRowCount = min(max(0, agentRowCount), maximumAgentRows)
        let rowsHeight = visibleRowCount == 0
            ? noAgentsLineHeight
            : CGFloat(visibleRowCount) * agentRowHeight + CGFloat(visibleRowCount - 1) * agentRowSpacing
        return rowsHeight + (hasMoreAgentsLine ? moreAgentsLineHeight : 0)
    }

    // The bots section: one row per bot (face, name, one line, one button or the time),
    // most urgent first, at most NotchBots.maximumRows, plus a "+N more on Home" line.
    public static let botRowHeight: CGFloat = 42
    public static let botRowSpacing: CGFloat = 4
    public static let moreBotsLineHeight: CGFloat = 16

    /// Height of the bots section for this many rows (0 rows: no section).
    public static func botsSectionHeight(botRowCount: Int, hasMoreBotsLine: Bool) -> CGFloat {
        let visibleRowCount = min(max(0, botRowCount), NotchBots.maximumRows)
        guard visibleRowCount > 0 else { return 0 }
        return CGFloat(visibleRowCount) * botRowHeight + CGFloat(visibleRowCount - 1) * botRowSpacing
            + (hasMoreBotsLine ? moreBotsLineHeight : 0)
    }

    /// With bots on the board and no helper agents, the "No agents running" line is left out:
    /// the bots already say what's going on.
    public static func showsAgentsSection(agentRowCount: Int, botRowCount: Int) -> Bool {
        agentRowCount > 0 || botRowCount == 0
    }

    // The expanded header beside a real notch: one side each for the logo and title, and the chips.
    /// The narrowest a header side's content may be (logo, gap, "thinking…").
    public static let expandedHeaderSideMinimumContentWidth: CGFloat = 88
    public static let expandedHeaderLogoTitleSpacing: CGFloat = 6

    /// The widest a header side's content may be beside this notch, so the body stays on the screen's free menu bar.
    static func expandedHeaderSideMaximumContentWidth(layout: NotchLayout) -> CGFloat {
        max(0, layout.maximumWingWidth * 2 - notchClearance - expandedHorizontalPadding)
    }

    /// The header side's content width before the body's minimum width is applied: room for the logo and title,
    /// or for every chip, whichever is wider, within the screen's limit.
    static func expandedHeaderSideContentWidth(layout: NotchLayout, botChipCount: Int) -> CGFloat {
        let wanted = max(expandedHeaderSideMinimumContentWidth, botChipsWidth(chipCount: botChipCount))
        return min(wanted, expandedHeaderSideMaximumContentWidth(layout: layout))
    }

    /// The expanded body's width (without the flares). Beside a real notch: max(380, notch + 2 × side + 2 × clearance).
    public static func expandedBodyWidth(layout: NotchLayout, botChipCount: Int = 0) -> CGFloat {
        guard layout.hasPhysicalNotch else { return max(expandedBodyWidth, collapsedBodySize(layout: layout).width) }
        let side = expandedHeaderSideContentWidth(layout: layout, botChipCount: botChipCount) + expandedHorizontalPadding
        return max(expandedBodyWidth, layout.notchRect.width + 2 * side + 2 * notchClearance)
    }

    /// The gap between the header row and the first row under it: beside a real notch, the clearance below the notch.
    public static func expandedTopPadding(layout: NotchLayout) -> CGFloat {
        layout.hasPhysicalNotch ? max(expandedTopPadding, notchClearance) : expandedTopPadding
    }

    /// The expanded panel including its flares: header, the bots, optional caption,
    /// action steps, agent rows (at most 4, plus a "+N more" line), the actions row.
    public static func expandedSize(layout: NotchLayout, agentRowCount: Int, hasMoreAgentsLine: Bool, hasCaption: Bool, actionStepLineCount: Int = 0,
                                    botRowCount: Int = 0, hasMoreBotsLine: Bool = false, botChipCount: Int = 0) -> CGSize {
        let bodyWidth = expandedBodyWidth(layout: layout, botChipCount: botChipCount)
        var height = layout.headerHeight + expandedTopPadding(layout: layout)
        if botRowCount > 0 { height += botsSectionHeight(botRowCount: botRowCount, hasMoreBotsLine: hasMoreBotsLine) + sectionSpacing }
        if hasCaption { height += captionHeight + sectionSpacing }
        if actionStepLineCount > 0 { height += actionStepsHeight(lineCount: actionStepLineCount) + sectionSpacing }
        if showsAgentsSection(agentRowCount: agentRowCount, botRowCount: botRowCount) {
            height += agentsSectionHeight(agentRowCount: agentRowCount, hasMoreAgentsLine: hasMoreAgentsLine) + sectionSpacing
        }
        height += actionsRowHeight + expandedBottomPadding
        return CGSize(width: bodyWidth + 2 * topFlareRadius, height: height)
    }

    /// The panel frame for a pill of `size`: top flush with the screen's top
    /// edge, centred on the notch, nudged sideways only if it would leave the screen.
    public static func panelFrame(layout: NotchLayout, size: CGSize) -> CGRect {
        let screenFrame = layout.screenFrame
        let width = min(size.width, screenFrame.width)
        let height = min(size.height, screenFrame.height)
        var originX = layout.notchRect.midX - width / 2
        originX = min(max(originX, screenFrame.minX), screenFrame.maxX - width)
        return CGRect(x: originX, y: screenFrame.maxY - height, width: width, height: height)
    }

    /// While the pill shrinks, the panel keeps the bigger of the two sizes
    /// until the spring has finished, so the shrinking pill is never clipped.
    public static func unionSize(_ first: CGSize, _ second: CGSize) -> CGSize {
        CGSize(width: max(first.width, second.width), height: max(first.height, second.height))
    }

    // MARK: - Content slots

    /// Where the pill's content goes (pill-local points: origin at the pill's top-left including the flares, y down,
    /// the way NotchView draws). NotchView draws each piece in its slot and clips it there, so these rects are exactly
    /// what can show. Beside a real notch nothing may touch `notchKeepOutRect`.
    public static func contentSlots(content: NotchContent, layout: NotchLayout, isExpanded: Bool) -> NotchContentSlots {
        let pillSize = pillSize(content: content, layout: layout, isExpanded: isExpanded)
        let panelFrame = panelFrame(content: content, layout: layout, isExpanded: isExpanded)
        let chipCount = content.botTally.chips.count
        var slots = NotchContentSlots(pillSize: pillSize, panelFrame: panelFrame)
        slots.visibleChipCount = chipCount
        let headerHeight = layout.headerHeight
        let horizontalInset = expandedHorizontalPadding + topFlareRadius

        guard layout.hasPhysicalNotch else {
            if isExpanded {
                slots.header = CGRect(x: horizontalInset, y: 0, width: pillSize.width - 2 * horizontalInset, height: headerHeight)
                let bodyTop = headerHeight + expandedTopPadding
                slots.body = CGRect(x: horizontalInset, y: bodyTop, width: pillSize.width - 2 * horizontalInset,
                                    height: max(0, pillSize.height - bodyTop - expandedBottomPadding))
            } else {
                slots.header = CGRect(x: topFlareRadius, y: 0, width: pillSize.width - 2 * topFlareRadius, height: headerHeight)
            }
            return slots
        }

        // The notch in pill-local points (the panel's top is the screen's top edge).
        let localNotch = CGRect(x: layout.notchRect.minX - panelFrame.minX, y: 0, width: layout.notchRect.width, height: layout.notchRect.height)
        slots.notchRect = localNotch
        slots.notchKeepOutRect = CGRect(x: localNotch.minX - notchClearance, y: -notchClearance, width: localNotch.width + 2 * notchClearance,
                                        height: localNotch.height + 2 * notchClearance)
        let leftEdge = localNotch.minX - notchClearance
        let rightEdge = localNotch.maxX + notchClearance

        if isExpanded {
            // One side each of the notch, as wide as the body leaves them.
            let bodyWidth = pillSize.width - 2 * topFlareRadius
            let sideContentWidth = max(0, (bodyWidth - localNotch.width - 2 * notchClearance) / 2 - expandedHorizontalPadding)
            slots.headerLeft = CGRect(x: leftEdge - sideContentWidth, y: 0, width: sideContentWidth, height: headerHeight)
            slots.headerRight = CGRect(x: rightEdge, y: 0, width: sideContentWidth, height: headerHeight)
            if !content.botTally.isEmpty {
                let fitted = fittedChips(chipCount: chipCount, availableWidth: sideContentWidth)
                slots.visibleChipCount = fitted.visibleCount
                slots.hasOverflowChip = fitted.hasOverflowChip
            }
            let bodyTop = headerHeight + expandedTopPadding(layout: layout)
            slots.body = CGRect(x: horizontalInset, y: bodyTop, width: pillSize.width - 2 * horizontalInset,
                                height: max(0, pillSize.height - bodyTop - expandedBottomPadding))
        } else {
            // Each side only as wide as its own content: no wing (nil) where there is nothing to show.
            let plan = wingPlan(content: content, layout: layout)
            slots.isResting = plan.isResting
            slots.wingStatusText = plan.statusText
            slots.drawsReadyChip = false
            slots.leftFlare = plan.leftFlare
            slots.rightFlare = plan.rightFlare
            let leftContentWidth = plan.leftWingWidth - notchClearance - wingOuterPadding
            if plan.leftWingWidth > 0 {
                slots.leftWing = CGRect(x: leftEdge - leftContentWidth, y: 0, width: leftContentWidth, height: headerHeight)
            }
            let rightContentWidth = plan.rightWingWidth - notchClearance - wingOuterPadding
            if plan.rightWingWidth > 0 {
                slots.rightWing = CGRect(x: rightEdge, y: 0, width: rightContentWidth, height: headerHeight)
            }
            slots.visibleChipCount = plan.visibleChipCount
            slots.hasOverflowChip = plan.hasOverflowChip
        }
        return slots
    }
}

/// The collapsed pill beside a camera notch (NotchGeometry.wingPlan): each width is the black body past the notch's
/// edge on that side (clearance + content + outer padding; 0 = no wing), the flare is outside it.
public struct NotchWingPlan: Equatable, Sendable {
    public var isResting: Bool
    public var leftWingWidth: CGFloat = 0
    public var rightWingWidth: CGFloat = 0
    public var leftFlare: CGFloat = 0
    public var rightFlare: CGFloat = 0
    /// The non-ready chips drawn in the left wing, and whether a "+N" chip stands for the rest.
    public var visibleChipCount = 0
    public var hasOverflowChip = false
    /// The right wing's words, shortened to fit ("" for no right wing).
    public var statusText = ""

    public init(isResting: Bool) {
        self.isResting = isResting
    }
}

/// The content slots of one pill (NotchGeometry.contentSlots), pill-local: origin top-left including the flares, y down.
public struct NotchContentSlots: Equatable, Sendable {
    public var pillSize: CGSize
    /// The panel's frame in AppKit global points.
    public var panelFrame: CGRect
    /// The hardware notch, and the notch widened by the clearance (nil without one).
    public var notchRect: CGRect?
    public var notchKeepOutRect: CGRect?
    /// Collapsed beside a notch: the logo and chips on the left, the status on the right (nil while idle).
    public var leftWing: CGRect?
    public var rightWing: CGRect?
    /// Expanded beside a notch: logo and title on the left, chips or the running count on the right.
    public var headerLeft: CGRect?
    public var headerRight: CGRect?
    /// Without a notch: the whole header row (collapsed: the pill's body).
    public var header: CGRect?
    /// Expanded: every row under the header.
    public var body: CGRect?
    /// How many lane chips are drawn, and whether a "+N" chip stands for the rest.
    public var visibleChipCount = 0
    public var hasOverflowChip = false
    /// False for the collapsed pill beside a notch: the "ready" chip is left out (and out of the "+N").
    public var drawsReadyChip = true
    /// Collapsed beside a notch: nothing to say, the pill is exactly the notch.
    public var isResting = false
    /// Collapsed beside a notch: the status as the right wing draws it (shortened to fit; "" for no right wing).
    public var wingStatusText = ""
    /// Collapsed beside a notch: the top flares drawn on each side (0 where there is no wing).
    public var leftFlare: CGFloat = 0
    public var rightFlare: CGFloat = 0

    public init(pillSize: CGSize, panelFrame: CGRect) {
        self.pillSize = pillSize
        self.panelFrame = panelFrame
    }

    /// Every slot by name.
    public var namedSlots: [(name: String, rect: CGRect)] {
        [("leftWing", leftWing), ("rightWing", rightWing), ("headerLeft", headerLeft), ("headerRight", headerRight), ("header", header), ("body", body)]
            .compactMap { name, rect in rect.map { (name, $0) } }
    }

    /// True when any slot reaches into the notch widened by the clearance (touching its edge doesn't count).
    public var overlapsNotch: Bool {
        guard let notchKeepOutRect else { return false }
        return namedSlots.contains { slot in
            let overlap = slot.rect.intersection(notchKeepOutRect)
            return !overlap.isNull && overlap.width > 0.001 && overlap.height > 0.001
        }
    }

    /// The lane chips actually drawn (the first `visibleChipCount`), and how many bots the "+N" chip stands for.
    public func drawnChips(of tally: NotchBotTally) -> (chips: [NotchBotChip], overflowBotCount: Int) {
        let chips = drawsReadyChip ? tally.chips : tally.chips.filter { $0.lane != .ready }
        let shown = Array(chips.prefix(visibleChipCount))
        let overflow = hasOverflowChip ? chips.dropFirst(visibleChipCount).reduce(0) { $0 + $1.count } : 0
        return (shown, overflow)
    }
}
