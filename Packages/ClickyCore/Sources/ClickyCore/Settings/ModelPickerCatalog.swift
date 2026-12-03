//
//  ModelPickerCatalog.swift
//  ClickyCore
//
//  The rules behind the one model picker (the composer's chip, bot settings, Pointer Assistant's settings, the run card):
//  every subscription, API key and local server becomes a group of model rows with quiet capability tags, a "New" mark
//  for a model that first appeared on this Mac in the last week, and the source's state folded into one word
//  (not installed, signed out, needs an update, ready). Searching is case-insensitive over label, id and group name.
//  The app adapts its two lists (`BrainCatalog` for Pointer Assistant, `BotModels` / `HarnessCenter` for bots) into
//  `ModelPickerSourceInput`s; nothing here touches either store.
//
//  Keeping current like T3 Code does (owner, 3 Dec: "new models are added instantly as soon as the CLI is upgraded"):
//  `CLIFingerprint` notices a command-line tool changed on disk, `CLIUpdateCommand` works out how it was installed and
//  the command that updates it, and `CLIVersionAdvice` compares its version with the npm registry's latest.
//

import Foundation

// MARK: - Source state

/// One word for a source in the picker. The order of the cases is the order they're checked in.
public enum ModelPickerSourceState: Equatable {
    case checking
    case notInstalled
    case signedOut
    case needsUpdate(installed: String, latest: String)
    case ready(caption: String)

    /// A bot can be moved here now (an outdated CLI still runs).
    public var isUsable: Bool {
        switch self {
        case .ready, .needsUpdate: return true
        case .checking, .notInstalled, .signedOut: return false
        }
    }

    /// The small word beside the group's name.
    public var word: String {
        switch self {
        case .checking: return "Checking…"
        case .notInstalled: return "Not installed"
        case .signedOut: return "Not connected"
        case .needsUpdate(_, let latest): return "Update to \(latest)"
        case .ready(let caption): return caption
        }
    }

    /// A short key for tests and the inbox.
    public var key: String {
        switch self {
        case .checking: return "checking"
        case .notInstalled: return "notInstalled"
        case .signedOut: return "signedOut"
        case .needsUpdate: return "needsUpdate"
        case .ready: return "ready"
        }
    }

    /// Folds a harness check and its version advice into one state: checking, then not installed, then signed out,
    /// then outdated, else ready.
    public static func fold(brain: BrainSourceState, advice: CLIVersionAdvice?) -> ModelPickerSourceState {
        switch brain {
        case .checking: return .checking
        case .notInstalled: return .notInstalled
        case .signedOut: return .signedOut
        case .signedIn, .ready, .onAPIKey:
            if case .needsUpdate(let installed, let latest)? = advice { return .needsUpdate(installed: installed, latest: latest) }
            return .ready(caption: brain.caption)
        }
    }
}

// MARK: - Catalog

/// What the app hands the catalog for one source.
public struct ModelPickerSourceInput: Equatable {
    public enum Kind: String, Equatable { case subscription, apiKey, localServer }
    /// The engine value a bot saves ("claude", "codex", "api:openai") or a Pointer Assistant brain id.
    public let id: String
    public let label: String
    public let logoID: String
    public let kind: Kind
    public let state: ModelPickerSourceState
    /// Model ids with labels, in the source's own order (usually newest first).
    public let models: [(id: String, label: String)]
    /// The engine the effort and capability rules are read for ("claude", "codex", "api:openai").
    public let engine: String
    /// Effort levels each model offers on this source, when the source lists them per model.
    public let effortsByModel: [String: [String]]

    public init(id: String, label: String, logoID: String, kind: Kind, state: ModelPickerSourceState,
                models: [(id: String, label: String)], engine: String? = nil, effortsByModel: [String: [String]] = [:]) {
        self.id = id
        self.label = label
        self.logoID = logoID
        self.kind = kind
        self.state = state
        self.models = models
        self.engine = engine ?? id
        self.effortsByModel = effortsByModel
    }

    public static func == (lhs: ModelPickerSourceInput, rhs: ModelPickerSourceInput) -> Bool {
        lhs.id == rhs.id && lhs.label == rhs.label && lhs.state == rhs.state && lhs.kind == rhs.kind
            && lhs.models.map(\.id) == rhs.models.map(\.id) && lhs.models.map(\.label) == rhs.models.map(\.label)
    }
}

public struct ModelPickerRow: Equatable, Identifiable {
    /// "<group id>|<model id>": unique across groups.
    public var id: String { "\(groupID)|\(modelID)" }
    public let groupID: String
    public let modelID: String
    public let label: String
    public let tags: [String]
    public let hint: String?
    public let isNew: Bool
    public let isCurrent: Bool
}

public struct ModelPickerGroup: Equatable, Identifiable {
    public let id: String
    public let label: String
    public let logoID: String
    public let kind: ModelPickerSourceInput.Kind
    public let state: ModelPickerSourceState
    public let rows: [ModelPickerRow]
}

public enum ModelPickerCatalog {
    /// Groups in picker order: usable sources first (the current one's group leads its tier), each keeping the app's
    /// order otherwise; inside a group, models that appeared on this Mac most recently come first, then the source's order.
    public static func build(sources: [ModelPickerSourceInput], seen: SeenModels, now: Date,
                             currentSource: String?, currentModel: String?) -> [ModelPickerGroup] {
        let groups = sources.map { source -> ModelPickerGroup in
            let indexed = source.models.enumerated().map { (offset: $0.offset, model: $0.element) }
            let ordered = indexed.sorted { lhs, rhs in
                let left = seen.firstSeen(group: source.id, model: lhs.model.id) ?? .distantPast
                let right = seen.firstSeen(group: source.id, model: rhs.model.id) ?? .distantPast
                if left != right { return left > right }
                return lhs.offset < rhs.offset
            }
            let rows = ordered.map { entry in
                ModelPickerRow(groupID: source.id, modelID: entry.model.id, label: entry.model.label,
                               tags: tags(engine: source.engine, model: entry.model.id, kind: source.kind, listedEfforts: source.effortsByModel[entry.model.id] ?? []),
                               hint: ModelEffort.modelHint(engine: source.engine, model: entry.model.id),
                               isNew: seen.isNew(group: source.id, model: entry.model.id, now: now),
                               isCurrent: source.id == currentSource && entry.model.id == currentModel)
            }
            return ModelPickerGroup(id: source.id, label: source.label, logoID: source.logoID, kind: source.kind, state: source.state, rows: rows)
        }
        let indexed = groups.enumerated().map { (offset: $0.offset, group: $0.element) }
        return indexed.sorted { lhs, rhs in
            let leftTier = tier(lhs.group, currentSource: currentSource)
            let rightTier = tier(rhs.group, currentSource: currentSource)
            if leftTier != rightTier { return leftTier < rightTier }
            return lhs.offset < rhs.offset
        }.map(\.group)
    }

    private static func tier(_ group: ModelPickerGroup, currentSource: String?) -> Int {
        if group.id == currentSource { return 0 }
        return group.state.isUsable ? 1 : 2
    }

    /// The groups whose rows match `query` (case-insensitive, in label, id or the group's name). Empty query: all of them.
    /// A group whose name matches keeps every row; a group with no matching row is left out unless it isn't usable
    /// and its name matches (so "codex" still finds an Install row).
    public static func filter(_ groups: [ModelPickerGroup], query: String) -> [ModelPickerGroup] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return groups }
        return groups.compactMap { group in
            let groupText = "\(group.label) \(group.id)".lowercased()
            let rows = group.rows.filter { row in
                let text = "\(row.label) \(row.modelID) \(groupText)".lowercased()
                return words.allSatisfy { text.contains($0) }
            }
            if !rows.isEmpty {
                return ModelPickerGroup(id: group.id, label: group.label, logoID: group.logoID, kind: group.kind, state: group.state, rows: rows)
            }
            if words.allSatisfy({ groupText.contains($0) }) {
                return ModelPickerGroup(id: group.id, label: group.label, logoID: group.logoID, kind: group.kind, state: group.state, rows: [])
            }
            return nil
        }
    }

    /// Quiet capability tags: the context window when known, effort, thinking and fast mode.
    public static func tags(engine: String, model: String, kind: ModelPickerSourceInput.Kind, listedEfforts: [String]) -> [String] {
        var tags: [String] = []
        if kind != .localServer, !model.isEmpty {
            tags.append(windowWords(ContextBudget.windowTokens(model: model, isLocalServer: false)))
        }
        if !ModelEffort.levels(engine: engine, model: model, engineListed: listedEfforts).isEmpty { tags.append("Effort") }
        if engine == "claude", !model.lowercased().contains("haiku") { tags.append("Thinking") }
        if (engine == "claude" || engine == "api:anthropic"), ClaudeFastMode.supports(model: model) { tags.append("Fast") }
        return tags
    }

    static func windowWords(_ tokens: Int) -> String {
        tokens >= 1_000_000 ? "\(tokens / 1_000_000)M" : "\(tokens / 1_000)K"
    }
}

// MARK: - New models

/// When each model first appeared on this Mac (`v4.models.seen`). A model is "new" for seven days after that. The first
/// time a source is seen at all, everything it lists is taken as old, so nothing is "new" on day one or right after
/// installing a CLI.
public struct SeenModels: Codable, Equatable {
    public static let defaultsKey = "v4.models.seen"
    public static let newForSeconds: TimeInterval = 7 * 24 * 3600

    /// "<group>|<model>" → first seen. Seeded entries hold `distantPast`.
    public private(set) var firstSeenByKey: [String: Date]
    /// Sources seen at least once.
    public private(set) var knownGroups: Set<String>

    public init(firstSeenByKey: [String: Date] = [:], knownGroups: Set<String> = []) {
        self.firstSeenByKey = firstSeenByKey
        self.knownGroups = knownGroups
    }

    public func firstSeen(group: String, model: String) -> Date? { firstSeenByKey["\(group)|\(model)"] }

    public func isNew(group: String, model: String, now: Date) -> Bool {
        guard let first = firstSeen(group: group, model: model), first != .distantPast else { return false }
        return now.timeIntervalSince(first) < Self.newForSeconds
    }

    /// Takes in what each source lists now. Returns the models that are new to this Mac (never on a source's first look).
    @discardableResult
    public mutating func record(group: String, models: [String], now: Date) -> [String] {
        // An empty list (a source not read yet) isn't a first look: its first real list will be.
        guard models.contains(where: { !$0.isEmpty }) else { return [] }
        let firstLook = !knownGroups.contains(group)
        knownGroups.insert(group)
        var fresh: [String] = []
        for model in models where !model.isEmpty {
            let key = "\(group)|\(model)"
            guard firstSeenByKey[key] == nil else { continue }
            firstSeenByKey[key] = firstLook ? .distantPast : now
            if !firstLook { fresh.append(model) }
        }
        return fresh
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }
    public static func decoded(_ data: Data?) -> SeenModels {
        guard let data, let seen = try? JSONDecoder().decode(SeenModels.self, from: data) else { return SeenModels() }
        return seen
    }
}

// MARK: - Noticing a CLI changed

/// A command-line tool's file on disk: enough to notice an upgrade without running it.
public struct CLIFingerprint: Codable, Equatable {
    public let resolvedPath: String
    public let size: UInt64
    public let modified: TimeInterval
    public let inode: UInt64

    public init(resolvedPath: String, size: UInt64, modified: TimeInterval, inode: UInt64) {
        self.resolvedPath = resolvedPath
        self.size = size
        self.modified = modified
        self.inode = inode
    }

    /// Reads it with one stat of the symlink's target. nil when there's no file.
    public static func read(path: String) -> CLIFingerprint? {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved) else { return nil }
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return CLIFingerprint(resolvedPath: resolved, size: size, modified: modified, inode: inode)
    }

    /// A first look is not a change; a tool that went away is.
    public static func changed(old: CLIFingerprint?, new: CLIFingerprint?) -> Bool {
        guard let old else { return false }
        return old != new
    }
}

// MARK: - Updating a CLI

/// How a CLI got onto this Mac, read from where its binary really lives (T3 Code's maintenance resolver, simplified).
public enum CLIInstallMethod: Equatable {
    case native
    case npm(prefix: String)
    case pnpm
    case bun
    case homebrewFormula(String)
    case homebrewCask(String)
    /// A version manager (mise) pins it: updating means editing its config, so there's no command.
    case versionManager
    case unknown

    public static func of(resolvedPath: String, harness: String) -> CLIInstallMethod {
        let slash = resolvedPath.replacingOccurrences(of: "\\", with: "/")
        let lower = slash.lowercased()
        if lower.contains("/mise/installs/") && !lower.contains("/mise/installs/node/") { return .versionManager }
        if lower.contains("/mise/shims/") { return .versionManager }
        if isNative(lower: lower, harness: harness) { return .native }
        if lower.contains("/.bun/") { return .bun }
        if lower.contains("/.local/share/pnpm/") || lower.contains("/library/pnpm/") || lower.contains("/pnpm/global/") { return .pnpm }
        if let package = CLIUpdateCommand.npmPackage(for: harness) {
            let segment = "/lib/node_modules/\(package.lowercased())/"
            if let range = lower.range(of: segment, options: .backwards) {
                let prefix = String(slash[..<slash.index(slash.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: range.lowerBound))])
                return .npm(prefix: prefix.isEmpty ? "/" : prefix)
            }
        }
        if let match = lower.range(of: #"/(cellar|caskroom)/[^/]+/"#, options: .regularExpression) {
            let part = slash[match].split(separator: "/").map(String.init)
            if part.count >= 2 { return part[0].lowercased() == "cellar" ? .homebrewFormula(part[1]) : .homebrewCask(part[1]) }
        }
        return .unknown
    }

    private static func isNative(lower: String, harness: String) -> Bool {
        switch harness {
        case "claude": return lower.hasSuffix("/.local/bin/claude") || lower.contains("/.local/share/claude/")
        case "codex": return lower.contains("/packages/standalone/")
        case "opencode": return lower.contains("/.opencode/bin/")
        case "cursor": return lower.contains("/.local/share/cursor-agent/") || lower.hasSuffix("/.local/bin/cursor-agent")
        case "grok": return lower.contains("/.grok/bin/")
        default: return false
        }
    }
}

public enum CLIUpdateCommand {
    /// The npm package each CLI is published as (the registry's `latest` is what "outdated" is measured against).
    public static func npmPackage(for harness: String) -> String? {
        switch harness {
        case "claude": return "@anthropic-ai/claude-code"
        case "codex": return "@openai/codex"
        case "opencode": return "opencode-ai"
        case "gemini": return "@google/gemini-cli"
        default: return nil
        }
    }

    /// The command that updates `harness` installed at `resolvedPath`, or nil when only the owner can (a version manager,
    /// or an install Vello can't place).
    public static func command(harness: String, resolvedPath: String) -> String? {
        let method = CLIInstallMethod.of(resolvedPath: resolvedPath, harness: harness)
        let package = npmPackage(for: harness)
        switch method {
        case .native:
            switch harness {
            case "claude": return "claude update"
            case "codex": return "codex update"
            case "opencode": return "opencode upgrade"
            case "cursor": return "cursor-agent update"
            default: return nil
            }
        case .npm(let prefix):
            guard let package else { return nil }
            return prefix == "/usr/local" || prefix == "/opt/homebrew"
                ? "npm install -g \(package)@latest"
                : "npm install -g --prefix \(quoted(prefix)) \(package)@latest"
        case .pnpm: return package.map { "pnpm add -g \($0)@latest" }
        case .bun: return package.map { "bun add -g \($0)@latest" }
        case .homebrewFormula(let name): return "brew upgrade \(name)"
        case .homebrewCask(let name): return "brew upgrade --cask \(name)"
        case .versionManager, .unknown:
            // OpenCode updates itself wherever it came from.
            return harness == "opencode" ? "opencode upgrade" : nil
        }
    }

    private static func quoted(_ text: String) -> String {
        text.contains(" ") ? "'\(text.replacingOccurrences(of: "'", with: "'\\''"))'" : text
    }
}

// MARK: - Version advice

public enum CLIVersionAdvice: Equatable {
    case current
    case needsUpdate(installed: String, latest: String)
    case unknown

    /// Compares an installed version ("2.1.312", "v0.165.0", "codex-cli 0.165.0") with the registry's latest.
    public static func of(installed: String?, latest: String?) -> CLIVersionAdvice {
        guard let installed, let latest, let have = SemanticVersion(installed), let newest = SemanticVersion(latest) else { return .unknown }
        return have < newest ? .needsUpdate(installed: have.text, latest: newest.text) : .current
    }
}

/// A version's numbers and whether it's a pre-release, read leniently.
public struct SemanticVersion: Comparable {
    public let numbers: [Int]
    public let preRelease: String?

    public var text: String { numbers.map(String.init).joined(separator: ".") + (preRelease.map { "-\($0)" } ?? "") }

    /// "v1.2.3", "codex-cli 0.165.0", "2.1.312 (Claude Code)", "1.2.0-beta.1": the first run of digits and dots, and a
    /// "-suffix" right after it.
    public init?(_ raw: String) {
        let characters = Array(raw)
        guard let start = characters.firstIndex(where: \.isNumber) else { return nil }
        var end = start
        while end < characters.count, characters[end].isNumber || characters[end] == "." { end += 1 }
        let core = String(characters[start..<end]).split(separator: ".").compactMap { Int($0) }
        guard !core.isEmpty else { return nil }
        numbers = core
        if end < characters.count, characters[end] == "-" {
            var suffixEnd = end + 1
            while suffixEnd < characters.count, !characters[suffixEnd].isWhitespace, characters[suffixEnd] != "(" { suffixEnd += 1 }
            let suffix = String(characters[(end + 1)..<suffixEnd])
            preRelease = suffix.isEmpty ? nil : suffix
        } else {
            preRelease = nil
        }
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        let length = max(lhs.numbers.count, rhs.numbers.count)
        for index in 0..<length {
            let left = index < lhs.numbers.count ? lhs.numbers[index] : 0
            let right = index < rhs.numbers.count ? rhs.numbers[index] : 0
            if left != right { return left < right }
        }
        switch (lhs.preRelease, rhs.preRelease) {
        case (nil, nil), (nil, _?): return false
        case (_?, nil): return true
        case (let left?, let right?): return left.compare(right, options: .numeric) == .orderedAscending
        }
    }

    public static func == (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool { !(lhs < rhs) && !(rhs < lhs) }
}

// MARK: - Prompts shown once

/// Which "update" / "connect" prompts have been shown, per harness and version, so each shows once.
public enum CLIPromptMemory {
    public static let defaultsKey = "v4.models.promptsShown"

    public static func key(harness: String, state: ModelPickerSourceState) -> String? {
        switch state {
        case .needsUpdate(_, let latest): return "\(harness)|update|\(latest)"
        case .signedOut: return "\(harness)|connect"
        default: return nil
        }
    }
}
