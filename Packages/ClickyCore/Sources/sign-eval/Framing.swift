//
//  Framing.swift
//  sign-eval
//
//  `sign-eval framing --manifest … --clips … --language …`: feeds each clip to the panel's camera advisor
//  (SignCameraFramingAdvisor) as the camera would and counts, per piece of advice, the share of clips where it showed.
//  Run on a full-picture set and its laptop-crop copy, it shows whether the advice fires where the reader fails and
//  stays quiet where it works.
//

import ClickyCore
import Foundation

func evaluateFraming(options: EvaluationOptions) throws {
    let allRows = try readManifest(path: options.manifestPath!)
    var rows = allRows.filter { row in
        row.language.lowercased() == options.language.rawValue && (options.split == nil || row.split == options.split)
    }
    if let clipLimit = options.clipLimit { rows = Array(rows.prefix(clipLimit)) }
    let clipsFolderURL = URL(fileURLWithPath: (options.clipsFolderPath! as NSString).expandingTildeInPath, isDirectory: true)
    var clipsWithAdvice: [SignCameraAdvice: Int] = [:]
    var clipsWithAnyAdvice = 0
    var clipsRead = 0
    for row in rows {
        let clipURL = clipsFolderURL.appendingPathComponent("\(row.clipID).npy")
        guard let frames = try? SignLandmarkClipFile.read(from: clipURL) else { continue }
        clipsRead += 1
        let framesPerSecond = row.framesPerSecond > 0 ? row.framesPerSecond : 30
        let times = frameTimesBeside(clipURL: clipURL).flatMap { $0.count == frames.count ? $0 : nil }
            ?? frames.indices.map { Double($0) / framesPerSecond }
        var advisor = SignCameraFramingAdvisor(pictureWidth: Float(row.width > 0 ? row.width : 640), pictureHeight: Float(row.height > 0 ? row.height : 480))
        var shownInThisClip = Set<SignCameraAdvice>()
        for (frame, time) in zip(frames, times) {
            if let advice = advisor.observe(frame, at: time) { shownInThisClip.insert(advice) }
        }
        for advice in shownInThisClip { clipsWithAdvice[advice, default: 0] += 1 }
        if !shownInThisClip.isEmpty { clipsWithAnyAdvice += 1 }
    }
    func share(_ count: Int) -> String { clipsRead == 0 ? "-" : String(format: "%.1f%%", 100 * Double(count) / Double(clipsRead)) }
    print("clips read: \(clipsRead)")
    print("any advice: \(clipsWithAnyAdvice)  \(share(clipsWithAnyAdvice))")
    for advice in SignCameraAdvice.allCases {
        print("\(advice.rawValue): \(clipsWithAdvice[advice, default: 0])  \(share(clipsWithAdvice[advice, default: 0]))")
    }
}
