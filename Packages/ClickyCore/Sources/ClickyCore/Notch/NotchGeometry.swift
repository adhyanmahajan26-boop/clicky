//
//  NotchGeometry.swift
//  ClickyCore
//
//  Where the notch pill sits and how big it is. A display with a camera
//  housing (NSScreen.safeAreaInsets.top > 0) gets "a face in the notch":
//  collapsed, one pure black island exactly the notch's height, the notch
//  plus a 40 pt wing on each side (`islandPlan`): a live bot face in the
//  left wing beside the camera (`NotchFaceChoice`), one count chip in the
//  right wing (dropped when a status item is too close), nothing below the
//  notch's bottom edge. The housing comes
//  from the auxiliary top areas; when a screen reports the inset without
//  them, a centred notch `assumedNotchWidth` wide is assumed. Any other
//  display (the owner's ultrawide) gets a virtual notch flush with the top
//  edge. The expanded panel grows downward from the notch, centred on it, so
//  the collapsed island sits in its top band. Everything is in AppKit global
//  points (y up); the panel frame's top is always the screen's top edge,
//  except `NotchContentSlots` and `NotchIslandPlan`, which are pill-local
//  (origin top-left, y down) like the SwiftUI drawing.
//  Pure CoreGraphics: the app passes in the NSScreen values.
//

import CoreGraphics
import CoreText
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
    /// Beside a camera notch: the free menu bar from the notch's right edge to the leftmost status item right of it
    /// (the app reads it from the window list it already reads for full screen; nil when unknown: no limit).
    public var freeWidthRightOfNotch: CGFloat?

    public init(notchRect: CGRect, hasPhysicalNotch: Bool, screenFrame: CGRect, wingWidth: CGFloat = NotchGeometry.physicalNotchWingWidth,
                maximumWingWidth: CGFloat = NotchGeometry.physicalNotchWingWidth * 2) {
        self.notchRect = notchRect
        self.hasPhysicalNotch = hasPhysicalNotch
        self.screenFrame = screenFrame
        self.wingWidth = wingWidth
        self.maximumWingWidth = max(wingWidth, maximumWingWidth)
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

    // MARK: - Beside a camera notch: a face in the notch

    /// The hardware notch's own bottom corners (the simulation paints the notch with this radius).
    public static let hardwareNotchCornerRadius: CGFloat = 9
    /// The island's two outer bottom corners, rounded like the notch's own, so it reads as a wider notch.
    public static let islandBottomCornerRadius: CGFloat = 10
    /// The left wing: outer padding, the bot's face, the gap to the notch's edge.
    public static let islandWingOuterPadding: CGFloat = 8
    public static let islandFaceSize: CGFloat = 24
    public static let islandFaceToNotchGap: CGFloat = 8
    /// Both wings' width (40): the right wing mirrors the left so the island stays centred on the camera.
    public static let islandWingWidth: CGFloat = islandWingOuterPadding + islandFaceSize + islandFaceToNotchGap
    /// The right wing's chip needs this much padding on each side (so the chip needs 24 + 2 × 6).
    public static let islandChipSidePadding: CGFloat = 6
    public static let islandChipHeight: CGFloat = 16
    /// The right wing keeps this far from the nearest menu bar status item.
    public static let islandStatusItemGap: CGFloat = 4

    /// Nothing to say beyond the resting face: no phase, no own status, no helpers, no bot needing you, failed or working
    /// (ready bots are the resting count). Reported by `notchStatus`.
    public static func isResting(_ content: NotchContent) -> Bool {
        content.phase == .idle && content.wingStatusText.isEmpty && content.orbitingAgentIDs.isEmpty
            && content.botTally.needsYou == 0 && content.botTally.failed == 0 && content.botTally.working == 0
    }

    /// The right wing's width for this layout: `islandWingWidth`, cut to the free menu bar right of the notch minus
    /// `islandStatusItemGap`; 0 when the chip (24 + 2 × 6) no longer fits there.
    public static func islandRightWingWidth(freeWidthRightOfNotch: CGFloat?) -> CGFloat {
        var width = islandWingWidth
        if let freeWidthRightOfNotch { width = min(width, freeWidthRightOfNotch - islandStatusItemGap) }
        return width + 0.001 >= botChipWidth + 2 * islandChipSidePadding ? width : 0
    }

    /// The collapsed island beside a camera notch: one black shape exactly the notch's height, from the notch's left
    /// edge minus the face wing to its right edge plus the count wing. Rects are pill-local (origin at the island's
    /// top-left, y down). Nothing is drawn below the notch's bottom edge.
    public static func islandPlan(content: NotchContent, layout: NotchLayout) -> NotchIslandPlan {
        let notch = layout.notchRect
        let height = notch.height
        let chip = NotchFaceChoice.chip(for: content.botTally)
        let rightWingWidth = chip == nil ? 0 : islandRightWingWidth(freeWidthRightOfNotch: layout.freeWidthRightOfNotch)
        let leftWingWidth = islandWingWidth
        var plan = NotchIslandPlan(size: CGSize(width: leftWingWidth + notch.width + rightWingWidth, height: height),
                                   leftWingWidth: leftWingWidth, rightWingWidth: rightWingWidth,
                                   notchRect: CGRect(x: leftWingWidth, y: 0, width: notch.width, height: height),
                                   face: CGRect(x: islandWingOuterPadding, y: (height - islandFaceSize) / 2, width: islandFaceSize, height: islandFaceSize),
                                   faceChoice: NotchFaceChoice.choose(for: content))
        if rightWingWidth > 0, let chip {
            plan.chip = chip
            plan.chipRect = CGRect(x: leftWingWidth + notch.width + (rightWingWidth - botChipWidth) / 2, y: (height - islandChipHeight) / 2,
                                   width: botChipWidth, height: islandChipHeight)
        }
        return plan
    }

    /// The collapsed island's panel frame: flush with the screen's top, exactly the notch's height, from
    /// notch.minX − left wing to notch.maxX + right wing.
    public static func collapsedNotchedPanelFrame(plan: NotchIslandPlan, layout: NotchLayout) -> CGRect {
        let screenFrame = layout.screenFrame
        var originX = layout.notchRect.minX - plan.leftWingWidth
        originX = min(max(originX, screenFrame.minX), screenFrame.maxX - plan.size.width)
        return CGRect(x: originX, y: screenFrame.maxY - plan.size.height, width: plan.size.width, height: plan.size.height)
    }

    /// The panel's frame for this content: the collapsed pill beside a notch grows from it (possibly off-centre),
    /// anything else is centred on the notch (`panelFrame(layout:size:)`).
    public static func panelFrame(content: NotchContent, layout: NotchLayout, isExpanded: Bool) -> CGRect {
        if layout.hasPhysicalNotch && !isExpanded {
            return collapsedNotchedPanelFrame(plan: islandPlan(content: content, layout: layout), layout: layout)
        }
        return panelFrame(layout: layout, size: pillSize(content: content, layout: layout, isExpanded: isExpanded))
    }

    /// The pill's size for this content (the panel is sized the same way).
    public static func pillSize(content: NotchContent, layout: NotchLayout, isExpanded: Bool) -> CGSize {
        guard isExpanded else {
            if layout.hasPhysicalNotch { return islandPlan(content: content, layout: layout).size }
            return collapsedSize(layout: layout, isIdle: isIdle(content), botChipCount: content.botTally.chips.count)
        }
        return expandedSize(layout: layout, agentRowCount: content.agentRows.count, hasMoreAgentsLine: content.hiddenAgentCount > 0,
                            hasCaption: content.captionText != nil, actionStepLineCount: content.actionStepLines.count,
                            botRowCount: content.botLines.count, hasMoreBotsLine: content.hiddenBotCount > 0, botChipCount: content.botTally.chips.count)
    }

    /// The logo's frame (NotchLogoView.frameDiameter) on a plain screen and in the expanded header.
    public static let logoFrameWidth: CGFloat = 26

    /// The black body of the collapsed pill (without the top flares). A virtual notch grows on the
    /// right by the width of the bot chips, so the logo and status keep their places. Beside a camera notch it is the
    /// island: the notch with the face wing on the left and, with bots on, the count wing on the right, the notch's height.
    public static func collapsedBodySize(layout: NotchLayout, isIdle: Bool = false, botChipCount: Int = 0) -> CGSize {
        let bodyWidth: CGFloat
        if layout.hasPhysicalNotch {
            let rightWing = botChipCount > 0 ? islandRightWingWidth(freeWidthRightOfNotch: layout.freeWidthRightOfNotch) : 0
            return CGSize(width: islandWingWidth + layout.notchRect.width + rightWing, height: layout.notchRect.height)
        } else {
            let chipsWidth = botChipsWidth(chipCount: botChipCount)
            bodyWidth = layout.notchRect.width + (chipsWidth > 0 ? chipsWidth + botChipsLeadingGap : 0)
        }
        return CGSize(width: bodyWidth, height: layout.notchRect.height)
    }

    /// The collapsed pill including its flares (the panel's collapsed size; the drop beside a camera notch has none).
    public static func collapsedSize(layout: NotchLayout, isIdle: Bool = false, botChipCount: Int = 0) -> CGSize {
        let bodySize = collapsedBodySize(layout: layout, isIdle: isIdle, botChipCount: botChipCount)
        if layout.hasPhysicalNotch { return bodySize }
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

    /// The gap between the header row and the first row under it.
    public static func expandedTopPadding(layout: NotchLayout) -> CGFloat { expandedTopPadding }

    /// Beside a real notch the expanded header (logo, title, chips) is a row under the notch, like the drop's, so
    /// nothing sits in the menu bar beside the notch when it opens either.
    public static let expandedNotchedHeaderRowHeight: CGFloat = 28

    /// From the panel's top to the bottom of the header: the notch band and the header row under it beside a real
    /// notch, the header (the notch's height) elsewhere.
    public static func expandedHeaderBlockHeight(layout: NotchLayout) -> CGFloat {
        layout.hasPhysicalNotch ? layout.notchRect.height + expandedNotchedHeaderRowHeight : layout.headerHeight
    }

    /// The expanded panel including its flares: header, the bots, optional caption,
    /// action steps, agent rows (at most 4, plus a "+N more" line), the actions row.
    public static func expandedSize(layout: NotchLayout, agentRowCount: Int, hasMoreAgentsLine: Bool, hasCaption: Bool, actionStepLineCount: Int = 0,
                                    botRowCount: Int = 0, hasMoreBotsLine: Bool = false, botChipCount: Int = 0) -> CGSize {
        let bodyWidth = expandedBodyWidth(layout: layout, botChipCount: botChipCount)
        var height = expandedHeaderBlockHeight(layout: layout) + expandedTopPadding(layout: layout)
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

        if isExpanded {
            // The header row is under the notch: the notch itself is the only keep-out.
            slots.notchKeepOutRect = localNotch
            let rowTop = localNotch.maxY
            let innerWidth = pillSize.width - 2 * horizontalInset
            let sideContentWidth = max(0, innerWidth / 2 - expandedHeaderLogoTitleSpacing)
            slots.headerLeft = CGRect(x: horizontalInset, y: rowTop, width: sideContentWidth, height: expandedNotchedHeaderRowHeight)
            slots.headerRight = CGRect(x: pillSize.width - horizontalInset - sideContentWidth, y: rowTop, width: sideContentWidth,
                                       height: expandedNotchedHeaderRowHeight)
            if !content.botTally.isEmpty {
                let fitted = fittedChips(chipCount: chipCount, availableWidth: sideContentWidth)
                slots.visibleChipCount = fitted.visibleCount
                slots.hasOverflowChip = fitted.hasOverflowChip
            }
            let bodyTop = expandedHeaderBlockHeight(layout: layout) + expandedTopPadding(layout: layout)
            slots.body = CGRect(x: horizontalInset, y: bodyTop, width: pillSize.width - 2 * horizontalInset,
                                height: max(0, pillSize.height - bodyTop - expandedBottomPadding))
        } else {
            // The island: the face in the left wing, one count in the right wing, nothing in the notch, nothing below it.
            slots.notchKeepOutRect = localNotch
            let plan = islandPlan(content: content, layout: layout)
            slots.isResting = isResting(content)
            slots.islandFace = plan.face
            slots.islandChip = plan.chipRect
            slots.leftWingWidth = plan.leftWingWidth
            slots.rightWingWidth = plan.rightWingWidth
            slots.faceChoice = plan.faceChoice
            slots.islandChipLane = plan.chip
            slots.visibleChipCount = plan.chip == nil ? 0 : 1
            slots.hasOverflowChip = false
        }
        return slots
    }
}

/// The collapsed island beside a camera notch (NotchGeometry.islandPlan). Rects are pill-local (origin at the island's
/// top-left, y down); the island is exactly the notch's height, so nothing reaches below the notch.
public struct NotchIslandPlan: Equatable, Sendable {
    /// The whole island: left wing + notch + right wing wide, the notch's height.
    public var size: CGSize
    public var leftWingWidth: CGFloat
    /// 0 without bots, or when the count can't fit before the nearest status item.
    public var rightWingWidth: CGFloat
    /// The hardware notch inside the island (nothing is drawn there).
    public var notchRect: CGRect
    /// The bot's face (24 pt, centred vertically) and whose face it is.
    public var face: CGRect
    public var faceChoice: NotchFaceChoice
    /// The one count chip in the right wing (nil: no right wing).
    public var chip: NotchBotChip?
    public var chipRect: CGRect?

    public init(size: CGSize, leftWingWidth: CGFloat, rightWingWidth: CGFloat, notchRect: CGRect, face: CGRect, faceChoice: NotchFaceChoice) {
        self.size = size
        self.leftWingWidth = leftWingWidth
        self.rightWingWidth = rightWingWidth
        self.notchRect = notchRect
        self.face = face
        self.faceChoice = faceChoice
    }
}

/// Whose face lives in the notch, and in which state (a PixelState name). Most urgent first: a bot that needs you, then
/// one that failed, then Vello itself while it listens, thinks, speaks or has helpers out, then a bot working, else
/// Vello resting.
public struct NotchFaceChoice: Equatable, Sendable {
    public enum Reason: String, Sendable {
        case needsYou, failed, companionBusy, working, rest
    }

    public var botID: String
    public var state: String
    public var reason: Reason

    public init(botID: String, state: String, reason: Reason) {
        self.botID = botID
        self.state = state
        self.reason = reason
    }

    public static func choose(for content: NotchContent) -> NotchFaceChoice {
        // botLines are already most urgent first (needs you, failed, working, done, ready; each lane in the board's order).
        if let needing = content.botLines.first(where: { $0.lane == .needsYou }) {
            return NotchFaceChoice(botID: needing.botID, state: "needs", reason: .needsYou)
        }
        if let failed = content.botLines.first(where: { $0.lane == .failed }) {
            return NotchFaceChoice(botID: failed.botID, state: "failed", reason: .failed)
        }
        switch content.phase {
        case .thinking: return NotchFaceChoice(botID: content.selfBotID, state: "thinking", reason: .companionBusy)
        case .listening: return NotchFaceChoice(botID: content.selfBotID, state: "listening", reason: .companionBusy)
        case .speaking: return NotchFaceChoice(botID: content.selfBotID, state: "talking", reason: .companionBusy)
        case .idle: break
        }
        if !content.orbitingAgentIDs.isEmpty {
            return NotchFaceChoice(botID: content.selfBotID, state: "working", reason: .companionBusy)
        }
        if let working = content.botLines.first(where: { $0.lane == .working }) {
            return NotchFaceChoice(botID: working.botID, state: working.state == "thinking" || working.state == "talking" ? working.state : "working",
                                   reason: .working)
        }
        // At rest: Vello awake (the avatar blinks on its own sparse schedule).
        return NotchFaceChoice(botID: content.selfBotID, state: "awake", reason: .rest)
    }

    /// The right wing's one count: needs you, else failed, else working, else ready (nil with no bots).
    public static func chip(for tally: NotchBotTally) -> NotchBotChip? {
        tally.chips.first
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
    /// Collapsed beside a notch (the island): the bot's face in the left wing, the one count chip in the right wing.
    public var islandFace: CGRect?
    public var islandChip: CGRect?
    /// Collapsed beside a notch: the wings' widths (the right one is 0 without bots or without room before a status item).
    public var leftWingWidth: CGFloat = 0
    public var rightWingWidth: CGFloat = 0
    /// Collapsed beside a notch: whose face shows and in which state, and the chip's lane and count.
    public var faceChoice: NotchFaceChoice?
    public var islandChipLane: NotchBotChip?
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
    /// Kept for the plain screen and the expanded header (every chip may show there).
    public var drawsReadyChip = true
    /// Collapsed beside a notch: nothing to say beyond the resting face and the ready count.
    public var isResting = false

    public init(pillSize: CGSize, panelFrame: CGRect) {
        self.pillSize = pillSize
        self.panelFrame = panelFrame
    }

    /// Every slot by name.
    public var namedSlots: [(name: String, rect: CGRect)] {
        [("islandFace", islandFace), ("islandChip", islandChip), ("headerLeft", headerLeft), ("headerRight", headerRight), ("header", header), ("body", body)]
            .compactMap { name, rect in rect.map { (name, $0) } }
    }

    /// True when any slot reaches into the keep-out rect (expanded and the collapsed island: the notch itself, where
    /// there are no pixels). Touching its edge doesn't count.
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
