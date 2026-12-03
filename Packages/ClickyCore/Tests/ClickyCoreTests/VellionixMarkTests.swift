import CoreGraphics
import Foundation
import Testing
@testable import ClickyCore

@Suite struct VellionixMarkTests {
    @Test func theMarkIsTheSitesTwoStrokesInItsThirtyTwoBox() {
        // vellionix.com: <path d="M29.5 4.5h-7.2L13.9 28.6h3.8z"/><path d="M2.5 4.5h7.2l7.8 20.6-3.6 3.9z"/>
        let box = CGRect(x: 0, y: 0, width: 32, height: 32)
        #expect(VellionixMark.leftStroke(in: box).boundingBoxOfPath == CGRect(x: 2.5, y: 4.5, width: 15, height: 24.5))
        #expect(VellionixMark.rightStroke(in: box).boundingBoxOfPath == CGRect(x: 13.9, y: 4.5, width: 15.6, height: 24.1))
        #expect(VellionixMark.rightStrokeOpacity == 0.42)
    }

    @Test func aTightMarkFillsItsRectAcrossAndStaysCentred() {
        let rect = CGRect(x: 10, y: 20, width: 54, height: 54)
        let bounds = VellionixMark.path(in: rect, tight: true).boundingBoxOfPath
        #expect(abs(bounds.width - 54) < 0.001)
        #expect(abs(bounds.midX - rect.midX) < 0.001 && abs(bounds.midY - rect.midY) < 0.001)
        #expect(rect.insetBy(dx: -0.001, dy: -0.001).contains(bounds))
    }

    @Test func theOneColourMarkIsOneOutlineSoItsRimHasNoLineInside() {
        // The rim is stroked round this path; two overlapping strokes would draw an off-white line where they cross.
        var contours = 0
        VellionixMark.path(in: CGRect(x: 0, y: 0, width: 64, height: 64), tight: true).applyWithBlock { element in
            if element.pointee.type == .moveToPoint { contours += 1 }
        }
        #expect(contours == 1)
    }

    @Test func theVellionixVIsTheCompanionsDefaultAndReadsOnAnyBackdrop() {
        #expect(CompanionIconStyle.allCases.first == .vellionix)
        #expect(CompanionIconStyle.vellionix.displayName == "Vellionix V")
        // Ink with a warm off-white rim on any screen; drawn off-white where the backdrop is always black (the notch).
        #expect(CompanionIconStyle.vellionix.gradientHexes == [VellionixMark.inkHex])
        #expect(CompanionIconStyle.vellionix.rimHex == VellionixMark.paperHex)
        #expect(CompanionIconStyle.vellionix.gradientHexesOnBlack == [VellionixMark.paperHex])
        for style in CompanionIconStyle.allCases where style != .vellionix {
            #expect(style.rimHex == nil)
            #expect(style.gradientHexesOnBlack == style.gradientHexes)
        }
        let entry = ClickySettingsCatalog.entries.first { $0.key == ClickySettings.Keys.sparkStyle }
        if case .choice(_, let defaultValue)? = entry?.kind { #expect(defaultValue == "vellionix") } else { Issue.record("no spark style entry") }
    }

    @Test func theCompanionsVIsAsBigAsTheOtherStyles() {
        let rect = CGRect(x: 0, y: 0, width: 40, height: 40)
        let bounds = CompanionIconStyle.vellionix.path(in: rect).boundingBoxOfPath
        #expect(bounds.width > 39.9)
    }
}
