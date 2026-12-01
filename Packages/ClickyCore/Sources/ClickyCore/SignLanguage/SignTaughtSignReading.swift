//
//  SignTaughtSignReading.swift
//  ClickyCore
//
//  How the live reader gets what taught signs need from a stretch: the word model's description vector (a scorer
//  that can give it is `SignDescribingScoring`; the Core ML one can) and the stretch's motion. Matching itself is in
//  SignTaughtSigns.swift.
//

import Foundation

/// A scorer whose word model also gives its description vector (Tools/signs/SPEC.md section 4: `description`).
public protocol SignDescribingScoring: AnyObject {
    /// `features` and `mask` as for `wordScores`; returns the description vector.
    func wordDescription(features: [Float], mask: [Float]) throws -> [Float]
}

extension SignCoreMLScorer: SignDescribingScoring {
    public static let descriptionOutputName = "description"

    public func wordDescription(features: [Float], mask: [Float]) throws -> [Float] {
        guard let wordModel else { throw SignModelError("no word model") }
        return try wordModel.output(named: Self.descriptionOutputName, features: features, mask: mask).values
    }
}

extension SignLiveReader {
    /// What taught signs keep about a stretch whose features are `featureClip` (brought to 30 a second and cut to
    /// the frames with a hand). Nil when the scorer gives no description (no word model, or one that can't).
    public static func taughtSignQuery(featureClip: SignFeatureClip, scoring: SignStretchScoring?) -> SignTaughtSignQuery? {
        guard let scoring, let frameCount = scoring.wordModelFrameCount, let describing = scoring as? SignDescribingScoring else { return nil }
        let fitted = SignFeatures.fitted(featureClip, toFrameCount: frameCount)
        guard let description = try? describing.wordDescription(features: fitted.values, mask: fitted.mask), !description.isEmpty else { return nil }
        return SignTaughtSignQuery(description: description, motion: SignTaughtSignMotion.sequence(of: featureClip))
    }
}
