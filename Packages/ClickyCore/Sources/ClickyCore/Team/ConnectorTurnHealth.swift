//
//  ConnectorTurnHealth.swift
//  ClickyCore
//
//  Whether a bot's apps were really there at the start of its turn, from Claude Code's own `system/init` line, and what to do when
//  they weren't. Claude Code connects claude.ai connectors (Gmail, Drive, Calendar, Sheets, Docs, Notion, Shopify) in the
//  background and, by default, starts the turn after 5 seconds whether they're in or not; a resumed session is then told "these
//  tools are no longer available (their MCP server disconnected)", and the bot says Gmail dropped. On 2-5 Dec that happened to
//  Vello, the CEO, Accountant and the mail manager every day, while `claude mcp list` said everything was connected.
//
//  So: the turn waits longer for its servers (`environment`), the init line is read before the brain says anything, and a turn
//  whose apps aren't in is stopped and started again after a short wait (`decision`), up to `maximumRelaunches` times. When an
//  app still isn't in, the turn goes ahead with a plain note saying so, and the owner gets one clear "Reconnect Gmail" alert.
//

import Foundation

public enum ConnectorTurnHealth {
    /// Extra environment for a Claude Code bot turn: wait for MCP servers before the first request, for up to 20 seconds.
    public static let environment: [String: String] = [
        "MCP_CONNECTION_NONBLOCKING": "false",
        "MCP_CONNECT_TIMEOUT_MS": "20000",
    ]

    /// Starts of the same turn before it goes ahead without the app.
    public static let maximumRelaunches = 2
    /// Seconds to wait before each new start.
    public static let relaunchWaits: [Double] = [4, 12]

    /// One server's state on the init line.
    public enum ServerState: Equatable, Sendable {
        case connected, needsSignIn, failed, pending, other(String)

        init(_ raw: String) {
            switch raw.lowercased() {
            case "connected": self = .connected
            case "needs-auth", "needs_auth", "needsauth": self = .needsSignIn
            case "failed", "error": self = .failed
            case "pending", "connecting": self = .pending
            default: self = .other(raw)
            }
        }
    }

    /// The servers on a Claude Code `system/init` event, by name. Nil when the line isn't one.
    public static func servers(fromInitEvent event: [String: Any]) -> [String: ServerState]? {
        guard event["type"] as? String == "system", event["subtype"] as? String == "init" else { return nil }
        let listed = event["mcp_servers"] as? [[String: Any]] ?? []
        var states: [String: ServerState] = [:]
        for server in listed {
            guard let name = server["name"] as? String else { continue }
            states[name] = ServerState(server["status"] as? String ?? "")
        }
        return states
    }

    /// The servers this turn needs that aren't connected, with their state. A server missing from the list counts as failed.
    public static func missing(needed: [String], servers: [String: ServerState]) -> [(server: String, state: ServerState)] {
        needed.compactMap { name in
            let state = servers[name] ?? .failed
            return state == .connected ? nil : (name, state)
        }
    }

    public enum Decision: Equatable, Sendable {
        /// Everything it needs is in.
        case goAhead
        /// Stop this start before the brain answers, wait, and start the turn again.
        case relaunch(afterSeconds: Double)
        /// Out of tries: go ahead, telling the brain which apps aren't there, and tell the owner.
        case goAheadWithout(servers: [String], needsSignIn: [String])
    }

    /// What to do with a turn whose init line shows `missing`, on start number `attempt` (0 for the first).
    public static func decision(missing: [(server: String, state: ServerState)], attempt: Int) -> Decision {
        guard !missing.isEmpty else { return .goAhead }
        // A sign-in that's gone won't come back by waiting.
        let signIns = missing.filter { $0.state == .needsSignIn }.map(\.server)
        if signIns.count == missing.count { return .goAheadWithout(servers: missing.map(\.server), needsSignIn: signIns) }
        if attempt < maximumRelaunches { return .relaunch(afterSeconds: relaunchWaits[min(attempt, relaunchWaits.count - 1)]) }
        return .goAheadWithout(servers: missing.map(\.server), needsSignIn: signIns)
    }

    /// "claude.ai Gmail" as "Gmail".
    public static func appName(_ server: String) -> String {
        server.hasPrefix("claude.ai ") ? String(server.dropFirst("claude.ai ".count)) : server
    }

    /// What the brain is told when it goes ahead without some apps, so it says so plainly once instead of guessing.
    public static func turnNote(missing servers: [String], needsSignIn: [String]) -> String {
        let names = servers.map(appName)
        let list = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names.last!
        let why = needsSignIn.count == servers.count ? "its sign-in has expired" : "it didn't connect after three tries"
        return "(Vello: \(list) \(names.count == 1 ? "isn't" : "aren't") available on this turn: \(why). Vello has already asked " +
            "the owner to reconnect it and will tell you when it's back. Do what you can without it, and say in one line which part waits on \(list). " +
            "Don't tell the owner to reconnect it yourself: they already have the alert.)"
    }

    /// The owner's alert: "Reconnect Gmail" and one sentence.
    public static func alertTitle(apps: [String]) -> String {
        "Reconnect " + (apps.count == 1 ? apps[0] : apps.dropLast().joined(separator: ", ") + " and " + apps.last!)
    }

    public static func alertLine(botName: String, apps: [String], signIn: Bool) -> String {
        let list = apps.count == 1 ? apps[0] : apps.dropLast().joined(separator: ", ") + " and " + apps.last!
        return signIn
            ? "\(list)'s sign-in expired, so \(botName) can't use it. Reconnect it on claude.ai's Connectors page."
            : "\(list) dropped out of \(botName)'s turn three times. Vello keeps checking and \(botName) carries on when it's back; reconnecting it on claude.ai's Connectors page usually fixes it at once."
    }

    /// When to look again for an app that dropped out: soon, then less often, for about an hour.
    public static let recheckWaits: [Double] = [45, 120, 300, 600, 1200, 1800]
}
