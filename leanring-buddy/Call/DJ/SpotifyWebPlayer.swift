//
//  SpotifyWebPlayer.swift
//  leanring-buddy
//
//  DJ mode with the owner's Premium account: Spotify's Web API with his own login (Authorization Code with PKCE, done once
//  on the dashboard, no client secret). Plays on this Mac's Spotify app, uses Spotify's real queue, sets the volume and
//  reads what's playing. The tokens live in a private file (spotify-tokens.json, 600) in Application Support and are
//  refreshed here when they expire. When there's no login or the API fails, `DJController` falls back to AppleScript.
//

import ClickyCore
import Foundation

enum SpotifyWebPlayer {
    static var tokensFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/VelloXSpace/spotify-tokens.json")
    }

    struct Tokens: Codable {
        var access_token: String
        var refresh_token: String
        var expires_at: Double
        var client_id: String
    }

    static var isConnected: Bool { loadTokens() != nil }

    private static func loadTokens() -> Tokens? {
        guard let data = try? Data(contentsOf: tokensFile), let tokens = try? JSONDecoder().decode(Tokens.self, from: data),
              !tokens.refresh_token.isEmpty, !tokens.client_id.isEmpty else { return nil }
        return tokens
    }

    private static func save(_ tokens: Tokens) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        let temporary = tokensFile.appendingPathExtension("tmp")
        FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600])
        _ = try? FileManager.default.replaceItemAt(tokensFile, withItemAt: temporary)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokensFile.path)
    }

    enum PlayerError: LocalizedError {
        case notConnected, refused(Int), noDevice
        var errorDescription: String? {
            switch self {
            case .notConnected: return "Spotify isn't connected on the dashboard."
            case .refused(let status): return "Spotify said \(status)."
            case .noDevice: return "Spotify on this Mac isn't showing as a device (open the Spotify app)."
            }
        }
    }

    /// A fresh access token, refreshed with the refresh token when it's about to expire (PKCE: no secret).
    private static func accessToken() async throws -> String {
        guard var tokens = loadTokens() else { throw PlayerError.notConnected }
        if tokens.expires_at > Date().timeIntervalSince1970 + 60 { return tokens.access_token }
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "grant_type", value: "refresh_token"), URLQueryItem(name: "refresh_token", value: tokens.refresh_token),
                           URLQueryItem(name: "client_id", value: tokens.client_id)]
        request.httpBody = Data((form.percentEncodedQuery ?? "").utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = object["access_token"] as? String else { throw PlayerError.refused(status) }
        tokens.access_token = access
        if let refresh = object["refresh_token"] as? String, !refresh.isEmpty { tokens.refresh_token = refresh }
        tokens.expires_at = Date().timeIntervalSince1970 + (object["expires_in"] as? Double ?? 3600)
        save(tokens)
        return access
    }

    @discardableResult
    private static func call(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws -> Data {
        let token = try await accessToken()
        var components = URLComponents(string: "https://api.spotify.com/v1" + path)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!, timeoutInterval: 8)
        request.httpMethod = method
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        } else if method != "GET" {
            request.setValue("0", forHTTPHeaderField: "Content-Length")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw PlayerError.refused(status) }
        return data
    }

    /// This Mac's Spotify app as a Connect device: the active one, else a computer named like this Mac.
    static func studioDeviceID() async throws -> String {
        let data = try await call("GET", "/me/player/devices")
        let devices = ((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["devices"] as? [[String: Any]]) ?? []
        let host = (Host.current().localizedName ?? "").lowercased()
        let computer = devices.filter { ($0["type"] as? String)?.lowercased() == "computer" }
        let pick = computer.first { ($0["name"] as? String ?? "").lowercased() == host }
            ?? computer.first { $0["is_active"] as? Bool == true }
            ?? computer.first
        guard let id = pick?["id"] as? String else { throw PlayerError.noDevice }
        return id
    }

    static func play(uri: String) async throws {
        let device = try await studioDeviceID()
        try await call("PUT", "/me/player/play", query: [URLQueryItem(name: "device_id", value: device)], body: ["uris": [uri]])
    }

    static func resume() async throws {
        let device = try await studioDeviceID()
        try await call("PUT", "/me/player/play", query: [URLQueryItem(name: "device_id", value: device)])
    }

    static func pause() async throws { try await call("PUT", "/me/player/pause") }
    static func next() async throws { try await call("POST", "/me/player/next") }
    static func previous() async throws { try await call("POST", "/me/player/previous") }

    static func setVolume(_ percent: Int) async throws {
        try await call("PUT", "/me/player/volume", query: [URLQueryItem(name: "volume_percent", value: String(min(max(percent, 0), 100)))])
    }

    /// Adds to Spotify's own queue on this Mac.
    static func queue(uri: String) async throws {
        let device = try await studioDeviceID()
        try await call("POST", "/me/player/queue", query: [URLQueryItem(name: "uri", value: uri), URLQueryItem(name: "device_id", value: device)])
    }

    static func search(_ query: String, limit: Int, requestedBy: String = "") async throws -> [DJTrack] {
        let data = try await call("GET", "/search", query: [URLQueryItem(name: "q", value: query), URLQueryItem(name: "type", value: "track"),
                                                            URLQueryItem(name: "limit", value: String(min(max(limit, 1), 10)))])
        return SpotifySearch.tracks(fromSearchJSON: data, requestedBy: requestedBy)
    }

    /// What's playing, in the same shape as the AppleScript state.
    static func state() async throws -> SpotifyControl.State? {
        let data = try await call("GET", "/me/player")
        guard !data.isEmpty, let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let item = object["item"] as? [String: Any] ?? [:]
        let artists = (item["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ", ")
        let images = ((item["album"] as? [String: Any])?["images"] as? [[String: Any]]) ?? []
        let volume = (object["device"] as? [String: Any])?["volume_percent"] as? Int ?? 0
        return SpotifyControl.State(playing: object["is_playing"] as? Bool ?? false, title: item["name"] as? String ?? "", artist: artists,
                                    uri: item["uri"] as? String ?? "", artworkURL: (images.last?["url"] as? String) ?? "",
                                    positionSeconds: (object["progress_ms"] as? Double ?? 0) / 1000,
                                    durationSeconds: (item["duration_ms"] as? Double ?? 0) / 1000, volume: volume)
    }
}
