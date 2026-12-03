//
//  AskCheck.swift
//  sign-eval
//
//  `sign-eval ask --manifest … --clips … --models … --language …`: each clip read as from the camera once, then put
//  through guess and ask's gate (ClickyCore SignedLineGate) at a grid of settings. Per setting: how many clips would
//  go on at once (and how many of those right), how many would be asked about (and how often the signed word is among
//  the readings offered, and first), and how many give nothing. For never-taught clips (label __never_taught__),
//  anything sent at once is a wrong action; an ask is harmless (the person says no).
//  A second table is the pick row (ClickyCore SignGuessPicking.swift) at the shipped gate, for a few least
//  probabilities to show a guess: of the clips asked about, how often the row shows, how many guesses it shows, and
//  how often the signed word is among them, and first. For never-taught clips, how often it shows at all.
//  A third table is basics first (ClickyCore SignBasicWords.swift) at a grid of preferences and lower offer bars: for
//  clips of a basic word, how often it is option 1 and among the first 4 options; for other signs (and never-taught
//  ones), how often a basic word is option 1 instead; and that nothing more is sent at once.
//

import ClickyCore
import Foundation

struct AskGateTally {
    var clips = 0
    var sentAtOnce = 0
    var sentRight = 0
    var asked = 0
    var askedRightFirst = 0
    var askedRightOffered = 0
    var nothing = 0
}

struct BasicsTally {
    var basicClips = 0
    var basicAsked = 0
    var basicFirst = 0
    var basicWithinFour = 0
    var otherClips = 0
    var otherAsked = 0
    var otherGotABasicFirst = 0
    var sentAtOnce = 0
}

struct PickRowTally {
    var clips = 0
    var asked = 0
    var askedRightOffered = 0
    var rowShown = 0
    var guessesShown = 0
    var rowRightFirst = 0
    var rowRightAmongShown = 0
}

func evaluateAskGate(options: EvaluationOptions, scorer: SignCoreMLScorer) throws {
    let allRows = try readManifest(path: options.manifestPath!)
    var rows = allRows.filter { row in
        row.language.lowercased() == options.language.rawValue && (options.split == nil || row.split == options.split)
    }
    if let clipLimit = options.clipLimit { rows = Array(rows.prefix(clipLimit)) }
    let clipsFolderURL = URL(fileURLWithPath: (options.clipsFolderPath! as NSString).expandingTildeInPath, isDirectory: true)
    var grid: [(name: String, settings: SignAskSettings)] = []
    for top in [Float(0.3), 0.4, 0.5, 0.6, 0.7, 0.8] {
        for gap in [Float(0.1), 0.25, 0.4] {
            grid.append(("top \(top) gap \(gap) offer 0.12", SignAskSettings(leastSureWordProbability: top, leastGapToTheNextGuess: gap, leastGuessProbabilityToOffer: 0.12)))
        }
    }
    for offer in [Float(0.05), 0.2, 0.3] {
        grid.append(("top 0.5 gap 0.25 offer \(offer)", SignAskSettings(leastSureWordProbability: 0.5, leastGapToTheNextGuess: 0.25, leastGuessProbabilityToOffer: offer)))
    }
    var tallies = [AskGateTally](repeating: AskGateTally(), count: grid.count)
    // The pick row at a few least probabilities to show a guess, with up to 4 guesses (shipped), and at the shipped
    // 0.05 with up to 3 (before 2 Dec 2026) to compare.
    let pickSettings: [(name: String, settings: SignAskSettings)] = [Float(0.05), 0.08, 0.12, 0.2].map {
        (String(format: "%.2f, up to 4", $0), SignAskSettings(leastGuessProbabilityToPick: $0))
    } + [("0.05, up to 3", SignAskSettings(mostGuessesToPick: 3, leastGuessProbabilityToPick: 0.05))]
    var pickTallies = [PickRowTally](repeating: PickRowTally(), count: pickSettings.count)
    // Basics first: off (preference 1, the shipped bars) and a grid of preferences and lower offer bars.
    let basicLabels = SignBasicWords.labels(for: options.language)
    let basicTexts = Set(basicLabels.map { comparableText(SignWordNames.displayText(for: $0)) })
    var basicsSettings: [(name: String, settings: SignAskSettings)] = [("off", SignAskSettings())]
    for preference in [Float(1.5), 2, 3, 4] {
        for offerBar in [Float(0.12), 0.06] {
            basicsSettings.append(("preference \(preference), offer basics from \(offerBar)",
                                   SignAskSettings(basicWordLabels: basicLabels, basicWordPreference: preference, leastBasicGuessProbabilityToOffer: offerBar)))
        }
    }
    var basicsTallies = [BasicsTally](repeating: BasicsTally(), count: basicsSettings.count)
    for row in rows {
        let clipURL = clipsFolderURL.appendingPathComponent("\(row.clipID).npy")
        guard let frames = try? SignLandmarkClipFile.read(from: clipURL), !frames.isEmpty else { continue }
        let framesPerSecond = row.framesPerSecond > 0 ? row.framesPerSecond : SignFrameRate.modelFramesPerSecond
        let entries = readClipLikeTheCamera(frames: frames, framesPerSecond: framesPerSecond, pictureWidth: row.width, pictureHeight: row.height,
                                            language: options.language, scorer: scorer, stretchSettings: options.stretchSettings,
                                            readingSettings: options.readingSettings, frameTimes: frameTimesBeside(clipURL: clipURL))
        let expected = comparableText(SignWordNames.displayText(for: row.label))
        for (index, setting) in grid.enumerated() {
            tallies[index].clips += 1
            switch SignedLineGate.decide(entries: entries, settings: setting.settings) {
            case .nothingToSend:
                tallies[index].nothing += 1
            case .send(let line):
                tallies[index].sentAtOnce += 1
                if comparableText(line.plainText) == expected { tallies[index].sentRight += 1 }
            case .ask(let conversation):
                tallies[index].asked += 1
                let offered = conversation.readings.map { comparableText($0.line.plainText) }
                if offered.first == expected { tallies[index].askedRightFirst += 1 }
                if offered.contains(expected) { tallies[index].askedRightOffered += 1 }
            }
        }
        let isBasicClip = basicLabels.contains(row.label)
        for (index, basicsSetting) in basicsSettings.enumerated() {
            if isBasicClip { basicsTallies[index].basicClips += 1 } else { basicsTallies[index].otherClips += 1 }
            switch SignedLineGate.decide(entries: entries, settings: basicsSetting.settings) {
            case .send:
                basicsTallies[index].sentAtOnce += 1
            case .nothingToSend:
                break
            case .ask(let conversation):
                // The options as shown: the pick row's guesses when there is one, else the readings offered in turn.
                let optionTexts = (conversation.pickRow?.readings ?? conversation.readings).map { comparableText($0.line.plainText) }
                if isBasicClip {
                    basicsTallies[index].basicAsked += 1
                    if optionTexts.first == expected { basicsTallies[index].basicFirst += 1 }
                    if optionTexts.prefix(4).contains(expected) { basicsTallies[index].basicWithinFour += 1 }
                } else {
                    basicsTallies[index].otherAsked += 1
                    if let first = optionTexts.first, basicTexts.contains(first) { basicsTallies[index].otherGotABasicFirst += 1 }
                }
            }
        }
        for (index, pickSetting) in pickSettings.enumerated() {
            pickTallies[index].clips += 1
            guard case .ask(let conversation) = SignedLineGate.decide(entries: entries, settings: pickSetting.settings) else { continue }
            pickTallies[index].asked += 1
            if conversation.readings.contains(where: { comparableText($0.line.plainText) == expected }) { pickTallies[index].askedRightOffered += 1 }
            guard let row = conversation.pickRow else { continue }
            pickTallies[index].rowShown += 1
            pickTallies[index].guessesShown += row.guesses.count
            let shown = row.readings.map { comparableText($0.line.plainText) }
            if shown.first == expected { pickTallies[index].rowRightFirst += 1 }
            if shown.contains(expected) { pickTallies[index].rowRightAmongShown += 1 }
        }
    }
    func share(_ count: Int, _ total: Int) -> String { total == 0 ? "-" : String(format: "%.1f", 100 * Double(count) / Double(total)) }
    print("setting\tclips\tsent%\tsent right%\tsent wrong%\tasked%\tasked, right first%\tasked, right offered%\tnothing%\tright in the end%")
    for (index, setting) in grid.enumerated() {
        let tally = tallies[index]
        // Right in the end: sent right at once, or asked with the right reading offered (the person says yes to it).
        print([setting.name, String(tally.clips), share(tally.sentAtOnce, tally.clips), share(tally.sentRight, tally.clips),
               share(tally.sentAtOnce - tally.sentRight, tally.clips), share(tally.asked, tally.clips), share(tally.askedRightFirst, tally.clips),
               share(tally.askedRightOffered, tally.clips), share(tally.nothing, tally.clips),
               share(tally.sentRight + tally.askedRightOffered, tally.clips)].joined(separator: "\t"))
    }
    print("")
    print("pick row: least to show\tclips\tasked%\trow shown, of asked%\trow shown, of all%\tguesses shown (mean)\trow right first, of rows%\trow right among shown, of rows%\trow right among shown, of asked%\tyes/no right offered, of asked%")
    for (index, pickSetting) in pickSettings.enumerated() {
        let tally = pickTallies[index]
        let meanGuesses = tally.rowShown == 0 ? "-" : String(format: "%.2f", Double(tally.guessesShown) / Double(tally.rowShown))
        print([pickSetting.name, String(tally.clips), share(tally.asked, tally.clips), share(tally.rowShown, tally.asked),
               share(tally.rowShown, tally.clips), meanGuesses, share(tally.rowRightFirst, tally.rowShown),
               share(tally.rowRightAmongShown, tally.rowShown), share(tally.rowRightAmongShown, tally.asked),
               share(tally.askedRightOffered, tally.asked)].joined(separator: "\t"))
    }
    print("")
    print("basics first\tbasic clips\tbasic asked\tbasic option 1, of asked%\tbasic within 4, of asked%\tother clips\tother asked\tother got a basic as option 1, of asked%\tsent at once%")
    for (index, basicsSetting) in basicsSettings.enumerated() {
        let tally = basicsTallies[index]
        print([basicsSetting.name, String(tally.basicClips), String(tally.basicAsked), share(tally.basicFirst, tally.basicAsked),
               share(tally.basicWithinFour, tally.basicAsked), String(tally.otherClips), String(tally.otherAsked),
               share(tally.otherGotABasicFirst, tally.otherAsked), share(tally.sentAtOnce, tally.basicClips + tally.otherClips)].joined(separator: "\t"))
    }
}
