//
//  BotBrowser.swift
//  ClickyCore
//
//  The bot's browser and the virtual mic: what Vello uses to sit in a call on its own account (a Google Meet today).
//  The bot's browser is a second Chromium browser signed in to Vello's own account, never the owner's everyday Google
//  Chrome, so Vello's account never mixes with the owner's. Vello hears only that browser (a Core Audio process tap, the
//  "virtual headphones") and speaks into it through a virtual microphone: an output device whose sound comes back out as
//  an input, BlackHole being the free one.
//
//  These are the same definitions as the X Space bot's branch (feature/vello-x-account, `CallOwnAccount.swift`); when
//  that branch is merged, keep one copy.
//

import Foundation

/// A Chromium-family browser that can be the bot's browser: a second browser, signed in to the bot's X account, that
/// Vello hears and speaks through.
public struct BotBrowserApp: Equatable, Sendable {
    public var bundleID: String
    public var name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

public enum BotBrowserChoice {
    /// The owner's everyday Google Chrome: never the bot's browser, so the bot's account never mixes with the owner's own.
    public static let everydayChromeBundleID = "com.google.Chrome"

    /// Offered in this order. All are Chromium, which plays a page's sound from a helper process of its own.
    public static let candidates: [BotBrowserApp] = [
        BotBrowserApp(bundleID: "com.brave.Browser", name: "Brave"),
        BotBrowserApp(bundleID: "com.microsoft.edgemac", name: "Microsoft Edge"),
        BotBrowserApp(bundleID: "org.chromium.Chromium", name: "Chromium"),
        BotBrowserApp(bundleID: "com.google.chrome.for.testing", name: "Google Chrome for Testing"),
        BotBrowserApp(bundleID: "com.vivaldi.Vivaldi", name: "Vivaldi"),
        BotBrowserApp(bundleID: "com.operasoftware.Opera", name: "Opera"),
    ]

    public static func isAllowed(bundleID: String) -> Bool {
        !bundleID.isEmpty && bundleID != everydayChromeBundleID
    }

    /// The first candidate that's installed, for a Mac where none was picked.
    public static func suggested(installedBundleIDs: [String]) -> BotBrowserApp? {
        candidates.first { installedBundleIDs.contains($0.bundleID) }
    }

    /// Whether a process playing sound is part of the bot's browser: the app itself or one of its helpers
    /// ("com.brave.Browser.helper", which is where Chromium plays a page's sound), told by bundle id or by its program
    /// living inside the browser's app.
    public static func processBelongs(processBundleID: String?, processPath: String?, browserBundleID: String, browserAppPath: String?) -> Bool {
        if let processBundleID, !browserBundleID.isEmpty, processBundleID == browserBundleID || processBundleID.hasPrefix(browserBundleID + ".") {
            return true
        }
        if let processPath, let browserAppPath, !browserAppPath.isEmpty {
            let folder = browserAppPath.hasSuffix("/") ? browserAppPath : browserAppPath + "/"
            return processPath.hasPrefix(folder)
        }
        return false
    }
}

/// The virtual microphone Vello's voice goes to: an output device whose sound comes back out as an input the bot's
/// browser can use as its mic. BlackHole is the free one.
public enum VirtualMicChoice {
    /// The first output device whose name has BlackHole in it. `devices`: (unique id, name) of every output device.
    public static func defaultDeviceUID(among devices: [(uid: String, name: String)]) -> String? {
        devices.first { $0.name.lowercased().contains("blackhole") }?.uid
    }
}
