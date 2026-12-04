//
//  MeetSettings.swift
//  leanring-buddy
//
//  Vello in Google Meet (Settings › Meetings): the bot's browser (a Chromium browser signed in to Vello's own Google
//  account, never the owner's everyday Chrome), the virtual mic Vello's voice goes into (BlackHole, free), the name Vello
//  shows in Meet, the names the owner shows there (so only the owner's words give Vello work), the mode a meeting starts
//  in, and whether the meeting is kept off this Mac's speakers. Rules in ClickyCore `Meet/`.
//

import AppKit
import ClickyCore
import Foundation

enum MeetSettings {
    static let browserKey = "v5.meet.browserBundleID"
    static let voiceDeviceKey = "v5.meet.voiceDeviceUID"
    static let selfNameKey = "v5.meet.selfName"
    static let ownerNamesKey = "v5.meet.ownerNames"
    static let modeKey = "v5.meet.mode"
    static let mutesMeetingKey = "v5.meet.mutesMeetingOnThisMac"
    static let alsoPlaysVelloKey = "v5.meet.alsoPlaysVelloHere"

    /// The bot's browser: the saved one, else the first allowed one installed. Never the everyday Chrome.
    static var browser: BotBrowserApp? {
        if let saved = UserDefaults.standard.string(forKey: browserKey), BotBrowserChoice.isAllowed(bundleID: saved) {
            return BotBrowserChoice.candidates.first { $0.bundleID == saved } ?? BotBrowserApp(bundleID: saved, name: appName(of: saved) ?? saved)
        }
        let installed = BotBrowserChoice.candidates.map(\.bundleID).filter { appURL(of: $0) != nil }
        return BotBrowserChoice.suggested(installedBundleIDs: installed)
    }

    static var browserAppURL: URL? { browser.flatMap { appURL(of: $0.bundleID) } }

    static func appURL(of bundleID: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

    static func appName(of bundleID: String) -> String? {
        appURL(of: bundleID).map { $0.deletingPathExtension().lastPathComponent }
    }

    /// The virtual mic's output device: the saved one if it's connected, else the first BlackHole.
    static var voiceDeviceUID: String? {
        let outputs = AudioDevices.outputs()
        if let saved = UserDefaults.standard.string(forKey: voiceDeviceKey), outputs.contains(where: { $0.uid == saved }) { return saved }
        return VirtualMicChoice.defaultDeviceUID(among: outputs.map { (uid: $0.uid, name: $0.name) })
    }

    /// The name Vello's Google account shows in Meet ("Vello Bot").
    static var selfName: String {
        get { UserDefaults.standard.string(forKey: selfNameKey) ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: selfNameKey) }
    }

    /// The names the owner shows in Meet. Unset: the owner's name from Settings › About.
    static var ownerNames: [String] {
        get {
            let saved = (UserDefaults.standard.string(forKey: ownerNamesKey) ?? "").split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !saved.isEmpty { return saved }
            let owner = ClickySettings.ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
            return owner.isEmpty ? [] : [owner]
        }
        set { UserDefaults.standard.set(newValue.joined(separator: ", "), forKey: ownerNamesKey) }
    }

    static var mode: MeetMode {
        get { UserDefaults.standard.string(forKey: modeKey).flatMap(MeetMode.init(rawValue:)) ?? .participate }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: modeKey) }
    }

    /// The owner is in the meeting on their own device, so the bot's browser stays quiet on this Mac (on by default).
    static var mutesMeetingOnThisMac: Bool {
        get { UserDefaults.standard.object(forKey: mutesMeetingKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: mutesMeetingKey) }
    }

    /// Vello's voice also on this Mac's speakers (off by default: the owner hears it in the meeting).
    static var alsoPlaysVelloHere: Bool {
        get { UserDefaults.standard.bool(forKey: alsoPlaysVelloKey) }
        set { UserDefaults.standard.set(newValue, forKey: alsoPlaysVelloKey) }
    }

    /// What a meeting's sound is wired to now.
    static func audioSetup() -> MeetAudioSetup {
        MeetAudioSetup(browserBundleID: browser?.bundleID, browserAppPath: browserAppURL?.path, voiceDeviceUID: voiceDeviceUID,
                       mutesMeetingOnThisMac: mutesMeetingOnThisMac, alsoPlaysVelloHere: alsoPlaysVelloHere)
    }

    static func checklist() -> [MeetChecklist.Item] {
        MeetChecklist.items(browserName: browser?.name, browserInstalled: browserAppURL != nil, virtualMicFound: voiceDeviceUID != nil,
                            hearingAllowed: AudioCapturePermission.isGranted, accessibilityAllowed: AXIsProcessTrusted(), accountName: selfName)
    }
}

/// Where a meeting's sound comes from and goes.
struct MeetAudioSetup {
    /// The bot's browser to hear. Nil in a test with no browser: nothing is tapped.
    var browserBundleID: String?
    var browserAppPath: String?
    /// The virtual mic's output device (BlackHole). Nil: Vello can't be heard in the meeting, and says so.
    var voiceDeviceUID: String?
    var mutesMeetingOnThisMac: Bool
    var alsoPlaysVelloHere: Bool
}

enum MeetSetupWords {
    static let noVirtualMic = "BlackHole isn't installed, so the meeting can't hear Vello. Install BlackHole 2ch (free) and pick it in Settings › Meetings."
    static let noBrowser = "No browser of Vello's own is installed. Install Brave, Edge or Chromium (free) and sign in to Vello's Google account there."
    static let blackHoleURL = URL(string: "https://existential.audio/blackhole/")!
    static let blackHoleBrewCommand = "brew install --cask blackhole-2ch"
}
