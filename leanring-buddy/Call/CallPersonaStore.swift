//
//  CallPersonaStore.swift
//  leanring-buddy
//
//  The personas Vello can take on a call (and in group mode, in an X Space): one JSON file each in
//  ~/Library/Application Support/Theo/Personas, in the same format as the Space bot's (ClickyCore `SpacePersona`), so a
//  persona from there works here by copying its file. Outside the repo on purpose: a persona's style and its cloned voice's
//  id are the owner's. Which one is on is a setting (Settings › Voice, or the call window's persona menu), and the owner
//  can switch by voice with a persona's own phrases ("hindi mein bolo", "english mein bolo").
//
//  This is Vello's own folder: the Space bot (VelloXSpace) keeps its personas in its own, and neither touches the other's.
//

import ClickyCore
import Foundation

enum CallPersonaStore {
    /// Settings key: the persona's id ("default" is Vello as it is).
    static let settingKey = "v5.call.persona"

    /// In the profile's home, so a test profile has personas of its own.
    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Theo/Personas", isDirectory: true)
    }

    /// Read fresh each time: a file dropped in counts at once.
    static func all() -> [SpacePersona] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let files = names.sorted().compactMap { name -> (name: String, data: Data)? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
            return (name, data)
        }
        return SpacePersonaSwitch.load(files: files)
    }

    /// The saved choice, if its file is still there; the default otherwise.
    static var activeID: String {
        let saved = UserDefaults.standard.string(forKey: settingKey) ?? SpacePersona.defaultID
        return all().contains(where: { $0.id == saved }) ? saved : SpacePersona.defaultID
    }

    static var active: SpacePersona {
        let id = activeID
        return all().first { $0.id == id } ?? .everyday
    }

    static func setActive(_ id: String) {
        UserDefaults.standard.set(id, forKey: settingKey)
    }

    /// How a persona is shown in a picker: "Vello's usual voice" for the default.
    static func title(of persona: SpacePersona, botName: String = "Vello") -> String {
        persona.id == SpacePersona.defaultID ? "\(botName)'s usual voice" : persona.name
    }
}
