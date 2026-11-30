//
//  SarvamVoiceClone.swift
//  leanring-buddy
//
//  Sarvam's instant voice cloning (beta): one voice made once from a short clean clip (POST /voices/create), then lines
//  spoken in it (POST /voices/clone). The made voice's id is kept in a private file beside the Space dashboard, never in
//  the repo. Nothing here runs by itself: only the owner's test command calls it.
//

import Foundation

enum SarvamVoiceClone {
    static let base = URL(string: "https://api.sarvam.ai")!

    struct Failure: Error, CustomStringConvertible {
        let status: Int
        let detail: String
        var description: String { "Sarvam \(status): \(detail)" }
    }

    /// Makes a voice from a clip. Costs voice-cloning credits: called only on the owner's request.
    static func create(clip: URL, name: String, language: String, removeNoise: Bool, key: String) async throws -> (voiceID: String, referenceText: String?) {
        var form = Multipart()
        form.field("name", name)
        form.field("language", language)
        form.field("remove_background_noise", removeNoise ? "true" : "false")
        form.file("file", filename: clip.lastPathComponent, type: "audio/wav", data: try Data(contentsOf: clip))
        let object = try await post("voices/create", form: form, key: key, timeout: 120)
        guard let data = object["data"] as? [String: Any], let voiceID = data["voice_id"] as? String, !voiceID.isEmpty else {
            throw Failure(status: 0, detail: "no voice_id in the answer")
        }
        return (voiceID, data["reference_text"] as? String)
    }

    /// One line in the made voice, as the audio file Sarvam sends back (WAV). Text in Devanagari.
    static func speak(_ text: String, voiceID: String, key: String) async throws -> Data {
        var form = Multipart()
        form.field("voice_id", voiceID)
        form.field("text", text)
        let object = try await post("voices/clone", form: form, key: key, timeout: 60)
        guard let b64 = (object["audio_b64"] as? String) ?? (object["audio"] as? String), let audio = Data(base64Encoded: b64) else {
            throw Failure(status: 0, detail: "no audio in the answer")
        }
        return audio
    }

    private static func post(_ path: String, form: Multipart, key: String, timeout: TimeInterval) async throws -> [String: Any] {
        var request = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "api-subscription-key")
        request.setValue("multipart/form-data; boundary=\(form.boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.body()
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            let error = object["error"] as? [String: Any]
            let detail = [error?["code"] as? String, error?["message"] as? String].compactMap { $0 }.joined(separator: ": ")
            throw Failure(status: status, detail: detail.isEmpty ? "refused" : String(detail.prefix(300)))
        }
        return object
    }

    struct Multipart {
        let boundary = "vello-" + UUID().uuidString
        private var parts = Data()
        mutating func field(_ name: String, _ value: String) {
            parts.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        mutating func file(_ name: String, filename: String, type: String, data: Data) {
            parts.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(type)\r\n\r\n".utf8))
            parts.append(data)
            parts.append(Data("\r\n".utf8))
        }
        func body() -> Data { parts + Data("--\(boundary)--\r\n".utf8) }
    }
}

/// The made voices' ids by name, in ~/Library/Application Support/VelloXSpace/sarvam-voices.json (owner-only file;
/// the first one, from before names were kept, is in sarvam-clone.json and still counts).
enum SarvamCloneStore {
    private static var folder: URL {
        let home = getpwuid(getuid()).flatMap { String(validatingUTF8: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/VelloXSpace")
    }
    private static var file: URL { folder.appendingPathComponent("sarvam-voices.json") }
    private static var firstFile: URL { folder.appendingPathComponent("sarvam-clone.json") }

    static func all() -> [String: String] {
        var voices: [String: String] = [:]
        if let data = try? Data(contentsOf: firstFile), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let id = object["voiceID"] as? String, let name = object["name"] as? String { voices[name] = id }
        if let data = try? Data(contentsOf: file), let object = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            voices.merge(object) { _, new in new }
        }
        return voices
    }

    static func voiceID(named name: String) -> String? { all()[name] }

    static func save(voiceID: String, name: String) throws {
        var voices = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: String]) ?? [:]
        voices[name] = voiceID
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: voices, options: [.sortedKeys]).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
