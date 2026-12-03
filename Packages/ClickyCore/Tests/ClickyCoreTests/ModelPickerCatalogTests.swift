import Foundation
import Testing
@testable import ClickyCore

struct ModelPickerCatalogTests {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    private func sources() -> [ModelPickerSourceInput] {
        [
            ModelPickerSourceInput(id: "cursor", label: "Cursor", logoID: "cursor", kind: .subscription, state: .signedOut,
                                   models: [("gpt-5", "GPT-5")]),
            ModelPickerSourceInput(id: "claude", label: "Claude Code", logoID: "claude", kind: .subscription, state: .ready(caption: "Signed in"),
                                   models: [("claude-opus-5-5", "Claude Opus 5.5"), ("claude-sonnet-5-5", "Claude Sonnet 5.5"), ("claude-haiku-5-5", "Claude Haiku 5.5")]),
            ModelPickerSourceInput(id: "codex", label: "Codex", logoID: "codex", kind: .subscription, state: .ready(caption: "Signed in"),
                                   models: [("gpt-5.5-codex", "GPT-5.5 Codex")], effortsByModel: ["gpt-5.5-codex": ["low", "high"]]),
            ModelPickerSourceInput(id: "api:lmstudio", label: "LM Studio", logoID: "lmstudio", kind: .localServer, state: .ready(caption: "Running"),
                                   models: [("qwen3-27b", "qwen3-27b")]),
        ]
    }

    @Test func readyGroupsComeFirstAndCurrentLeads() {
        let groups = ModelPickerCatalog.build(sources: sources(), seen: SeenModels(), now: now, currentSource: "codex", currentModel: "gpt-5.5-codex")
        #expect(groups.map(\.id) == ["codex", "claude", "api:lmstudio", "cursor"])
        #expect(groups[0].rows.first?.isCurrent == true)
        #expect(groups[1].rows.allSatisfy { !$0.isCurrent })
    }

    @Test func searchIsCaseInsensitiveOverLabelIdAndGroup() {
        let groups = ModelPickerCatalog.build(sources: sources(), seen: SeenModels(), now: now, currentSource: nil, currentModel: nil)
        #expect(ModelPickerCatalog.filter(groups, query: "").count == groups.count)
        #expect(ModelPickerCatalog.filter(groups, query: "   ").count == groups.count)
        let opus = ModelPickerCatalog.filter(groups, query: "OPUS")
        #expect(opus.map(\.id) == ["claude"])
        #expect(opus[0].rows.map(\.modelID) == ["claude-opus-5-5"])
        // By id.
        #expect(ModelPickerCatalog.filter(groups, query: "sonnet-5-5").first?.rows.count == 1)
        // By group name: every row of the group.
        #expect(ModelPickerCatalog.filter(groups, query: "claude code").first?.rows.count == 3)
        // Two words both have to match.
        #expect(ModelPickerCatalog.filter(groups, query: "claude haiku").first?.rows.map(\.modelID) == ["claude-haiku-5-5"])
        // A source that isn't usable still shows by name, so its Connect row is found.
        #expect(ModelPickerCatalog.filter(groups, query: "cursor").map(\.id) == ["cursor"])
        #expect(ModelPickerCatalog.filter(groups, query: "nothing-like-this").isEmpty)
    }

    @Test func capabilityTags() {
        let claude = ModelPickerCatalog.tags(engine: "claude", model: "claude-opus-5-5", kind: .subscription, listedEfforts: [])
        #expect(claude == ["200K", "Effort", "Thinking", "Fast"])
        let haiku = ModelPickerCatalog.tags(engine: "claude", model: "claude-haiku-5-5", kind: .subscription, listedEfforts: [])
        #expect(haiku == ["200K"])
        let codex = ModelPickerCatalog.tags(engine: "codex", model: "gpt-5.5-codex", kind: .subscription, listedEfforts: ["low"])
        #expect(codex == ["400K", "Effort"])
        let gemini = ModelPickerCatalog.tags(engine: "gemini", model: "gemini-3-pro", kind: .subscription, listedEfforts: [])
        #expect(gemini == ["1M"])
        let local = ModelPickerCatalog.tags(engine: "api:lmstudio", model: "qwen3", kind: .localServer, listedEfforts: [])
        #expect(local.isEmpty)
    }

    @Test func newestFirstInsideAGroup() {
        var seen = SeenModels()
        seen.record(group: "claude", models: ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"], now: now.addingTimeInterval(-86_400 * 30))
        seen.record(group: "claude", models: ["claude-fable-6"], now: now.addingTimeInterval(-3600))
        var input = sources()
        input[1] = ModelPickerSourceInput(id: "claude", label: "Claude Code", logoID: "claude", kind: .subscription, state: .ready(caption: "Signed in"),
                                          models: [("claude-opus-5-5", "Opus"), ("claude-sonnet-5-5", "Sonnet"), ("claude-haiku-5-5", "Haiku"), ("claude-fable-6", "Fable 6")])
        let claude = ModelPickerCatalog.build(sources: input, seen: seen, now: now, currentSource: nil, currentModel: nil).first { $0.id == "claude" }!
        #expect(claude.rows.map(\.modelID) == ["claude-fable-6", "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"])
        #expect(claude.rows.map(\.isNew) == [true, false, false, false])
    }
}

struct SeenModelsTests {
    private let day: TimeInterval = 86_400
    private let start = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func dayOneSeedsEverythingAsOld() {
        var seen = SeenModels()
        let fresh = seen.record(group: "codex", models: ["a", "b"], now: start)
        #expect(fresh.isEmpty)
        #expect(!seen.isNew(group: "codex", model: "a", now: start))
        #expect(!seen.isNew(group: "codex", model: "b", now: start.addingTimeInterval(day)))
    }

    @Test func aModelThatAppearsLaterIsNewForSevenDays() {
        var seen = SeenModels()
        seen.record(group: "codex", models: ["a"], now: start)
        let fresh = seen.record(group: "codex", models: ["a", "b"], now: start.addingTimeInterval(day))
        #expect(fresh == ["b"])
        #expect(seen.isNew(group: "codex", model: "b", now: start.addingTimeInterval(day)))
        #expect(seen.isNew(group: "codex", model: "b", now: start.addingTimeInterval(day * 7.9)))
        #expect(!seen.isNew(group: "codex", model: "b", now: start.addingTimeInterval(day * 8.1)))
        // Seeing it again doesn't restart the week.
        seen.record(group: "codex", models: ["b"], now: start.addingTimeInterval(day * 5))
        #expect(seen.firstSeen(group: "codex", model: "b") == start.addingTimeInterval(day))
    }

    @Test func aNewSourceIsSeededToo() {
        var seen = SeenModels()
        seen.record(group: "codex", models: ["a"], now: start)
        // Installing Cursor a week later: its models aren't all "new".
        #expect(seen.record(group: "cursor", models: ["x", "y"], now: start.addingTimeInterval(day * 7)).isEmpty)
        #expect(!seen.isNew(group: "cursor", model: "x", now: start.addingTimeInterval(day * 7)))
        // A source whose list is still empty: its first real list is its first look.
        #expect(seen.record(group: "opencode", models: [], now: start).isEmpty)
        #expect(seen.record(group: "opencode", models: ["m"], now: start.addingTimeInterval(day)).isEmpty)
    }

    @Test func roundTripsThroughDefaultsData() {
        var seen = SeenModels()
        seen.record(group: "codex", models: ["a"], now: start)
        seen.record(group: "codex", models: ["b"], now: start.addingTimeInterval(day))
        let back = SeenModels.decoded(seen.encoded())
        #expect(back == seen)
        #expect(SeenModels.decoded(nil) == SeenModels())
        #expect(SeenModels.decoded(Data("junk".utf8)) == SeenModels())
    }
}

struct CLIFingerprintTests {
    @Test func changeRules() {
        let base = CLIFingerprint(resolvedPath: "/a/codex", size: 10, modified: 100, inode: 7)
        #expect(!CLIFingerprint.changed(old: nil, new: base))
        #expect(!CLIFingerprint.changed(old: nil, new: nil))
        #expect(!CLIFingerprint.changed(old: base, new: base))
        #expect(CLIFingerprint.changed(old: base, new: CLIFingerprint(resolvedPath: "/a/codex", size: 11, modified: 100, inode: 7)))
        #expect(CLIFingerprint.changed(old: base, new: CLIFingerprint(resolvedPath: "/a/codex", size: 10, modified: 101, inode: 7)))
        #expect(CLIFingerprint.changed(old: base, new: CLIFingerprint(resolvedPath: "/a/codex", size: 10, modified: 100, inode: 8)))
        #expect(CLIFingerprint.changed(old: base, new: CLIFingerprint(resolvedPath: "/b/codex", size: 10, modified: 100, inode: 7)))
        #expect(CLIFingerprint.changed(old: base, new: nil))
    }

    @Test func readsAFileThroughItsSymlink() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cli-fp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let real = folder.appendingPathComponent("real-codex")
        try Data("one".utf8).write(to: real)
        let link = folder.appendingPathComponent("codex")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let first = try #require(CLIFingerprint.read(path: link.path))
        #expect(first.resolvedPath.hasSuffix("real-codex"))
        #expect(first.size == 3)
        try Data("two two".utf8).write(to: real)
        #expect(CLIFingerprint.changed(old: first, new: CLIFingerprint.read(path: link.path)))
        #expect(CLIFingerprint.read(path: folder.appendingPathComponent("none").path) == nil)
    }
}

struct CLIUpdateCommandTests {
    @Test func commandPerInstallPath() {
        #expect(CLIUpdateCommand.command(harness: "claude", resolvedPath: "/Users/a/.local/share/claude/versions/2.1.3") == "claude update")
        #expect(CLIUpdateCommand.command(harness: "claude", resolvedPath: "/Users/a/.local/bin/claude") == "claude update")
        #expect(CLIUpdateCommand.command(harness: "claude", resolvedPath: "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js")
                == "npm install -g @anthropic-ai/claude-code@latest")
        #expect(CLIUpdateCommand.command(harness: "codex", resolvedPath: "/Users/a/.npm-global/lib/node_modules/@openai/codex/bin/codex.js")
                == "npm install -g --prefix /Users/a/.npm-global @openai/codex@latest")
        #expect(CLIUpdateCommand.command(harness: "codex", resolvedPath: "/Users/a/.codex/packages/standalone/0.1/codex") == "codex update")
        #expect(CLIUpdateCommand.command(harness: "codex", resolvedPath: "/opt/homebrew/Caskroom/codex/0.165.0/codex") == "brew upgrade --cask codex")
        #expect(CLIUpdateCommand.command(harness: "gemini", resolvedPath: "/opt/homebrew/Cellar/gemini-cli/0.9.0/bin/gemini") == "brew upgrade gemini-cli")
        #expect(CLIUpdateCommand.command(harness: "gemini", resolvedPath: "/Users/a/.bun/install/global/node_modules/@google/gemini-cli/dist/index.js")
                == "bun add -g @google/gemini-cli@latest")
        #expect(CLIUpdateCommand.command(harness: "codex", resolvedPath: "/Users/a/Library/pnpm/global/5/node_modules/@openai/codex/bin/codex.js")
                == "pnpm add -g @openai/codex@latest")
        #expect(CLIUpdateCommand.command(harness: "opencode", resolvedPath: "/Users/a/.opencode/bin/opencode") == "opencode upgrade")
        #expect(CLIUpdateCommand.command(harness: "cursor", resolvedPath: "/Users/a/.local/share/cursor-agent/versions/1/cursor-agent") == "cursor-agent update")
        // A version manager pins it: no command.
        #expect(CLIUpdateCommand.command(harness: "codex", resolvedPath: "/Users/a/.local/share/mise/installs/codex/0.1/bin/codex") == nil)
        #expect(CLIUpdateCommand.command(harness: "claude", resolvedPath: "/somewhere/odd/claude") == nil)
        #expect(CLIUpdateCommand.command(harness: "codex", resolvedPath: "/Users/a my/npm/lib/node_modules/@openai/codex/bin/codex.js")
                == "npm install -g --prefix '/Users/a my/npm' @openai/codex@latest")
    }

    @Test func installMethodIsReadFromThePath() {
        #expect(CLIInstallMethod.of(resolvedPath: "/usr/local/lib/node_modules/@openai/codex/bin/codex.js", harness: "codex") == .npm(prefix: "/usr/local"))
        #expect(CLIInstallMethod.of(resolvedPath: "/Users/a/.local/share/mise/installs/node/22/lib/node_modules/@openai/codex/bin/codex.js", harness: "codex")
                == .npm(prefix: "/Users/a/.local/share/mise/installs/node/22"))
        #expect(CLIInstallMethod.of(resolvedPath: "/x/fake-bin/codex", harness: "codex") == .unknown)
    }
}

struct CLIVersionAdviceTests {
    @Test func compareEdgeCases() {
        #expect(CLIVersionAdvice.of(installed: "0.165.0", latest: "0.166.0") == .needsUpdate(installed: "0.165.0", latest: "0.166.0"))
        #expect(CLIVersionAdvice.of(installed: "v0.165.0", latest: "0.165.0") == .current)
        #expect(CLIVersionAdvice.of(installed: "codex-cli 0.165.0", latest: "0.165.1") == .needsUpdate(installed: "0.165.0", latest: "0.165.1"))
        #expect(CLIVersionAdvice.of(installed: "2.1.312 (Claude Code)", latest: "2.1.400") == .needsUpdate(installed: "2.1.312", latest: "2.1.400"))
        #expect(CLIVersionAdvice.of(installed: "2.10.0", latest: "2.9.9") == .current)
        #expect(CLIVersionAdvice.of(installed: "1.2", latest: "1.2.0") == .current)
        #expect(CLIVersionAdvice.of(installed: "1.2.0-beta.1", latest: "1.2.0") == .needsUpdate(installed: "1.2.0-beta.1", latest: "1.2.0"))
        #expect(CLIVersionAdvice.of(installed: "1.2.0", latest: "1.2.0-beta.2") == .current)
        #expect(CLIVersionAdvice.of(installed: "1.2.0-beta.2", latest: "1.2.0-beta.10") == .needsUpdate(installed: "1.2.0-beta.2", latest: "1.2.0-beta.10"))
        #expect(CLIVersionAdvice.of(installed: nil, latest: "1.0") == .unknown)
        #expect(CLIVersionAdvice.of(installed: "dev", latest: "1.0") == .unknown)
    }

    @Test func sourceStateFolds() {
        let outdated = CLIVersionAdvice.needsUpdate(installed: "1.0", latest: "2.0")
        #expect(ModelPickerSourceState.fold(brain: .notInstalled, advice: outdated) == .notInstalled)
        #expect(ModelPickerSourceState.fold(brain: .signedOut, advice: outdated) == .signedOut)
        #expect(ModelPickerSourceState.fold(brain: .checking, advice: nil) == .checking)
        #expect(ModelPickerSourceState.fold(brain: .signedIn(account: nil), advice: outdated) == .needsUpdate(installed: "1.0", latest: "2.0"))
        #expect(ModelPickerSourceState.fold(brain: .ready, advice: .current) == .ready(caption: "Ready"))
        #expect(ModelPickerSourceState.needsUpdate(installed: "1", latest: "2").isUsable)
        #expect(!ModelPickerSourceState.signedOut.isUsable)
        #expect(CLIPromptMemory.key(harness: "codex", state: .needsUpdate(installed: "1", latest: "2")) == "codex|update|2")
        #expect(CLIPromptMemory.key(harness: "codex", state: .signedOut) == "codex|connect")
        #expect(CLIPromptMemory.key(harness: "codex", state: .ready(caption: "x")) == nil)
    }
}
