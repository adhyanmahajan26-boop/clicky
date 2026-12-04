import Foundation
import Testing
@testable import ClickyCore

struct ClaudeSessionsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func stamp(_ secondsAgo: Double) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: now.addingTimeInterval(-secondsAgo))
    }

    private func user(_ text: String, _ secondsAgo: Double) -> String {
        #"{"type":"user","cwd":"/Users/me/Code/app","timestamp":"\#(stamp(secondsAgo))","message":{"role":"user","content":"\#(text)"}}"#
    }

    private func assistant(text: String, tool: String?, _ secondsAgo: Double) -> String {
        var blocks = [#"{"type":"text","text":"\#(text)"}"#]
        if let tool { blocks.append(#"{"type":"tool_use","id":"t1","name":"\#(tool)","input":{}}"#) }
        return #"{"type":"assistant","timestamp":"\#(stamp(secondsAgo))","message":{"role":"assistant","content":[\#(blocks.joined(separator: ","))]}}"#
    }

    @Test func aRunningToolIsWorking() {
        let digest = ClaudeSessions.digest(tailLines: [user("fix the tests", 50), assistant(text: "Running them.", tool: "Bash", 20)],
                                           sessionID: "s1", fallbackFolder: "", fileModified: nil, now: now)
        #expect(digest.status == .working)
        #expect(digest.folder == "/Users/me/Code/app")
        #expect(digest.lastAsk == "fix the tests")
        #expect(digest.lastTool == "Bash")
    }

    @Test func anAnswerIsAFinishedTurnAndAQuestionWaits() {
        let finished = ClaudeSessions.digest(tailLines: [user("hi", 300), assistant(text: "All done.", tool: nil, 200)],
                                             sessionID: "s", fallbackFolder: "x", fileModified: nil, now: now)
        #expect(finished.status == .finishedTurn)
        let asking = ClaudeSessions.digest(tailLines: [assistant(text: "Which one?", tool: "AskUserQuestion", 900)],
                                           sessionID: "s", fallbackFolder: "x", fileModified: nil, now: now)
        #expect(asking.status == .waitingForOwner)
        let old = ClaudeSessions.digest(tailLines: [assistant(text: "Done.", tool: nil, 7_200)],
                                        sessionID: "s", fallbackFolder: "/a/b", fileModified: nil, now: now)
        #expect(old.status == .idle)
        #expect(old.folder == "/a/b")
    }

    @Test func remindersAreNotTheOwnersWords() {
        let digest = ClaudeSessions.digest(tailLines: [user("real ask", 100), user("<system-reminder>x</system-reminder>", 90)],
                                           sessionID: "s", fallbackFolder: "", fileModified: nil, now: now)
        #expect(digest.lastAsk == "real ask")
    }

    @Test func theReportNamesFoldersAndTheSidebar() {
        let digest = ClaudeSessionDigest(sessionID: "s", folder: "/Users/me/Code/app", status: .working, lastActivity: now.addingTimeInterval(-30),
                                         lastAsk: "fix it", lastWords: "on it", lastTool: "Edit", title: "")
        let report = ClaudeSessions.report([digest], claudeAppSidebar: ["Fix login", " "], now: now)
        #expect(report.contains("app: working right now, last active just now, now using Edit."))
        #expect(report.contains("The Claude app's sidebar shows: Fix login"))
        #expect(ClaudeSessions.report([], claudeAppSidebar: [], now: now).contains("No Claude Code session"))
    }
}
