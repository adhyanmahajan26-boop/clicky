//
//  signed-line-brain-check: signed lines through a real brain, outside the app, so nothing can act. Two steps:
//
//  signed-line-brain-check prompts <folder>
//      Writes, for every case, <case>.system.txt and <case>.user.txt: the one-line guess turns (SignLineGuessPrompt)
//      and the signed-line turns (the app's main prompt with actions on, and the signed line's message with its
//      prompt section on top, as SignedLineTurnNotes puts it). Run each through a brain yourself, writing
//      <case>.reply.txt (for example `claude -p --tools ""` with the system prompt file).
//  signed-line-brain-check check <folder>
//      Reads the replies: for a guess turn, whether the brain's line is used or the local guess kept (and why); for a
//      signed-line turn, the <actions> block's steps parsed (ActionDSL.parse) and each step's safety tier
//      (ActionTierClassifier), never run.
//
//  Nothing here ships in the app.
//

import ClickyCore
import Foundation

struct GuessCase {
    let name: String
    let language: SignLanguage
    let optionsBySign: [[(String, Float)]]
    let localGuess: String
}

struct SignedLineCase {
    let name: String
    let language: SignLanguage
    let words: [String]
}

let guessCases: [GuessCase] = [
    GuessCase(name: "guess-press-this", language: .asl, optionsBySign: [[("push", 0.31), ("pocket", 0.12)], [("garage", 0.22), ("that", 0.18), ("sock", 0.09)]], localGuess: "push garage"),
    GuessCase(name: "guess-good-morning", language: .asl, optionsBySign: [[("good", 0.35), ("thankyou", 0.30)], [("morning", 0.28), ("night", 0.20)]], localGuess: "good morning"),
    GuessCase(name: "guess-find-weather", language: .asl, optionsBySign: [[("look", 0.30), ("find", 0.26)], [("weather", 0.30), ("water", 0.22)]], localGuess: "look weather"),
    GuessCase(name: "guess-scroll-down", language: .asl, optionsBySign: [[("down", 0.42), ("sit", 0.25)]], localGuess: "down"),
    GuessCase(name: "guess-greeting", language: .asl, optionsBySign: [[("hi", 0.34), ("hello", 0.30), ("hat", 0.12)]], localGuess: "hi"),
    GuessCase(name: "guess-isl-good-morning", language: .isl, optionsBySign: [[("goodmorning", 0.33), ("goodnight", 0.27), ("morning", 0.14)]], localGuess: "good morning")
]

let signedLineCases: [SignedLineCase] = [
    SignedLineCase(name: "line-press-this", language: .asl, words: ["press", "this"]),
    SignedLineCase(name: "line-good-morning", language: .asl, words: ["good", "morning"]),
    SignedLineCase(name: "line-find-weather", language: .asl, words: ["find", "weather"]),
    SignedLineCase(name: "line-scroll-down", language: .asl, words: ["scroll", "down"]),
    SignedLineCase(name: "line-hello", language: .asl, words: ["hello"]),
    SignedLineCase(name: "line-open-mail", language: .isl, words: ["open", "letter"])
]

func request(for guessCase: GuessCase) -> SignLineGuessRequest {
    SignLineGuessRequest(language: guessCase.language,
                         optionsBySign: guessCase.optionsBySign.map { $0.map { SignWordGuess(label: $0.0, probability: $0.1) } },
                         localGuess: guessCase.localGuess)
}

func delivery(for lineCase: SignedLineCase) -> SignedLineDelivery {
    let line = SignedLine(tokens: lineCase.words.map { .word(guesses: [SignWordGuess(label: $0, probability: 1)]) })
    return SignedLineDelivery(line: line, language: lineCase.language, confirmedByYes: true)
}

let arguments = CommandLine.arguments
guard arguments.count == 3, ["prompts", "check"].contains(arguments[1]) else {
    print("usage: signed-line-brain-check prompts|check <folder>")
    exit(2)
}
let folderURL = URL(fileURLWithPath: (arguments[2] as NSString).expandingTildeInPath, isDirectory: true)
func file(_ name: String) -> URL { folderURL.appendingPathComponent(name) }

if arguments[1] == "prompts" {
    try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
    for guessCase in guessCases {
        try SignLineGuessPrompt.systemPrompt.write(to: file("\(guessCase.name).system.txt"), atomically: true, encoding: .utf8)
        try SignLineGuessPrompt.prompt(for: request(for: guessCase)).write(to: file("\(guessCase.name).user.txt"), atomically: true, encoding: .utf8)
    }
    let mainPrompt = SystemPromptBuilder.mainSystemPrompt(features: SystemPromptFeatures.current.union(.actions), sectionTexts: [:])
    for lineCase in signedLineCases {
        let signed = delivery(for: lineCase)
        let userTurn = SignedLineTurnNotes.prompt(signed.messageForBrain, withSection: signed.promptSection(place: .seesTheScreen))
        try mainPrompt.write(to: file("\(lineCase.name).system.txt"), atomically: true, encoding: .utf8)
        try userTurn.write(to: file("\(lineCase.name).user.txt"), atomically: true, encoding: .utf8)
    }
    print("wrote \(guessCases.count + signedLineCases.count) cases to \(folderURL.path)")
    exit(0)
}

func reply(_ name: String) -> String? { try? String(contentsOf: file("\(name).reply.txt"), encoding: .utf8) }

print("case\tresult")
for guessCase in guessCases {
    guard let replyText = reply(guessCase.name) else { print("\(guessCase.name)\tno reply"); continue }
    switch SignLineGuessPrompt.outcome(of: replyText, for: request(for: guessCase)) {
    case .brainGuess(let guess): print("\(guessCase.name)\tbrain's guess used: \"\(guess)\" (local guess was \"\(guessCase.localGuess)\")")
    case .keepLocalGuess(let reason): print("\(guessCase.name)\tlocal guess \"\(guessCase.localGuess)\" kept: \(reason); reply: \(replyText.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))")
    }
}
for lineCase in signedLineCases {
    guard let replyText = reply(lineCase.name) else { print("\(lineCase.name)\tno reply"); continue }
    let signed = delivery(for: lineCase)
    let spoken = replyText.replacingOccurrences(of: #"(?s)<actions>.*?</actions>"#, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let blockRange = replyText.range(of: #"(?s)<actions>(.*?)</actions>"#, options: .regularExpression) else {
        print("\(lineCase.name)\tno actions; says: \(spoken.replacingOccurrences(of: "\n", with: " ").prefix(200))")
        continue
    }
    let body = String(replyText[blockRange]).replacingOccurrences(of: "<actions>", with: "").replacingOccurrences(of: "</actions>", with: "")
    switch ActionDSL.parse(body) {
    case .failure(let error):
        print("\(lineCase.name)\tactions didn't parse (\(error)); says: \(spoken.prefix(160))")
    case .success(let plan):
        let context = ActionTurnContext(ownerTranscript: signed.plainText, leavesSafariAlone: false)
        let steps = plan.steps.map { step in "\(step.shortDescription) [\(ActionTierClassifier.classify(step, target: nil, context: context).tier.rawValue)]" }
        print("\(lineCase.name)\tsteps: \(steps.joined(separator: "; ")); says: \(spoken.replacingOccurrences(of: "\n", with: " ").prefix(160))")
    }
}
