//
//  quick-command-eval: how often the hand quick commands (ClickyCore HandQuickCommands.swift) fire by mistake while
//  people sign normally. Every clip is fed frame by frame (the manifest's fps, or `<clip>.times.txt`) through the same
//  detector the app runs, with the hands built the way Sign to text builds them (`HandQuickCommandHands`), and every
//  fire counts as a false trigger: nobody in these clips meant to give a command.
//
//  quick-command-eval --name <set> --manifest <manifest.csv> --clips <folder of .npy> [--split test] [--sample N]
//                     [--seed 1] [--set name=value ...] [--examples]
//      Prints, for the default book (every command on its default gesture), fires per command and per minute of
//      clip; then each gesture alone, held for the light (1.0 s) and the acting (1.2 s) hold, to choose gestures by.
//      --set changes one of HandQuickCommandSettings' numbers (stillPalmLengths=0.5, needsOnlyOneHand=0, …).
//      --examples lists the clips that fired, to look at.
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
    print("""
    usage: quick-command-eval --name <set> --manifest <manifest.csv> --clips <folder of .npy> [--split test] [--sample N] [--seed 1]
                              [--set name=value ...] [--examples]
    """)
    exit(2)
}

// MARK: - Arguments

var setName = "clips"
var manifestPath: String?
var clipsFolderPath: String?
var wantedSplit: String?
var sampleCount: Int?
var sampleSeed: UInt64 = 1
var listsExamples = false
var settings = HandQuickCommandSettings()

var argumentIndex = 1
let arguments = CommandLine.arguments
func nextArgument() -> String {
    argumentIndex += 1
    guard argumentIndex < arguments.count else { printUsageAndExit() }
    return arguments[argumentIndex]
}

func applySetting(_ assignment: String) throws {
    let parts = assignment.split(separator: "=", maxSplits: 1).map(String.init)
    guard parts.count == 2, let value = Double(parts[1]) else { throw EvaluationError("--set needs name=number, not \(assignment)") }
    switch parts[0] {
    case "lightHoldSeconds": settings.lightHoldSeconds = value
    case "actsHoldSeconds": settings.actsHoldSeconds = value
    case "sendsHoldSeconds": settings.sendsHoldSeconds = value
    case "stopsHoldSeconds": settings.stopsHoldSeconds = value
    case "stillPalmLengths": settings.stillPalmLengths = value
    case "bridgedGapSeconds": settings.bridgedGapSeconds = value
    case "cooldownSeconds": settings.cooldownSeconds = value
    case "repeatSeconds": settings.repeatSeconds = value
    case "needsOnlyOneHand": settings.needsOnlyOneHand = value != 0
    case "squeezeOpenSeconds": settings.squeezeOpenSeconds = value
    case "squeezeCloseSeconds": settings.squeezeCloseSeconds = value
    case "squeezeFistSeconds": settings.squeezeFistSeconds = value
    case "squeezeStayPalmLengths": settings.squeezeStayPalmLengths = value
    default: throw EvaluationError("--set doesn't know \(parts[0])")
    }
}

do {
    while argumentIndex < arguments.count {
        switch arguments[argumentIndex] {
        case "--name": setName = nextArgument()
        case "--manifest": manifestPath = nextArgument()
        case "--clips": clipsFolderPath = nextArgument()
        case "--split": wantedSplit = nextArgument()
        case "--sample": sampleCount = Int(nextArgument())
        case "--seed": sampleSeed = UInt64(nextArgument()) ?? 1
        case "--set": try applySetting(nextArgument())
        case "--examples": listsExamples = true
        default: printUsageAndExit()
        }
        argumentIndex += 1
    }
} catch {
    print("quick-command-eval: \(error)")
    exit(2)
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

struct LoadedClip {
    var clipID: String
    /// Hands per frame, as the app builds them.
    var handsPerFrame: [[HandPose]]
    var times: [Double]
    var seconds: Double
}

var rows: [ClipRow]
do {
    rows = try readClipRows(path: manifestPath)
} catch {
    print("quick-command-eval: \(error)")
    exit(1)
}
if let wantedSplit { rows = rows.filter { $0.split == wantedSplit } }
let clipsFolderURL = URL(fileURLWithPath: (clipsFolderPath as NSString).expandingTildeInPath)
rows = rows.filter { FileManager.default.fileExists(atPath: clipsFolderURL.appendingPathComponent("\($0.clipID).npy").path) }
rows.sort { $0.clipID < $1.clipID }
if let sampleCount, sampleCount < rows.count { rows = Array(seededShuffle(rows, seed: sampleSeed).prefix(sampleCount)) }

var clips: [LoadedClip] = []
for row in rows {
    let clipURL = clipsFolderURL.appendingPathComponent("\(row.clipID).npy")
    guard let frames = try? SignLandmarkClipFile.read(from: clipURL), !frames.isEmpty else { continue }
    let framesPerSecond = row.framesPerSecond > 0 ? row.framesPerSecond : 30
    let times = frameTimesBeside(clipURL: clipURL).flatMap { $0.count == frames.count ? $0 : nil }
        ?? frames.indices.map { Double($0) / framesPerSecond }
    let hands = frames.map { HandQuickCommandHands.hands(in: $0, pictureWidth: row.width, pictureHeight: row.height) }
    let seconds = (times.last ?? 0) - (times.first ?? 0) + 1 / framesPerSecond
    clips.append(LoadedClip(clipID: row.clipID, handsPerFrame: hands, times: times, seconds: seconds))
}
let totalMinutes = clips.reduce(0) { $0 + $1.seconds } / 60
let framesWithOneHand = clips.reduce(0) { $0 + $1.handsPerFrame.filter { $0.count == 1 }.count }
let framesWithTwoHands = clips.reduce(0) { $0 + $1.handsPerFrame.filter { $0.count >= 2 }.count }
let allFrames = clips.reduce(0) { $0 + $1.handsPerFrame.count }

/// Every fire of one book over every clip (a fresh detector per clip, as each clip is its own sitting).
func detections(book: HandQuickCommandBook) -> [(clipID: String, detection: HandQuickCommandDetection)] {
    var found: [(String, HandQuickCommandDetection)] = []
    for clip in clips {
        var detector = HandQuickCommandDetector(settings: settings, book: book)
        for (hands, time) in zip(clip.handsPerFrame, clip.times) {
            if let detection = detector.observe(hands: hands, at: time) { found.append((clip.clipID, detection)) }
        }
    }
    return found
}

func perMinute(_ count: Int) -> String { totalMinutes > 0 ? String(format: "%.2f", Double(count) / totalMinutes) : "-" }

print("# \(setName): \(clips.count) clips, \(String(format: "%.1f", totalMinutes)) minutes, frames with one hand \(framesWithOneHand)/\(allFrames), two hands \(framesWithTwoHands)/\(allFrames)")
print("# settings: \(settings)")

// The default book: what the app does.
let defaultFires = detections(book: .defaults)
print("set\tcommand\tgesture\tfires\tper_minute\tfirst_fires_only")
for command in HandQuickCommand.allCases {
    let fires = defaultFires.filter { $0.detection.command == command }
    let firstFires = fires.filter { !$0.detection.isRepeat }
    print("\(setName)\t\(command.rawValue)\t\(command.defaultGesture.rawValue)\t\(fires.count)\t\(perMinute(fires.count))\t\(perMinute(firstFires.count))")
}
let actingFires = defaultFires.filter { $0.detection.command.weight == .acts || $0.detection.command.weight == .sends }
print("\(setName)\tALL_ACTING\t-\t\(actingFires.count)\t\(perMinute(actingFires.count))\t-")
print("\(setName)\tALL\t-\t\(defaultFires.count)\t\(perMinute(defaultFires.count))\t\(perMinute(defaultFires.filter { !$0.detection.isRepeat }.count))")

if listsExamples {
    for command in HandQuickCommand.allCases {
        let fires = defaultFires.filter { $0.detection.command == command && !$0.detection.isRepeat }
        for fire in fires.prefix(6) {
            print("example\t\(command.rawValue)\t\(fire.clipID)\tat \(String(format: "%.2f", fire.detection.time)) s (gesture from \(String(format: "%.2f", fire.detection.gestureStartTime)) s)")
        }
    }
}

// Each gesture alone, at the light and the acting hold, to choose gestures by.
print("set\tgesture_alone\tfires_at_light_hold\tper_minute_light\tfires_at_acting_hold\tper_minute_acting")
for gesture in HandQuickGesture.allCases {
    let lightCommand: HandQuickCommand
    let actingCommand: HandQuickCommand
    switch gesture {
    case .squeeze: lightCommand = .click; actingCommand = .click
    case .squeezeTwice: lightCommand = .doubleClick; actingCommand = .doubleClick
    default: lightCommand = .back; actingCommand = .close
    }
    let lightFires = detections(book: HandQuickCommandBook(gestureByCommand: [lightCommand: gesture])).count
    let actingFires = detections(book: HandQuickCommandBook(gestureByCommand: [actingCommand: gesture])).count
    print("\(setName)\t\(gesture.rawValue)\t\(lightFires)\t\(perMinute(lightFires))\t\(actingFires)\t\(perMinute(actingFires))")
}

// How often each shape shows at all (single frames with one hand), so a gesture that never fires is known to be rare
// in signing rather than never read on real hands.
print("set\tshape\tframes\tshare_of_one_hand_frames")
var framesByShape: [HandQuickShape: Int] = [:]
for clip in clips {
    for hands in clip.handsPerFrame where hands.count == 1 {
        if let shape = HandQuickShapeReader.read(hands[0]) { framesByShape[shape, default: 0] += 1 }
    }
}
for shape in HandQuickShape.allCases {
    let count = framesByShape[shape] ?? 0
    print("\(setName)\t\(shape.rawValue)\t\(count)\t\(String(format: "%.4f", framesWithOneHand > 0 ? Double(count) / Double(framesWithOneHand) : 0))")
}
