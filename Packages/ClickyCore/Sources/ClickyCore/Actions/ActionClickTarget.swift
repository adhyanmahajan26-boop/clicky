//
//  ActionClickTarget.swift
//  ClickyCore
//
//  Finding what a click by words or by position means on the screen the model was shown (5 Dec: Pointer Assistant
//  reached visible buttons with tab, arrow keys and opt+tab, and the job stalled; now a button can be clicked by its
//  words, {"do":"click","text":"Add to cart"}, or by its position on the screenshot, {"do":"click","x":812,"y":440}).
//  Pure: the app hands in the grounding elements of the turn.
//

import CoreGraphics
import Foundation

public enum ActionClickTarget {
    /// One element of the turn, as far as matching goes.
    public struct Candidate: Equatable, Sendable {
        public var elementID: Int
        public var label: String?
        public var value: String?
        public var frameCG: CGRect
        public var isInteractive: Bool
        public var isInFrontWindow: Bool
        public var isBehind: Bool

        public init(elementID: Int, label: String?, value: String?, frameCG: CGRect, isInteractive: Bool, isInFrontWindow: Bool, isBehind: Bool) {
            self.elementID = elementID
            self.label = label
            self.value = value
            self.frameCG = frameCG
            self.isInteractive = isInteractive
            self.isInFrontWindow = isInFrontWindow
            self.isBehind = isBehind
        }
    }

    static func normalized(_ text: String) -> String {
        ActionWordMatch.normalized(text)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// How well an element's words match the words asked for: 3 the same words, 2 its words start with them, 1 its words
    /// contain them as whole words, 0 no match.
    public static func textScore(of candidateText: String?, wanted: String) -> Int {
        guard let candidateText else { return 0 }
        let have = normalized(candidateText)
        let want = normalized(wanted)
        guard !have.isEmpty, !want.isEmpty else { return 0 }
        if have == want { return 3 }
        if have.hasPrefix(want + " ") { return 2 }
        if (" " + have + " ").contains(" " + want + " ") { return 1 }
        return 0
    }

    /// The element a click by words means: the best text match, then a pressable one, then one in the front window and
    /// not covered, then the smaller one. Nil when nothing on screen has those words.
    public static func bestMatch(forText wanted: String, in candidates: [Candidate]) -> Int? {
        let scored = candidates.compactMap { candidate -> (Candidate, Int)? in
            let score = max(textScore(of: candidate.label, wanted: wanted), textScore(of: candidate.value, wanted: wanted))
            return score > 0 && !candidate.isBehind && candidate.frameCG.width > 0 && candidate.frameCG.height > 0 ? (candidate, score) : nil
        }
        return scored.max { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            if lhs.0.isInteractive != rhs.0.isInteractive { return !lhs.0.isInteractive }
            if lhs.0.isInFrontWindow != rhs.0.isInFrontWindow { return !lhs.0.isInFrontWindow }
            return lhs.0.frameCG.width * lhs.0.frameCG.height > rhs.0.frameCG.width * rhs.0.frameCG.height
        }?.0.elementID
    }

    /// Largest element (points) still taken as "the thing at this position": a whole web area or window is not.
    public static let largestPointTargetSide: CGFloat = 480

    /// The element under a point of the screen: the smallest one that contains it and isn't covered, preferring a
    /// pressable one. Nil when only big containers (a page, a window) are there.
    public static func element(at pointCG: CGPoint, in candidates: [Candidate]) -> Int? {
        let containing = candidates.filter {
            !$0.isBehind && $0.frameCG.insetBy(dx: -2, dy: -2).contains(pointCG)
                && $0.frameCG.width <= largestPointTargetSide && $0.frameCG.height <= largestPointTargetSide
        }
        return containing.min { lhs, rhs in
            if lhs.isInteractive != rhs.isInteractive { return lhs.isInteractive }
            return lhs.frameCG.width * lhs.frameCG.height < rhs.frameCG.width * rhs.frameCG.height
        }?.elementID
    }
}
