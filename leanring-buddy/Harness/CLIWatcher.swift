//
//  CLIWatcher.swift
//  leanring-buddy
//
//  Notices a coding agent's CLI being upgraded and brings its new models in at once, the way T3 Code does (owner,
//  3 Dec: "new models are added instantly as soon as the CLI is upgraded"). Every 60 s it stats the binary of each
//  installed harness (found with `HarnessCatalog.executable(for:)`, i.e. `locate(binary:)`) and compares its
//  fingerprint (ClickyCore `CLIFingerprint`); Codex's `~/.codex/models_cache.json` is also watched with a vnode
//  source (read only). On a change: that harness is checked again, its model list re-read (Claude Code's aliases asked
//  again), the models that weren't here before are marked New for a week (`SeenModels`, `v4.models.seen`), and one log
//  line says so. Idle it costs a handful of stats a minute: no process runs and nothing published changes.
//
//  Outdated CLIs: at most every 12 h (and right after a change) the npm registry's `latest` is read for the CLIs that are
//  published there (a plain GET, no identifying headers, 5 s, failures silent) and compared with `--version`
//  (`CLIVersionAdvice`). A test profile reads `test.cliWatcher.registryBase` instead and fetches nothing without it.
//

import ClickyCore
import Combine
import Foundation

@MainActor
final class CLIWatcher: ObservableObject {
    static let shared = CLIWatcher()

    /// The registry's latest version per harness id, once read.
    @Published private(set) var latestVersions: [String: String]
    /// When each model first appeared here.
    @Published private(set) var seen: SeenModels
    /// The last few changes noticed, newest last ("codex: CLI changed, 1 new model: gpt-6").
    @Published private(set) var changes: [String] = []

    private var fingerprints: [String: CLIFingerprint] = [:]
    private var latestCheckedAt: [String: Date] = [:]
    private var timer: Timer?
    private var codexCacheSource: DispatchSourceFileSystemObject?
    private var started = false
    private var ticking = false

    private static let latestKey = "v4.models.cliLatest"
    private static let registryCheckInterval: TimeInterval = 12 * 3600

    private init() {
        seen = SeenModels.decoded(UserDefaults.standard.data(forKey: SeenModels.defaultsKey))
        latestVersions = UserDefaults.standard.dictionary(forKey: Self.latestKey) as? [String: String] ?? [:]
    }

    func start() {
        guard !started else { return }
        started = true
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in await CLIWatcher.shared.tick() }
        }
        timer?.tolerance = 10
        watchCodexCache()
        // The first look after the launch check has had time to finish: fingerprints taken, lists seeded.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            await self.tick()
        }
    }

    // MARK: Reading

    /// The version advice for one harness, from its `--version` and the registry's latest.
    func advice(for harness: String) -> CLIVersionAdvice? {
        guard let latest = latestVersions[harness] else { return nil }
        let status = HarnessCenter.shared.status(for: harness)
        guard status.installed else { return nil }
        return CLIVersionAdvice.of(installed: status.version, latest: latest)
    }

    /// The command that updates it, when Vello can work one out from where it's installed.
    func updateCommand(for harness: String) -> String? {
        guard let path = HarnessCenter.shared.status(for: harness).path else { return nil }
        if TheoProfile.isTest, path.contains("/fake-bin/") {
            // A stand-in CLI: its own "update" so the terminal flow can be tried without touching a real install.
            return "\(path) update"
        }
        return CLIUpdateCommand.command(harness: harness, resolvedPath: URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
    }

    // MARK: Watching

    /// One pass: stat each installed harness's binary; act only on the ones that changed.
    @discardableResult
    func tick(forceRegistry: Bool = false) async -> [String] {
        guard !ticking else { return [] }
        ticking = true
        defer { ticking = false }
        let center = HarnessCenter.shared
        var changed: [String] = []
        for info in HarnessCatalog.all where info.id != "t3" {
            guard center.status(for: info.id).installed, let executable = HarnessCatalog.executable(for: info.id) else {
                fingerprints[info.id] = nil
                continue
            }
            let now = CLIFingerprint.read(path: executable.path)
            if CLIFingerprint.changed(old: fingerprints[info.id], new: now) { changed.append(info.id) }
            fingerprints[info.id] = now
        }
        if codexCacheSource == nil { watchCodexCache() }
        for harness in changed { await cliChanged(harness) }
        recordSeen()
        await checkRegistry(force: forceRegistry, only: nil)
        return changed
    }

    private func cliChanged(_ harness: String) async {
        let center = HarnessCenter.shared
        center.recheck(harness)
        // The re-check runs in the background; its version line is what the advice compares.
        for _ in 0..<40 where center.checking.contains(harness) { try? await Task.sleep(nanoseconds: 250_000_000) }
        await center.reloadModels(for: harness)
        let fresh = recordSeen()[harness] ?? []
        latestCheckedAt[harness] = nil
        await checkRegistry(force: true, only: harness)
        note("\(HarnessCatalog.label(harness)): CLI changed (\(center.status(for: harness).version ?? "?")), \(fresh.count) new model\(fresh.count == 1 ? "" : "s")\(fresh.isEmpty ? "" : ": " + fresh.joined(separator: ", "))")
    }

    /// Codex rewrites its models cache when it learns of new models, without the binary changing.
    private func watchCodexCache() {
        codexCacheSource?.cancel()
        codexCacheSource = nil
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/models_cache.json").path
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let events = source.data
            Task { @MainActor in
                // A rewrite by rename replaces the file: watch the new one.
                if events.contains(.delete) || events.contains(.rename) { self.watchCodexCache() }
                await HarnessCenter.shared.reloadModels(for: "codex")
                let fresh = self.recordSeen()["codex"] ?? []
                if !fresh.isEmpty { self.note("Codex: models cache changed, new: \(fresh.joined(separator: ", "))") }
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        codexCacheSource = source
    }

    /// Takes in every list as it is now. Returns the models new to this Mac per source; publishes only when something changed.
    @discardableResult
    func recordSeen() -> [String: [String]] {
        var updated = seen
        var fresh: [String: [String]] = [:]
        let now = Date()
        let center = HarnessCenter.shared
        for info in HarnessCatalog.all {
            let added = updated.record(group: info.id, models: center.models(for: info.id).map(\.id), now: now)
            if !added.isEmpty { fresh[info.id] = added }
        }
        let keys = ProviderKeys.shared
        for provider in keys.usableChatProviders {
            let group = "api:\(provider.id)"
            let added = updated.record(group: group, models: keys.models(for: provider), now: now)
            if !added.isEmpty { fresh[group] = added }
        }
        if updated != seen {
            seen = updated
            UserDefaults.standard.set(updated.encoded(), forKey: SeenModels.defaultsKey)
        }
        return fresh
    }

    // MARK: The registry

    private var registryBase: String? {
        if TheoProfile.isTest {
            let base = UserDefaults.standard.string(forKey: "test.cliWatcher.registryBase") ?? ""
            return base.isEmpty ? nil : base
        }
        return "https://registry.npmjs.org"
    }

    private func checkRegistry(force: Bool, only: String?) async {
        guard let base = registryBase else { return }
        let center = HarnessCenter.shared
        for info in HarnessCatalog.all where only == nil || info.id == only {
            guard let package = CLIUpdateCommand.npmPackage(for: info.id), center.status(for: info.id).installed else { continue }
            if !force, let last = latestCheckedAt[info.id], Date().timeIntervalSince(last) < Self.registryCheckInterval { continue }
            latestCheckedAt[info.id] = Date()
            guard let latest = await Self.latestVersion(base: base, package: package) else { continue }
            if latestVersions[info.id] != latest {
                latestVersions[info.id] = latest
                UserDefaults.standard.set(latestVersions, forKey: Self.latestKey)
            }
        }
    }

    /// GET <base>/<package>/latest → its "version". Plain request, nothing about this Mac; nil on any failure.
    nonisolated private static func latestVersion(base: String, package: String) async -> String? {
        let encoded = package.replacingOccurrences(of: "/", with: "%2F")
        guard let url = URL(string: "\(base.hasSuffix("/") ? String(base.dropLast()) : base)/\(encoded)/latest") else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpAdditionalHeaders = ["User-Agent": "npm-latest-check", "Accept": "application/json"]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["version"] as? String, !version.isEmpty else { return nil }
        return version
    }

    private func note(_ line: String) {
        print("🔭 CLI watcher: \(line)")
        changes = Array((changes + [line]).suffix(10))
    }

    // MARK: Test profile

    var testState: [String: Any] {
        let center = HarnessCenter.shared
        let harnesses = HarnessCatalog.all.filter { $0.id != "t3" }.map { info -> [String: Any] in
            let status = center.status(for: info.id)
            let advice = self.advice(for: info.id)
            return ["id": info.id, "installed": status.installed, "version": status.version ?? NSNull(),
                    "path": status.path ?? NSNull(), "fingerprint": fingerprints[info.id].map { ["size": $0.size, "inode": $0.inode, "modified": $0.modified] as Any } ?? NSNull(),
                    "latest": latestVersions[info.id] ?? NSNull(),
                    "needsUpdate": { if case .needsUpdate? = advice { return true } else { return false } }(),
                    "updateCommand": updateCommand(for: info.id) ?? NSNull(),
                    "models": center.models(for: info.id).map(\.id)]
        }
        return ["harnesses": harnesses, "changes": changes, "watchingCodexCache": codexCacheSource != nil]
    }
}
