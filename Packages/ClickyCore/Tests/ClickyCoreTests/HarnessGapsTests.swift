import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import ClickyCore

// The pure rules behind the 5 Dec harness gaps (items 2 to 10 of Addy's list).

struct FuzzyNamesTests {
    @Test func theOwnersBrandMatchesItsMisspellings() {
        for said in ["Valyonics", "Vellionics", "Velionix", "Vellonix", "vellionix", "VALYONIX"] {
            #expect(FuzzyNames.sameName(said, "Vellionix"), "\(said)")
        }
        #expect(!FuzzyNames.sameName("Valyonics", "Vello"))
        #expect(!FuzzyNames.sameName("Notion", "Motion") || FuzzyNames.similarity("Notion", "Motion") < 1)
    }

    @Test func bestPicksOnlyAClearWinner() {
        let names = ["vellionix-home-render", "vellionix-promo", "clicky", "staynest"]
        // Two projects start with the same word: the bare brand is ambiguous between them.
        #expect(FuzzyNames.best("Valyonics", among: names, name: { $0 }) == nil)
        #expect(FuzzyNames.best("Valyonics promo", among: names, name: { $0 }) == "vellionix-promo")
        #expect(FuzzyNames.best("clicky", among: names, name: { $0 }) == "clicky")
        #expect(FuzzyNames.best("stay nest", among: names, name: { $0 }) == "staynest")
        #expect(FuzzyNames.best("xyz", among: names, name: { $0 }) == nil)
    }

    @Test func botNamesMatchWhenMisheard() {
        let bots = ["Accountant", "mail manager · invoice scanner for work mail", "CEO", "Digger Boss"]
        #expect(FuzzyNames.best("Acountant", among: bots, name: { $0 }) == "Accountant")
        #expect(FuzzyNames.best("Diger Bos", among: bots, name: { $0 }) == "Digger Boss")
        #expect(FuzzyNames.best("Accounts", among: bots, name: { $0 }) == nil || FuzzyNames.best("Accounts", among: bots, name: { $0 }) == "Accountant")
    }

    @Test func likelyMeantNamesTheMisspelling() {
        let pairs = FuzzyNames.likelyMeant(in: "Find the Valyonics project and the ISL work", knownNames: ["Vellionix", "Vello", "clicky"])
        #expect(pairs.count == 1)
        #expect(pairs.first?.said == "valyonics")
        #expect(pairs.first?.meant == "Vellionix")
        #expect(FuzzyNames.likelyMeant(in: "check the Vellionix site", knownNames: ["Vellionix"]).isEmpty)
        #expect(FuzzyNames.note(for: pairs)?.contains("\"valyonics\" most likely means \"Vellionix\"") == true)
    }
}

struct TeamLedgerTests {
    @Test func aLedgerLineIsTakenOutAndKept() {
        let reply = "Two more came in.\n\n[LEDGER: held Motocare invoices = 77 | mail manager's 4 Dec route]\n"
        let taken = TeamLedger.extract(from: reply)
        #expect(taken.text == "Two more came in.")
        #expect(taken.changes == [.set(key: "held Motocare invoices", value: "77", source: "mail manager's 4 Dec route")])
        var ledger = TeamLedger()
        let date = Date(timeIntervalSince1970: 1_796_400_000)
        ledger.apply(taken.changes, by: "mail manager", at: date)
        #expect(ledger.entries[TeamLedger.normalisedKey("Motocare invoices held")]?.value == "77")
    }

    @Test func aDifferentValueFromAnotherBotIsShownAsAChange() {
        var ledger = TeamLedger()
        let date = Date(timeIntervalSince1970: 1_796_400_000)
        ledger.apply([.set(key: "held Motocare invoices", value: "9", source: nil)], by: "CEO", at: date)
        let changed = ledger.apply([.set(key: "Motocare invoices held", value: "77", source: "Gmail search")], by: "mail manager", at: date.addingTimeInterval(60))
        #expect(changed.count == 1)
        #expect(TeamLedger.contradictionNote(changed)?.contains("was 9 from CEO") == true)
        #expect(ledger.entries.count == 1)
        let block = ledger.promptBlock(now: date.addingTimeInterval(120))
        #expect(block.contains("Motocare invoices held = 77 (mail manager, 1m ago) [Gmail search]"))
    }

    @Test func forgetAndStreamingHide() {
        var ledger = TeamLedger()
        let date = Date()
        ledger.apply([.set(key: "Drive", value: "down", source: nil)], by: "Accountant", at: date)
        #expect(TeamLedger.change(from: "forget drive") == .forget(key: "drive"))
        ledger.apply([.forget(key: "drive")], by: "Accountant", at: date)
        #expect(ledger.entries.isEmpty)
        #expect(TeamLedger.withoutTags(streaming: "Done.\n[LEDG") == "Done.\n")
        // A line in code stays.
        #expect(TeamLedger.extract(from: "```\n[LEDGER: a = b]\n```").changes.isEmpty)
    }
}

struct ConnectorTurnHealthTests {
    static let initLine: [String: Any] = ["type": "system", "subtype": "init", "mcp_servers": [
        ["name": "claude.ai Gmail", "status": "pending"], ["name": "claude.ai Google Drive", "status": "connected"],
        ["name": "claude.ai Notion", "status": "needs-auth"],
    ]]

    @Test func theInitLineSaysWhatIsIn() {
        let servers = ConnectorTurnHealth.servers(fromInitEvent: Self.initLine)
        #expect(servers?["claude.ai Gmail"] == .pending)
        #expect(servers?["claude.ai Notion"] == .needsSignIn)
        #expect(ConnectorTurnHealth.servers(fromInitEvent: ["type": "assistant"]) == nil)
        let missing = ConnectorTurnHealth.missing(needed: ["claude.ai Gmail", "claude.ai Google Drive", "claude.ai Calendar"], servers: servers ?? [:])
        #expect(missing.map(\.server) == ["claude.ai Gmail", "claude.ai Calendar"])
    }

    @Test func aMissingAppRestartsTheTurnTwiceThenGoesAhead() {
        let missing: [(server: String, state: ConnectorTurnHealth.ServerState)] = [("claude.ai Gmail", .pending)]
        #expect(ConnectorTurnHealth.decision(missing: missing, attempt: 0) == .relaunch(afterSeconds: 4))
        #expect(ConnectorTurnHealth.decision(missing: missing, attempt: 1) == .relaunch(afterSeconds: 12))
        #expect(ConnectorTurnHealth.decision(missing: missing, attempt: 2) == .goAheadWithout(servers: ["claude.ai Gmail"], needsSignIn: []))
        #expect(ConnectorTurnHealth.decision(missing: [], attempt: 0) == .goAhead)
        // An expired sign-in doesn't come back by waiting.
        #expect(ConnectorTurnHealth.decision(missing: [("claude.ai Notion", .needsSignIn)], attempt: 0) == .goAheadWithout(servers: ["claude.ai Notion"], needsSignIn: ["claude.ai Notion"]))
    }

    @Test func theWordsNameTheApp() {
        #expect(ConnectorTurnHealth.alertTitle(apps: ["Gmail"]) == "Reconnect Gmail")
        #expect(ConnectorTurnHealth.alertTitle(apps: ["Gmail", "Google Drive"]) == "Reconnect Gmail and Google Drive")
        #expect(ConnectorTurnHealth.turnNote(missing: ["claude.ai Gmail"], needsSignIn: []).contains("Gmail isn't available on this turn"))
        #expect(ConnectorTurnHealth.environment["MCP_CONNECTION_NONBLOCKING"] == "false")
    }
}

struct AttachmentTextTests {
    @Test func savedPathsAreFoundInAToolResult() {
        let result = #"{"tool_response":[{"type":"text","text":"[Resource from claude.ai Gmail at gmail-attachment://1a/0] Binary content (application/pdf, 68.5KB) saved to /Users/a/.claude/projects/-x/2c70/tool-results/mcp-claude_ai_Gmail-blob-1794-3jdg04.pdf"}]}"#
        let paths = AttachmentText.savedFilePaths(in: result)
        #expect(paths == ["/Users/a/.claude/projects/-x/2c70/tool-results/mcp-claude_ai_Gmail-blob-1794-3jdg04.pdf"])
        #expect(AttachmentText.isToolResultFile(paths[0], claudeProjectsFolder: "/Users/a/.claude/projects"))
        #expect(!AttachmentText.isToolResultFile("/Users/a/Documents/secret.pdf", claudeProjectsFolder: "/Users/a/.claude/projects"))
        #expect(!AttachmentText.isToolResultFile("/Users/a/.claude/projects/../../.ssh/tool-results/x.pdf", claudeProjectsFolder: "/Users/a/.claude/projects"))
    }

    @Test func sheetsReadInColumnOrder() {
        let shared = AttachmentText.sharedStrings(fromXML: Data("<sst><si><t>Invoice</t></si><si><t>Amount</t></si><si><r><t>Moto</t></r><r><t>care</t></r></si></sst>".utf8))
        #expect(shared == ["Invoice", "Amount", "Motocare"])
        let sheet = """
        <worksheet><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1" t="s"><v>1</v></c></row>
        <row r="2"><c r="A2" t="s"><v>2</v></c><c r="B2"><v>1012566703</v></c><c r="C2"><v>4024.5</v></c></row></sheetData></worksheet>
        """
        let rows = AttachmentText.sheetRows(fromXML: Data(sheet.utf8), sharedStrings: shared)
        #expect(rows == [["Invoice", "", "Amount"], ["Motocare", "1012566703", "4024.5"]])
        #expect(AttachmentText.columnIndex("AA") == 26)
    }

    @Test func aRealPDFAndWorkbookAreRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("attachment-text-\(UUID().uuidString)/tool-results", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        // A one-page PDF with text in it.
        let pdf = folder.appendingPathComponent("invoice.pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let context = try #require(CGContext(pdf as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Invoice 1012566703 Total 4,024.50", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        context.textPosition = CGPoint(x: 20, y: 100)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
        let extracted = try #require(AttachmentText.extract(fileAt: pdf))
        #expect(extracted.text.contains("1012566703"))
        #expect(extracted.parts == 1)
        // The hook's answer carries the text and leaves a .txt beside the file.
        let input = "{\"tool_response\":\"Binary content saved to \(pdf.path)\"}"
        let output = try #require(AttachmentText.hookOutput(forHookInput: input, claudeProjectsFolder: folder.deletingLastPathComponent().deletingLastPathComponent().path))
        #expect(output.contains("additionalContext"))
        #expect(output.contains("1012566703"))
        #expect(FileManager.default.fileExists(atPath: pdf.path + ".txt"))
    }

    @Test func aWebFetchWithoutAPathFindsTheSessionsNewFile() throws {
        // A web fetch's answer says only "was saved to a local file": the session's own tool-results folder is looked in.
        let projects = FileManager.default.temporaryDirectory.appendingPathComponent("attachment-fetch-\(UUID().uuidString)", isDirectory: true)
        let session = projects.appendingPathComponent("-slug/abc123", isDirectory: true)
        let results = session.appendingPathComponent("tool-results", isDirectory: true)
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: projects) }
        let page = results.appendingPathComponent("webfetch-1-x.pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let context = try #require(CGContext(page as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Attikan Estate costs 650 rupees", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        context.textPosition = CGPoint(x: 20, y: 100)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
        try "not a document".write(to: results.appendingPathComponent("toolu_1.txt"), atomically: true, encoding: .utf8)
        let input = #"{"transcript_path":"\#(session.path).jsonl","tool_name":"WebFetch","tool_response":{"result":"[Binary content (application/pdf, 13KB) was saved to a local file for the caller.]"}}"#
        #expect(AttachmentText.freshToolResultFiles(transcriptPath: session.path + ".jsonl") == [page.path])
        let output = try #require(AttachmentText.hookOutput(forHookInput: input, claudeProjectsFolder: projects.path))
        #expect(output.contains("650 rupees"))
        // Read once: the next call finds nothing new.
        #expect(AttachmentText.freshToolResultFiles(transcriptPath: session.path + ".jsonl").isEmpty)
    }
}

struct CodingThreadSummaryTests {
    @Test func aClaudeTranscriptIsSummed() {
        let lines = [
            #"{"type":"user","timestamp":"2026-12-03T06:40:48.000Z","cwd":"/Users/a/Projects/vellionix","message":{"role":"user","content":"Build the ISL reader"}}"#,
            #"{"type":"assistant","timestamp":"2026-12-03T06:41:00.000Z","message":{"role":"assistant","content":[{"type":"text","text":"Starting with the camera."},{"type":"tool_use","name":"Write","input":{"file_path":"/Users/a/Projects/vellionix/reader.py"}},{"type":"tool_use","name":"Bash","input":{"command":"python3 reader.py --test"}}]}}"#,
            #"{"type":"user","timestamp":"2026-12-03T06:42:00.000Z","message":{"role":"user","content":[{"type":"tool_result","is_error":true,"content":"ModuleNotFoundError: No module named cv2"}]}}"#,
            #"{"type":"assistant","timestamp":"2026-12-03T06:43:00.000Z","message":{"role":"assistant","content":[{"type":"text","text":"cv2 is missing; the reader is written but untested."}]}}"#,
        ]
        let summary = CodingThreadSummary.fromClaude(lines: lines, threadID: "4fe9ce09")
        #expect(summary.folder == "/Users/a/Projects/vellionix")
        #expect(summary.firstRequest == "Build the ISL reader")
        #expect(summary.filesEdited == ["/Users/a/Projects/vellionix/reader.py"])
        #expect(summary.commands == ["python3 reader.py --test"])
        #expect(summary.errors.first?.contains("cv2") == true)
        let text = summary.text(now: Date(timeIntervalSince1970: 1_796_300_000))
        #expect(text.contains("First request: Build the ISL reader"))
        #expect(text.contains("waiting for the owner"))
    }

    @Test func aCodexRolloutIsSummed() {
        let lines = [
            #"{"timestamp":"2026-12-03T19:59:18.831Z","type":"session_meta","payload":{"cwd":"/Users/a/Projects/site"}}"#,
            #"{"timestamp":"2026-12-03T19:59:20.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Fix the header"}]}}"#,
            #"{"timestamp":"2026-12-03T19:59:30.000Z","type":"response_item","payload":{"type":"function_call","name":"shell","arguments":"{\"command\":[\"git\",\"status\"]}"}}"#,
            #"{"timestamp":"2026-12-03T19:59:40.000Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Header fixed."}]}}"#,
        ]
        let summary = CodingThreadSummary.fromCodex(lines: lines, threadID: "01a23d7d")
        #expect(summary.folder == "/Users/a/Projects/site")
        #expect(summary.firstRequest == "Fix the header")
        #expect(summary.commands == ["git status"])
        #expect(summary.recent.last?.text == "Header fixed.")
    }
}

struct CodingRunTroubleTests {
    @Test func theAutocompactPickerIsANotice() {
        let screen = """
          Autocompact now defaults to 400k tokens

          Auto will now compact near 400k tokens instead of 1M.

          ❯ Apply (all models)
            Apply (Opus 5.5 only)
            Keep 1M

          Enter to confirm · Esc to close
        """
        #expect(CodingRunTrouble.isDismissibleNotice(screen))
        #expect(!CodingRunTrouble.isDismissibleNotice("Do you want to make this edit?\n❯ 1. Yes\n  2. No\nEsc to cancel"))
    }

    @Test func endingsAreReadForTheirReason() {
        let overloaded = CodingRunTrouble.read(screen: "⏺ Working\n  ⎿  API Error: 529 overloaded_error\n", exitCode: 1)
        #expect(overloaded.kind == .passing)
        #expect(overloaded.errorLine?.contains("529") == true)
        #expect(CodingRunTrouble.shouldRetry(overloaded, retriesSoFar: 0, stoppedByOwner: false))
        #expect(!CodingRunTrouble.shouldRetry(overloaded, retriesSoFar: 2, stoppedByOwner: false))
        #expect(!CodingRunTrouble.shouldRetry(overloaded, retriesSoFar: 0, stoppedByOwner: true))
        let signedOut = CodingRunTrouble.read(screen: "Invalid API key · Please run /login", exitCode: 1)
        #expect(signedOut.kind == .needsOwner)
        let crash = CodingRunTrouble.read(screen: "Downloading datasets…", exitCode: 137)
        #expect(crash.kind == .passing)
        #expect(crash.errorLine == "it exited with code 137")
        #expect(CodingRunTrouble.failureNote(title: "Valyonics", reading: signedOut, retries: 0).contains("This needs you"))
        #expect(CodingRunTrouble.retryNote(title: "Valyonics", errorLine: "API Error: 529", attempt: 1).contains("(1 of 2)"))
    }
}

struct SandboxBrowsingTests {
    @Test func webJobsAreSpotted() {
        #expect(SandboxBrowsing.isWebJob("Find the price of the 250 g Attikan Estate on bluetokaicoffee.com"))
        #expect(SandboxBrowsing.isWebJob("search the web for HeyGen's pricing"))
        #expect(!SandboxBrowsing.isWebJob("search for the invoice in Finder"))
        #expect(!SandboxBrowsing.isWebJob("add this to the knowledge note in Notes"))
        #expect(!SandboxBrowsing.isWebJob("Make a new note in Stickies saying hello"))
        #expect(SandboxBrowsing.firstURL(in: "look at bluetokaicoffee.com/products/x please")?.absoluteString == "https://bluetokaicoffee.com/products/x")
    }

    @Test func onlyTheOpenWeb() {
        #expect(SandboxBrowsing.mayOpen(URL(string: "https://www.heygen.com/pricing")!))
        #expect(!SandboxBrowsing.mayOpen(URL(string: "http://localhost:3000")!))
        #expect(!SandboxBrowsing.mayOpen(URL(string: "http://192.168.1.4/admin")!))
        #expect(!SandboxBrowsing.mayOpen(URL(string: "file:///etc/passwd")!))
    }

    @Test func stepsParse() {
        #expect(SandboxBrowsing.parse(#"{"do":"click","id":4}"#) == .click(4))
        #expect(SandboxBrowsing.parse(#"Sure: {"do":"type","id":2,"text":"coffee","enter":true}"#) == .type(id: 2, text: "coffee", submit: true))
        #expect(SandboxBrowsing.parse(#"{"do":"open","url":"heygen.com/pricing"}"#) == .open(URL(string: "https://heygen.com/pricing")!))
        #expect(SandboxBrowsing.parse("no json") == nil)
        #expect(SandboxBrowsing.refusal(clicking: "Buy now") != nil)
        #expect(SandboxBrowsing.javaScriptString("it's \"x\"\n") == #""it's \"x\"\n""#)
    }
}
