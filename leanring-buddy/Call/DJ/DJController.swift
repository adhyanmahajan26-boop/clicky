//
//  DJController.swift
//  leanring-buddy
//
//  DJ mode (off unless the owner turns it on, `DJSettings.enabled`): the Space asks Chotta Tirri for music, by voice or on
//  the owner's dashboard. Spotify on this Mac plays (`SpotifyControl`), or a file from the owner's music folder; the sound
//  goes into the Space through the bot's virtual mic, ducked while he talks (`DJMusicOutput`). The queue, who may ask and
//  the cooldowns are ClickyCore's (`DJQueue`, `DJPermission`).
//

import ClickyCore
import Foundation

enum DJSettings {
    static let enabledKey = "v5.dj.enabled"
    static let permissionKey = "v5.dj.permission"
    static let cooldownKey = "v5.dj.cooldownSeconds"
    static let maxQueueKey = "v5.dj.maxQueue"
    static let duckLevelKey = "v5.dj.duckLevel"
    static let talkOverMusicKey = "v5.dj.talkOverMusic"
    static let sourceKey = "v5.dj.source"
    static let folderKey = "v5.dj.folder"
    static let volumeKey = "v5.dj.volume"

    private static var defaults: UserDefaults { .standard }
    static var enabled: Bool { defaults.bool(forKey: enabledKey) }
    static var permission: DJPermission { DJPermission(rawValue: defaults.string(forKey: permissionKey) ?? "") ?? .anyone }
    static var cooldownSeconds: Double { defaults.object(forKey: cooldownKey) as? Double ?? 60 }
    static var maxQueue: Int { defaults.object(forKey: maxQueueKey) as? Int ?? 20 }
    static var duckLevel: Float { Float(defaults.object(forKey: duckLevelKey) as? Double ?? 0.2) }
    static var talkOverMusic: Bool { defaults.bool(forKey: talkOverMusicKey) }
    static var source: DJMusicOutput.Source { DJMusicOutput.Source(rawValue: defaults.string(forKey: sourceKey) ?? "") ?? .spotify }
    static var folder: URL {
        if let path = defaults.string(forKey: folderKey), !path.isEmpty { return URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Chotta Tirri DJ")
    }
    static var volume: Int { defaults.object(forKey: volumeKey) as? Int ?? 70 }
}

@MainActor
final class DJController {
    static let shared = DJController()

    private let output = DJMusicOutput()
    private(set) var queue = DJQueue()
    private var poller: Task<Void, Never>?
    private(set) var nowPlaying: DJTrack?
    private var lastState: SpotifyControl.State?
    private var turn = 0
    private(set) var lastProblem: String?
    /// Whether a Space call is going on the X account (the music only plays into one).
    private var inSpace = false

    private init() {
        output.onTrackFinished = { [weak self] in self?.advance(reason: "folder track ended") }
    }

    var isEnabled: Bool { DJSettings.enabled }

    /// Music is playing into the Space now (for the lyric guard and ducking).
    var isMusicPlaying: Bool {
        guard isEnabled, output.isRunning else { return false }
        switch DJSettings.source {
        case .spotify: return lastState?.playing ?? false
        case .folder: return output.fileIsPlaying
        }
    }

    // MARK: The Space

    /// A Space call on the X account began or ended: the music output follows it while DJ mode is on.
    func spaceCallChanged(isOn: Bool, outputUID: String?) {
        inSpace = isOn
        if isOn, isEnabled { startOutput(outputUID: outputUID) } else { stopOutput(pauseSpotify: true) }
    }

    /// DJ mode switched on or off from the dashboard.
    func enabledChanged(outputUID: String?) {
        if isEnabled, inSpace { startOutput(outputUID: outputUID) } else { stopOutput(pauseSpotify: true) }
    }

    private func startOutput(outputUID: String?) {
        output.setDucking(duckLevel: DJSettings.duckLevel)
        output.start(source: DJSettings.source, outputUID: outputUID ?? "BlackHole2ch_UID")
        lastProblem = output.lastError
        queue.maxLength = DJSettings.maxQueue
        queue.cooldownSeconds = DJSettings.cooldownSeconds
        startPolling()
    }

    private func stopOutput(pauseSpotify: Bool) {
        poller?.cancel()
        poller = nil
        if pauseSpotify, DJSettings.source == .spotify, lastState?.playing == true { SpotifyControl.pause() }
        output.stopFile()
        output.stop()
    }

    /// The bot's voice started or stopped: the music ducks under it.
    func botSpeaking(_ speaking: Bool) { output.setBotSpeaking(speaking) }

    // MARK: Commands

    /// One command, by voice (`requestedBy` the name on the Space's screen) or from the dashboard (`requestedBy` "").
    /// Returns the bot's short line to say (nil from the dashboard, which says nothing).
    func handle(_ command: DJCommand, requestedBy: String, allowed: Bool, fromVoice: Bool) async -> String? {
        turn += 1
        guard isEnabled else { return nil }
        guard allowed else { return fromVoice ? DJLines.notAllowed() : nil }
        let now = Date().timeIntervalSince1970
        switch command {
        case .play(let query):
            if fromVoice, !queue.canRequest(requestedBy, now: now) { return DJLines.coolingDown(Int(DJSettings.cooldownSeconds)) }
            guard let track = await find(query, requestedBy: requestedBy) else { return fromVoice ? DJLines.notFound(query) : nil }
            if fromVoice { queue.noteRequest(requestedBy, now: now) }
            play(track)
        case .queue(let query):
            guard let track = await find(query, requestedBy: fromVoice ? requestedBy : "") else { return fromVoice ? DJLines.notFound(query) : nil }
            switch queue.add(track, now: now) {
            case .full: return fromVoice ? DJLines.fullQueue() : nil
            case .coolingDown(let seconds): return fromVoice ? DJLines.coolingDown(seconds) : nil
            case .added: sendToSpotifyQueue(track)
            }
        case .pause: pause()
        case .resume: resume()
        case .next: advance(reason: "asked")
        case .previous: previous()
        case .volumeUp: setVolume(DJSettings.volume + 15)
        case .volumeDown: setVolume(DJSettings.volume - 15)
        case .nowPlaying: break
        case .stop: pause(); queue.clear()
        }
        callLog("📞 DJ: \(command.action)\(fromVoice ? " (voice)" : " (dashboard)")")
        return fromVoice ? DJLines.line(for: command, title: nowPlayingTitle, turn: turn) : nil
    }

    /// The first search result (Spotify), or the folder file whose name has the words.
    private func find(_ query: String, requestedBy: String) async -> DJTrack? {
        switch DJSettings.source {
        case .spotify:
            if query.hasPrefix("spotify:track:") { return DJTrack(uri: query, title: query, artist: "", requestedBy: requestedBy) }
            do { return try await SpotifySearch.tracks(query, limit: 1, requestedBy: requestedBy).first } catch {
                lastProblem = error.localizedDescription
                return nil
            }
        case .folder:
            return folderTracks().first { $0.title.lowercased().contains(query.lowercased()) || query.lowercased().contains($0.title.lowercased()) }
                .map { DJTrack(uri: $0.uri, title: $0.title, artist: $0.artist, requestedBy: requestedBy) }
        }
    }

    func search(_ query: String) async -> [DJTrack] {
        switch DJSettings.source {
        case .spotify:
            do { return try await SpotifySearch.tracks(query, limit: 8) } catch { lastProblem = error.localizedDescription; return [] }
        case .folder:
            let words = query.lowercased()
            return folderTracks().filter { words.isEmpty || $0.title.lowercased().contains(words) }
        }
    }

    /// The owner's music folder: audio files, by name.
    func folderTracks() -> [DJTrack] {
        let files = (try? FileManager.default.contentsOfDirectory(at: DJSettings.folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { ["mp3", "m4a", "wav", "aac", "aiff", "flac"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { DJTrack(uri: $0.absoluteString, title: $0.deletingPathExtension().lastPathComponent, artist: "Music folder") }
    }

    private var nowPlayingTitle: String {
        if let nowPlaying { return nowPlaying.artist.isEmpty ? nowPlaying.title : nowPlaying.title + ", " + nowPlaying.artist }
        if let lastState, !lastState.title.isEmpty { return lastState.title + ", " + lastState.artist }
        return ""
    }

    func play(_ track: DJTrack) {
        nowPlaying = track
        switch DJSettings.source {
        case .spotify: web({ try await SpotifyWebPlayer.play(uri: track.uri) }, else: { SpotifyControl.play(uri: track.uri) })
        case .folder:
            if let url = URL(string: track.uri), !output.playFile(url) { lastProblem = "Couldn't play \(track.title)." }
        }
    }

    private func pause() {
        switch DJSettings.source {
        case .spotify: web({ try await SpotifyWebPlayer.pause() }, else: { SpotifyControl.pause() })
        case .folder: output.pauseFile()
        }
    }

    private func resume() {
        switch DJSettings.source {
        case .spotify: web({ try await SpotifyWebPlayer.resume() }, else: { SpotifyControl.resume() })
        case .folder: output.resumeFile()
        }
    }

    private func previous() {
        if DJSettings.source == .spotify { web({ try await SpotifyWebPlayer.previous() }, else: { SpotifyControl.previous() }) }
    }

    func setVolume(_ volume: Int) {
        let clamped = min(max(volume, 0), 100)
        UserDefaults.standard.set(clamped, forKey: DJSettings.volumeKey)
        switch DJSettings.source {
        case .spotify: web({ try await SpotifyWebPlayer.setVolume(clamped) }, else: { SpotifyControl.setVolume(clamped) })
        case .folder: output.setFileVolume(Float(clamped) / 100)
        }
    }

    /// With the owner's Spotify login: the Web API, and AppleScript when it fails. Without: AppleScript.
    private func web(_ action: @escaping () async throws -> Void, else fallback: @escaping () -> Void) {
        guard SpotifyWebPlayer.isConnected else { fallback(); return }
        Task { @MainActor [weak self] in
            do { try await action() } catch {
                self?.lastProblem = error.localizedDescription
                callLog("📞 DJ: Spotify's API failed (\(error.localizedDescription)), using AppleScript")
                fallback()
            }
        }
    }

    /// The next one from the queue, or Spotify's own next when the queue is empty.
    func advance(reason: String) {
        // With the owner's login the songs are in Spotify's own queue: Spotify moves on by itself.
        if DJSettings.source == .spotify, SpotifyWebPlayer.isConnected {
            if reason == "asked" { web({ try await SpotifyWebPlayer.next() }, else: { SpotifyControl.next() }) }
            return
        }
        if let next = queue.popNext() {
            callLog("📞 DJ: next from the queue (\(reason))")
            play(next)
        } else if DJSettings.source == .spotify, reason == "asked" {
            SpotifyControl.next()
            nowPlaying = nil
        } else {
            nowPlaying = nil
        }
    }

    // MARK: The queue from the dashboard

    func queueFromDashboard(_ track: DJTrack) -> DJQueue.AddResult {
        let result = queue.add(DJTrack(uri: track.uri, title: track.title, artist: track.artist, requestedBy: "", artworkURL: track.artworkURL),
                               now: Date().timeIntervalSince1970)
        if case .added = result { sendToSpotifyQueue(track) }
        return result
    }

    /// With the owner's login, a queued song goes into Spotify's own queue too (our list shows it until it plays).
    private func sendToSpotifyQueue(_ track: DJTrack) {
        guard DJSettings.source == .spotify, SpotifyWebPlayer.isConnected else { return }
        Task { @MainActor [weak self] in
            do { try await SpotifyWebPlayer.queue(uri: track.uri) } catch { self?.lastProblem = error.localizedDescription }
        }
    }

    /// Settings changed on the dashboard: the queue limits now, and the music output when DJ mode or its source changed.
    func settingsChanged(enabledChanged: Bool) {
        queue.maxLength = DJSettings.maxQueue
        queue.cooldownSeconds = DJSettings.cooldownSeconds
        output.setDucking(duckLevel: DJSettings.duckLevel)
        if enabledChanged { self.enabledChanged(outputUID: XAccountSettings.outputDeviceUID) }
    }

    func removeFromQueue(at index: Int) { queue.remove(at: index) }
    func moveInQueue(from: Int, to: Int) { queue.move(from: from, to: to) }
    func clearQueue() { queue.clear() }

    // MARK: Watching Spotify

    /// A few times a second: Spotify's state (for the dashboard and the queue), and the folder player's ducking.
    private func startPolling() {
        poller?.cancel()
        poller = Task { @MainActor [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self else { return }
                if DJSettings.source == .folder { self.output.applyFileDucking(seconds: 0.25) }
                tick += 1
                guard DJSettings.source == .spotify, tick % 8 == 0 else { continue }
                let previous = self.lastState
                let state: SpotifyControl.State?
                if SpotifyWebPlayer.isConnected, let fromAPI = try? await SpotifyWebPlayer.state() { state = fromAPI } else { state = SpotifyControl.state() }
                self.lastState = state
                // Spotify's queue reached our next song: it leaves our list.
                if SpotifyWebPlayer.isConnected, let state, let head = self.queue.items.first, head.uri == state.uri {
                    self.nowPlaying = self.queue.popNext()
                }
                // Our track ran to its end (Spotify stops or moves on by itself): the queue's next one plays.
                if let previous, let state, let ours = self.nowPlaying, previous.uri == ours.uri || ours.uri.hasSuffix(previous.uri),
                   previous.durationSeconds > 0, previous.durationSeconds - previous.positionSeconds < 4,
                   state.uri != previous.uri || !state.playing {
                    self.advance(reason: "track ended")
                }
            }
        }
    }

    // MARK: Status

    func report() -> [String: Any] {
        let state = lastState
        return [
            "enabled": isEnabled, "inSpace": inSpace, "outputRunning": output.isRunning, "musicPlaying": isMusicPlaying,
            "source": DJSettings.source.rawValue, "spotifyRunning": SpotifyControl.isRunning,
            "spotifyKeys": SpotifySearch.keys() != nil, "spotifyConnected": SpotifyWebPlayer.isConnected, "problem": lastProblem ?? output.lastError ?? SpotifyControl.lastError ?? "",
            "nowPlaying": ["title": state?.title ?? nowPlaying?.title ?? "", "artist": state?.artist ?? nowPlaying?.artist ?? "",
                           "artworkURL": state?.artworkURL ?? nowPlaying?.artworkURL ?? "", "playing": state?.playing ?? output.fileIsPlaying,
                           "position": state?.positionSeconds ?? 0, "duration": state?.durationSeconds ?? 0] as [String: Any],
            "volume": DJSettings.volume,
            "queue": queue.items.map { ["uri": $0.uri, "title": $0.title, "artist": $0.artist, "requestedBy": $0.requestedBy] },
            "settings": ["permission": DJSettings.permission.rawValue, "cooldownSeconds": DJSettings.cooldownSeconds, "maxQueue": DJSettings.maxQueue,
                         "duckLevel": Double(DJSettings.duckLevel), "talkOverMusic": DJSettings.talkOverMusic, "folder": DJSettings.folder.path] as [String: Any],
        ]
    }

    /// The dashboard refreshes Spotify's state on demand too, when no Space is going.
    func refreshState() { if DJSettings.source == .spotify { lastState = SpotifyControl.state() } }
}
