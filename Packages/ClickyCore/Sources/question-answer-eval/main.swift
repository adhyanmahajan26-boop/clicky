//
//  question-answer-eval: how often a question on Vello's panel would be answered by mistake while people sign
//  normally. Every clip is fed frame by frame (the manifest's fps, or `<clip>.times.txt`) through the readers the app
//  runs while a sign question waits (ClickyCore SignQuestionGestures.swift and SignAnswerHands.swift): the head reader
//  (nod = yes, shake = no), the finger-count reader (1-4 fingers pick an option of the pick row) and the thumbs reader.
//  As if a question, with a pick row of 4, were waiting the whole time: each reader starts with the clip, and after it
//  answers it starts again (a new question). Nobody in these clips meant to answer anything, so every answer is false.
//
//  question-answer-eval --name <set> --manifest <manifest.csv> --clips <folder of .npy> [--split test] [--sample N]
//                       [--seed 1] [--set name=value ...] [--examples]
//      --set changes a reader's number: headWristMovement, headLeastSwings, headLeastSwing, headWindowSeconds,
//      fingerHoldSeconds, thumbHoldSeconds, thumbNeedsOneHand (0 or 1).
//
//  Nothing here ships in the app; the clips stay where they are.
//

import ClickyCore
import Foundation

struct EvaluationError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

func printUsageAndExit() -> Never {
    print("usage: question-answer-eval --name <set> --manifest <manifest.csv> --clips <folder of .npy> [--split test] [--sample N] [--seed 1] [--examples]")
    exit(2)
}

var setName = "clips"
var manifestPath: String?
var clipsFolderPath: String?
var wantedSplit: String?
var sampleCount: Int?
var sampleSeed: UInt64 = 1
var listsExamples = false
var headSettings = SignHeadGestureSettings()
var fingerHoldSeconds = SignFingerCountReader.defaultHoldSeconds
var thumbHoldSeconds = SignAnswerHandReader.defaultHoldSeconds
var thumbNeedsOneHand = true

func applySetting(_ assignment: String) {
    let parts = assignment.split(separator: "=", maxSplits: 1).map(String.init)
    guard parts.count == 2, let value = Double(parts[1]) else { print("--set needs name=number, not \(assignment)"); exit(2) }
    switch parts[0] {
    case "headWristMovement": headSettings.mostWristMovement = value
    case "headLeastSwings": headSettings.leastSwings = Int(value)
    case "headLeastSwing": headSettings.leastSwing = value
    case "headWindowSeconds": headSettings.windowSeconds = value
    case "fingerHoldSeconds": fingerHoldSeconds = value
    case "thumbHoldSeconds": thumbHoldSeconds = value
    case "thumbNeedsOneHand": thumbNeedsOneHand = value != 0
    default: print("--set doesn't know \(parts[0])"); exit(2)
    }
}

var argumentIndex = 1
let arguments = CommandLine.arguments
func nextArgument() -> String {
    argumentIndex += 1
    guard argumentIndex < arguments.count else { printUsageAndExit() }
    return arguments[argumentIndex]
}
while argumentIndex < arguments.count {
    switch arguments[argumentIndex] {
    case "--name": setName = nextArgument()
    case "--manifest": manifestPath = nextArgument()
    case "--clips": clipsFolderPath = nextArgument()
    case "--split": wantedSplit = nextArgument()
    case "--sample": sampleCount = Int(nextArgument())
    case "--seed": sampleSeed = UInt64(nextArgument()) ?? 1
    case "--examples": listsExamples = true
    case "--set": applySetting(nextArgument())
    default: printUsageAndExit()
    }
    argumentIndex += 1
}
guard let manifestPath, let clipsFolderPath else { printUsageAndExit() }

// MARK: - Manifest

struct ClipRow {
    var clipID: String
    var split: String
    var framesPerSecond: Double
    var width: Double
    var height: Double
}

/// One CSV line into its fields: a field in double quotes may hold commas, and "" inside quotes is one quote.
func csvFields(of line: String) -> [String] {
    var fields: [String] = []
    var currentField = ""
    var isInsideQuotes = false
    var characters = Array(line)
    if characters.last == "\r" { characters.removeLast() }
    var characterIndex = 0
    while characterIndex < characters.count {
        let character = characters[characterIndex]
        if isInsideQuotes {
            if character == "\"" {
                if characterIndex + 1 < characters.count && characters[characterIndex + 1] == "\"" {
                    currentField.append("\"")
                    characterIndex += 1
                } else {
                    isInsideQuotes = false
                }
            } else {
                currentField.append(character)
            }
        } else if character == "\"" {
            isInsideQuotes = true
        } else if character == "," {
            fields.append(currentField)
            currentField = ""
        } else {
            currentField.append(character)
        }
        characterIndex += 1
    }
    fields.append(currentField)
    return fields
}

/// The manifest's clip_id, split, fps, width and height columns (no quoted commas in those).
func readClipRows(path: String) throws -> [ClipRow] {
    let text = try String(contentsOfFile: (path as NSString).expandingTildeInPath, encoding: .utf8)
    let lines = text.split(whereSeparator: \.isNewline).map(String.init)
    guard let header = lines.first else { throw EvaluationError("the manifest is empty") }
    let columns = csvFields(of: header)
    func column(_ name: String) throws -> Int {
        guard let index = columns.firstIndex(of: name) else { throw EvaluationError("the manifest has no \(name) column") }
        return index
    }
    let clipColumn = try column("clip_id"), fpsColumn = try column("fps"), widthColumn = try column("width"), heightColumn = try column("height")
    let splitColumn = columns.firstIndex(of: "split")
    var rows: [ClipRow] = []
    for line in lines.dropFirst() {
        let fields = csvFields(of: line)
        guard fields.count >= columns.count else { continue }
        rows.append(ClipRow(clipID: fields[clipColumn], split: splitColumn.map { fields[$0] } ?? "",
                            framesPerSecond: Double(fields[fpsColumn]) ?? 30, width: Double(fields[widthColumn]) ?? 0,
                            height: Double(fields[heightColumn]) ?? 0))
    }
    return rows
}

/// A seeded shuffle (SplitMix64), so a sample is the same every run.
func seededShuffle<Element>(_ items: [Element], seed: UInt64) -> [Element] {
    var state = seed &+ 0x9E37_79B9_7F4A_7C15
    func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
    var shuffled = items
    for index in stride(from: shuffled.count - 1, to: 0, by: -1) {
        let other = Int(next() % UInt64(index + 1))
        shuffled.swapAt(index, other)
    }
    return shuffled
}

func frameTimesBeside(clipURL: URL) -> [Double]? {
    let timesURL = clipURL.deletingPathExtension().appendingPathExtension("times.txt")
    guard let text = try? String(contentsOf: timesURL, encoding: .utf8) else { return nil }
    let times = text.split(whereSeparator: \.isNewline).compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    return times.isEmpty ? nil : times
}

// MARK: - Clips

var rows: [ClipRow]
do {
    rows = try readClipRows(path: manifestPath)
} catch {
    print("question-answer-eval: \(error)")
    exit(1)
}
if let wantedSplit { rows = rows.filter { $0.split == wantedSplit } }
let clipsFolderURL = URL(fileURLWithPath: (clipsFolderPath as NSString).expandingTildeInPath)
rows = rows.filter { FileManager.default.fileExists(atPath: clipsFolderURL.appendingPathComponent("\($0.clipID).npy").path) }
rows.sort { $0.clipID < $1.clipID }
if let sampleCount, sampleCount < rows.count { rows = Array(seededShuffle(rows, seed: sampleSeed).prefix(sampleCount)) }

enum FalseAnswerKind: String, CaseIterable {
    case nod, shake, fingers1, fingers2, fingers3, fingers4, thumbsUp, thumbsDown
}

var totalSeconds = 0.0
var framesSeen = 0
var framesWithAHead = 0
var countsByKind: [FalseAnswerKind: Int] = [:]
var examplesByKind: [FalseAnswerKind: [String]] = [:]
var clipCount = 0

for row in rows {
    let clipURL = clipsFolderURL.appendingPathComponent("\(row.clipID).npy")
    guard let frames = try? SignLandmarkClipFile.read(from: clipURL), !frames.isEmpty else { continue }
    clipCount += 1
    let framesPerSecond = row.framesPerSecond > 0 ? row.framesPerSecond : 30
    let times = frameTimesBeside(clipURL: clipURL).flatMap { $0.count == frames.count ? $0 : nil }
        ?? frames.indices.map { Double($0) / framesPerSecond }
    totalSeconds += (times.last ?? 0) - (times.first ?? 0) + 1 / framesPerSecond

    var headReader = SignHeadGestureReader(settings: headSettings)
    var fingerReader = SignFingerCountReader(holdSeconds: fingerHoldSeconds)
    var thumbsReader = SignAnswerHandReader(holdSeconds: thumbHoldSeconds, needsTheOtherHandOutOfView: thumbNeedsOneHand)
    func record(_ kind: FalseAnswerKind, at time: Double) {
        countsByKind[kind, default: 0] += 1
        if examplesByKind[kind, default: []].count < 6 { examplesByKind[kind, default: []].append("\(row.clipID) at \(String(format: "%.2f", time)) s") }
    }
    for (frame, time) in zip(frames, times) {
        framesSeen += 1
        if SignHeadPlace(frame: frame, pictureWidth: row.width, pictureHeight: row.height) != nil { framesWithAHead += 1 }
        if let gesture = headReader.observe(frame: frame, at: time, pictureWidth: row.width, pictureHeight: row.height) {
            record(gesture == .nod ? .nod : .shake, at: time)
            headReader = SignHeadGestureReader(settings: headSettings)
        }
        if let pick = fingerReader.observe(frame: frame, at: time, pictureWidth: row.width, pictureHeight: row.height, mostOptions: 4) {
            if let kind = FalseAnswerKind(rawValue: "fingers\(pick)") { record(kind, at: time) }
            fingerReader = SignFingerCountReader(holdSeconds: fingerHoldSeconds)
        }
        if let answer = thumbsReader.observe(frame: frame, at: time, pictureWidth: row.width, pictureHeight: row.height) {
            record(answer == .yes ? .thumbsUp : .thumbsDown, at: time)
            thumbsReader = SignAnswerHandReader(holdSeconds: thumbHoldSeconds, needsTheOtherHandOutOfView: thumbNeedsOneHand)
        }
    }
}

let totalMinutes = totalSeconds / 60
func perMinute(_ count: Int) -> String { totalMinutes > 0 ? String(format: "%.3f", Double(count) / totalMinutes) : "-" }
print("# settings: head \(headSettings), finger hold \(fingerHoldSeconds) s, thumb hold \(thumbHoldSeconds) s, thumb needs one hand \(thumbNeedsOneHand)")
print("# \(setName): \(clipCount) clips, \(String(format: "%.1f", totalMinutes)) minutes, frames with a head place \(framesWithAHead)/\(framesSeen)")
print("set\tanswer\tfalse_answers\tper_minute")
for kind in FalseAnswerKind.allCases {
    print("\(setName)\t\(kind.rawValue)\t\(countsByKind[kind] ?? 0)\t\(perMinute(countsByKind[kind] ?? 0))")
}
let headCount = (countsByKind[.nod] ?? 0) + (countsByKind[.shake] ?? 0)
let fingerCount = [FalseAnswerKind.fingers1, .fingers2, .fingers3, .fingers4].reduce(0) { $0 + (countsByKind[$1] ?? 0) }
let thumbsCount = (countsByKind[.thumbsUp] ?? 0) + (countsByKind[.thumbsDown] ?? 0)
print("\(setName)\tALL_HEAD\t\(headCount)\t\(perMinute(headCount))")
print("\(setName)\tALL_FINGERS\t\(fingerCount)\t\(perMinute(fingerCount))")
print("\(setName)\tALL_THUMBS\t\(thumbsCount)\t\(perMinute(thumbsCount))")
print("\(setName)\tMINUTES\t\(String(format: "%.2f", totalMinutes))\t-")
if listsExamples {
    for kind in FalseAnswerKind.allCases {
        for example in examplesByKind[kind] ?? [] { print("example\t\(kind.rawValue)\t\(example)") }
    }
}
