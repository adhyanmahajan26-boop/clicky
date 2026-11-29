//
//  SpotifyControl.swift
//  leanring-buddy
//
//  DJ mode: the Spotify desktop app on this Mac, driven through its AppleScript dictionary (play, pause, skip, a track by
//  its URI, volume, what's playing). Works on a Free account too. macOS asks the owner once to let Vello control Spotify.
//  Search goes to Spotify's Web API with the owner's own developer app (client credentials: no user login, no Premium).
//

import AppKit
import ClickyCore
import Foundation

@MainActor
enum SpotifyControl {
    static let bundleID = "com.spotify.client"

    struct State: Equatable {
        var playing: Bool
        var title: String
        var artist: String
        var uri: String
        var artworkURL: String
        var positionSeconds: Double
        var durationSeconds: Double
        var volume: Int
    }

    static var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }

    /// The last AppleScript error, for the dashboard (e.g. Vello not yet allowed to control Spotify).
    private(set) static var lastError: String?

    @discardableResult
    private static func run(_ source: String) -> NSAppleEventDescriptor? {
        guard isRunning else { lastError = "Spotify isn't open."; return nil }
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            lastError = (error[NSAppleScript.errorMessage] as? String) ?? "AppleScript error"
            return nil
        }
        lastError = nil
        return result
    }

    static func play(uri: String) {
        guard uri.hasPrefix("spotify:") else { return }
        run("tell application \"Spotify\" to play track \"\(uri.replacingOccurrences(of: "\"", with: ""))\"")
    }
    static func resume() { run("tell application \"Spotify\" to play") }
    static func pause() { run("tell application \"Spotify\" to pause") }
    static func next() { run("tell application \"Spotify\" to next track") }
    static func previous() { run("tell application \"Spotify\" to previous track") }
    static func setVolume(_ volume: Int) { run("tell application \"Spotify\" to set sound volume to \(min(max(volume, 0), 100))") }

    static func state() -> State? {
        let script = """
        tell application "Spotify"
            set s to (player state as string)
            set t to ""
            set a to ""
            set u to ""
            set art to ""
            set d to 0
            set sep to (ASCII character 31)
            try
                set t to name of current track
                set a to artist of current track
                set u to id of current track
                set art to artwork url of current track
                set d to duration of current track
            end try
            return s & sep & t & sep & a & sep & u & sep & art & sep & (player position as string) & sep & (d as string) & sep & (sound volume as string)
        end tell
        """
        guard let text = run(script)?.stringValue else { return nil }
        let parts = text.components(separatedBy: "\u{1F}")
        guard parts.count >= 8 else { return nil }
        func number(_ value: String) -> Double { Double(value.replacingOccurrences(of: ",", with: ".")) ?? 0 }
        return State(playing: parts[0] == "playing", title: parts[1], artist: parts[2], uri: parts[3], artworkURL: parts[4],
                     positionSeconds: number(parts[5]), durationSeconds: number(parts[6]) / 1000, volume: Int(number(parts[7])))
    }
}

/// Spotify's Web API search with the owner's developer app (client credentials). The keys live in a private file in
/// Application Support, written by the dashboard; they never go anywhere but Spotify.
enum SpotifySearch {
    static var keysFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/VelloXSpace/spotify-keys.json")
    }

    struct Keys: Decodable { let clientId: String; let clientSecret: String? }

    /// The developer app's keys; the secret is only needed without the owner's login (client credentials).
    static func keys() -> Keys? {
        guard let data = try? Data(contentsOf: keysFile), let keys = try? JSONDecoder().decode(Keys.self, from: data),
              !keys.clientId.isEmpty else { return nil }
        return keys
    }

    nonisolated(unsafe) private static var token: (value: String, expires: Date)?

    private static func accessToken() async throws -> String {
        if let token, token.expires > Date().addingTimeInterval(30) { return token.value }
        guard let keys = keys(), let secret = keys.clientSecret, !secret.isEmpty else { throw SearchError.noKeys }
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("Basic " + Data("\(keys.clientId):\(secret)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("grant_type=client_credentials".utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = object["access_token"] as? String else { throw SearchError.refused }
        let seconds = object["expires_in"] as? Double ?? 3600
        token = (value, Date().addingTimeInterval(seconds))
        return value
    }

    enum SearchError: LocalizedError {
        case noKeys, refused
        var errorDescription: String? {
            switch self {
            case .noKeys: return "Spotify search needs \"Connect Spotify\" on the dashboard (or the developer app's Client Secret)."
            case .refused: return "Spotify refused the developer app's keys."
            }
        }
    }

    /// Up to `limit` tracks for the words, best first: with the owner's own Spotify login when connected (PKCE), else
    /// the developer app's client credentials.
    static func tracks(_ query: String, limit: Int = 5, requestedBy: String = "") async throws -> [DJTrack] {
        if SpotifyWebPlayer.isConnected, let found = try? await SpotifyWebPlayer.search(query, limit: limit, requestedBy: requestedBy) { return found }
        let token = try await accessToken()
        var components = URLComponents(string: "https://api.spotify.com/v1/search")!
        components.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "type", value: "track"),
                                 URLQueryItem(name: "limit", value: String(min(max(limit, 1), 10))), URLQueryItem(name: "market", value: "IN")]
        var request = URLRequest(url: components.url!, timeoutInterval: 8)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        return tracks(fromSearchJSON: data, requestedBy: requestedBy)
    }

    /// The tracks in a Web API search answer.
    static func tracks(fromSearchJSON data: Data, requestedBy: String) -> [DJTrack] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = (object["tracks"] as? [String: Any])?["items"] as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let uri = item["uri"] as? String, let name = item["name"] as? String else { return nil }
            let artists = (item["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ", ")
            let images = ((item["album"] as? [String: Any])?["images"] as? [[String: Any]]) ?? []
            let art = (images.last?["url"] as? String) ?? (images.first?["url"] as? String) ?? ""
            return DJTrack(uri: uri, title: name, artist: artists, requestedBy: requestedBy, artworkURL: art)
        }
    }
}
