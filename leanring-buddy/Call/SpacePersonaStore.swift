//
//  SpacePersonaStore.swift
//  leanring-buddy
//
//  The Space bot's personas on this Mac: one JSON file each in ~/Library/Application Support/VelloXSpace/personas
//  (ClickyCore `SpacePersona`), plus active.json saying which is on. Outside the repo on purpose: a persona's style and
//  its cloned voice's id are the owner's. Adding a persona is dropping in one file.
//

import ClickyCore
import Foundation

enum SpacePersonaStore {
    static var folder: URL {
        let home = getpwuid(getuid()).flatMap { String(validatingUTF8: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/VelloXSpace/personas")
    }

    private static var activeFile: URL { folder.appendingPathComponent("active.json") }

    /// Read fresh each time: files dropped in while the Space is on count at once.
    static func all() -> [SpacePersona] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let files = names.filter { $0 != "active.json" }.compactMap { name -> (name: String, data: Data)? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
            return (name, data)
        }
        return SpacePersonaSwitch.load(files: files)
    }

    static var activeID: String {
        guard let data = try? Data(contentsOf: activeFile),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["id"] as? String, all().contains(where: { $0.id == id }) else { return SpacePersona.defaultID }
        return id
    }

    static var active: SpacePersona {
        let id = activeID
        return all().first { $0.id == id } ?? .everyday
    }

    static func setActive(_ id: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = (try? JSONSerialization.data(withJSONObject: ["id": id, "at": Date().timeIntervalSince1970])) ?? Data()
        try? data.write(to: activeFile, options: .atomic)
    }
}
