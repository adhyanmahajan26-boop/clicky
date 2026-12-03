import Foundation
import Testing
@testable import ClickyCore

/// The owner's coding projects and threads: synthetic records only, never anyone's real chats.
struct CodingThreadIndexTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    static func record(_ harness: String, _ id: String, _ folder: String, _ title: String, _ minutesAgo: Double, mac: String = "studio") -> CodingThreadRecord {
        CodingThreadRecord(harness: harness, threadID: id, folder: folder, title: title, lastUsed: ago(minutesAgo), macID: mac, macName: mac == "studio" ? "Mac Studio" : "MacBook Air")
    }

    static let records: [CodingThreadRecord] = [
        record("claude", "aaaa1111-0000-0000-0000-000000000001", "/Users/me/Projects/shopfront", "Fix login redirect after sign in", 30),
        record("claude", "aaaa2222-0000-0000-0000-000000000002", "/Users/me/Projects/shopfront", "Add dark mode to the checkout page", 120),
        record("codex", "bbbb1111-0000-0000-0000-000000000003", "/Users/me/Projects/shopfront", "Speed up product search", 300),
        record("codex", "cccc1111-0000-0000-0000-000000000004", "/Users/me/Projects/recipe-box", "Import recipes from a CSV file", 60),
        record("claude", "dddd1111-0000-0000-0000-000000000005", "/Users/me/Projects/weather-cli", "Show a seven day forecast", 10),
        record("antigravity", "eeee1111-0000-0000-0000-000000000006", "/Users/me/Projects/weather-cli", "Add colour output", 5000),
    ]

    @Test func projectsComeNewestFirstWithTheirThreadsAcrossAgents() {
        let index = CodingThreadIndex(records: Self.records)
        #expect(index.projects.map(\.name) == ["weather-cli", "shopfront", "recipe-box"])
        let shop = index.projects[1]
        #expect(shop.threads.map(\.harness) == ["claude", "claude", "codex"])
        #expect(shop.threads.first?.title == "Fix login redirect after sign in")
        #expect(shop.agents == ["claude", "codex"])
    }

    @Test func goneFoldersAndDeniedFoldersAreDropped() {
        let index = CodingThreadIndex(records: Self.records, folderExists: { !$0.hasSuffix("recipe-box") }, isDenied: { $0.hasSuffix("weather-cli") })
        #expect(index.projects.map(\.name) == ["shopfront"])
    }

    @Test func twoFoldersWithOneNameAreToldApartByTheirParent() {
        let index = CodingThreadIndex(records: [
            Self.record("claude", "1111aaaa", "/Users/me/Projects/app", "One", 1),
            Self.record("codex", "2222bbbb", "/Users/me/Work/app", "Two", 2),
        ])
        #expect(Set(index.projects.map(\.name)) == ["Projects/app", "Work/app"])
    }

    @Test func titlesAreCutToEightyCharactersOnOneLine() {
        let long = String(repeating: "word ", count: 40) + "\nsecond line"
        let record = Self.record("claude", "x1234567", "/p/q", long, 1)
        #expect(record.title.count <= 80)
        #expect(!record.title.contains("\n"))
    }

    @Test func thePromptBlockStaysUnderItsCapAndIsTheSameEveryTime() {
        var many: [CodingThreadRecord] = []
        for project in 0..<40 {
            for thread in 0..<6 {
                many.append(Self.record(thread % 2 == 0 ? "claude" : "codex", "id\(project)-\(thread)-0000-0000", "/Users/me/Projects/project-number-\(project)",
                                        "A fairly long thread title about feature \(thread) of project \(project) with more words", Double(project * 10 + thread)))
            }
        }
        let index = CodingThreadIndex(records: many)
        let block = index.promptBlock(thisMacID: "studio", now: Self.now)
        #expect(block.count <= CodingThreadIndex.defaultCharacterCap)
        #expect(block == CodingThreadIndex(records: many.reversed()).promptBlock(thisMacID: "studio", now: Self.now))
        #expect(block.hasPrefix(CodingThreadIndex.blockHeading))
        // At most 3 threads under a project, and at most 20 projects.
        let projectLines = block.split(separator: "\n").filter { $0.hasPrefix("- ") }
        #expect(projectLines.count <= 20)
        #expect(!block.contains("feature 3 of project 0 "))
        let small = CodingThreadIndex(records: Self.records).promptBlock(thisMacID: "studio", now: Self.now)
        #expect(small.contains("- shopfront"))
        #expect(small.contains("claude aaaa1111 \"Fix login redirect after sign in\" 30m"))
    }

    @Test func theOtherMacsProjectsSayWhichMac() {
        let index = CodingThreadIndex(records: [Self.record("claude", "abcd1234", "/Users/me/Projects/notes", "Sync notes", 3, mac: "air")])
        #expect(index.promptBlock(thisMacID: "studio", now: Self.now).contains("- notes (on MacBook Air)"))
    }

    @Test func aProjectNameAndThreadTitleFindTheThread() {
        let guess = CodingThreadIndex(records: Self.records).match("in shopfront, fix the login redirect, it loops")
        #expect(guess.kind == .thread)
        #expect(guess.thread?.threadID == "aaaa1111-0000-0000-0000-000000000001")
        #expect(guess.confidence > 0.5)
        #expect(guess.reason.contains("shopfront"))
    }

    @Test func aTitleAloneFindsTheThread() {
        let guess = CodingThreadIndex(records: Self.records).match("fix the login redirect")
        #expect(guess.kind == .thread)
        #expect(guess.project?.name == "shopfront")
        #expect(guess.harness == "claude")
    }

    @Test func recencyBreaksATie() {
        let index = CodingThreadIndex(records: [
            Self.record("claude", "old00000", "/p/alpha", "Tidy the readme", 500),
            Self.record("codex", "new00000", "/p/beta", "Tidy the readme", 5),
        ])
        let guess = index.match("tidy the readme")
        #expect(guess.thread?.threadID == "new00000")
        #expect(guess.candidates.map(\.threadID) == ["new00000", "old00000"])
    }

    @Test func aNamedAgentWins() {
        let guess = CodingThreadIndex(records: Self.records).match("on codex, speed up the search in shopfront")
        #expect(guess.thread?.harness == "codex")
        #expect(guess.thread?.threadID == "bbbb1111-0000-0000-0000-000000000003")
    }

    @Test func newThreadWordsForceANewThread() {
        let guess = CodingThreadIndex(records: Self.records).match("start a new thread in shopfront to fix the login redirect")
        #expect(guess.kind == .newThread)
        #expect(guess.project?.name == "shopfront")
        #expect(guess.thread == nil)
    }

    @Test func aNamedProjectWithNoMatchingThreadIsNew() {
        let guess = CodingThreadIndex(records: Self.records).match("recipe-box: add a print button")
        #expect(guess.kind == .newThread)
        #expect(guess.project?.name == "recipe-box")
        #expect(guess.harness == "codex")
    }

    @Test func wordsThatMatchNothingAreUnsureWithTheBestFew() {
        let guess = CodingThreadIndex(records: Self.records).match("make the thing better")
        #expect(guess.kind == .unsure)
        #expect(guess.confidence == 0)
        #expect(!guess.candidates.isEmpty && guess.candidates.count <= 5)
        #expect(guess.candidates.first?.threadID == "dddd1111-0000-0000-0000-000000000005")
    }

    @Test func refreshIsAtMostEveryMinuteUnlessAsked() {
        #expect(CodingThreadIndex.needsRefresh(builtAt: nil))
        #expect(!CodingThreadIndex.needsRefresh(builtAt: Self.ago(0.5), now: Self.now))
        #expect(CodingThreadIndex.needsRefresh(builtAt: Self.ago(0.5), now: Self.now, asked: true))
        #expect(CodingThreadIndex.needsRefresh(builtAt: Self.ago(1.1), now: Self.now))
    }

    @Test func compactRecordsKeepTheSameCaps() {
        let index = CodingThreadIndex(records: Self.records)
        #expect(index.compactRecords(maximumProjects: 2, threadsPerProject: 1).map(\.threadID) == ["dddd1111-0000-0000-0000-000000000005", "aaaa1111-0000-0000-0000-000000000001"])
    }

    // MARK: [THREAD:]

    @Test func aThreadLineIsTakenOutAndParsed() {
        let taken = CodingThreadTag.extract(from: "I'll carry on there.\n[THREAD: shopfront | Claude Code | aaaa1111 | Fix the login redirect loop]")
        #expect(taken.text == "I'll carry on there.")
        #expect(taken.order == CodingThreadOrder(project: "shopfront", agent: "Claude Code", threadID: "aaaa1111", prompt: "Fix the login redirect loop"))
        #expect(taken.order?.harness == "claude")
    }

    @Test func barsAndBracketsInThePromptStayInThePrompt() {
        let taken = CodingThreadTag.extract(from: "[THREAD: shopfront | codex | new | Make `a | b` work and keep [x] checked]")
        #expect(taken.order?.threadID == nil)
        #expect(taken.order?.prompt == "Make `a | b` work and keep [x] checked")
        #expect(taken.text.isEmpty)
    }

    @Test func malformedLinesNeverShowAndStartNothing() {
        let missing = CodingThreadTag.extract(from: "Sure.\n[THREAD: shopfront | claude | new]")
        #expect(missing.order == nil)
        #expect(missing.text == "Sure.")
        let unclosed = CodingThreadTag.extract(from: "Sure.\n[THREAD: shopfront | claude | new | do it\nMore words.")
        #expect(unclosed.order == nil)
        #expect(!unclosed.text.contains("THREAD"))
        #expect(unclosed.text.contains("More words."))
        #expect(CodingThreadTag.extract(from: "[THREAD: <project name> | <agent> | new | <the prompt to send>]").order == nil)
    }

    @Test func theFirstOfTwoLinesWinsAndBothGo() {
        let taken = CodingThreadTag.extract(from: "[THREAD: a | claude | new | one]\nok\n[thread: b | codex | new | two]")
        #expect(taken.order?.project == "a")
        #expect(taken.text == "ok")
    }

    @Test func streamingHidesTheLineAsItArrives() {
        #expect(CodingThreadTag.withoutTags(streaming: "On it. [THR") == "On it. ")
        #expect(CodingThreadTag.withoutTags(streaming: "On it. [THREAD: shop | cla") == "On it. ")
        #expect(CodingThreadTag.withoutTags(streaming: "On it. [THREAD: s | c | new | p] Done") == "On it.  Done")
    }

    @Test func resolvingNeverInventsAProjectOrAThread() {
        let index = CodingThreadIndex(records: Self.records)
        let known = CodingThreadOrder(project: "shopfront", agent: "claude", threadID: "aaaa1111", prompt: "p")
        if case .existing(let project, let thread) = CodingThreadTag.resolve(known, in: index) {
            #expect(project.name == "shopfront")
            #expect(thread.threadID == "aaaa1111-0000-0000-0000-000000000001")
        } else { Issue.record("expected an existing thread") }
        #expect(CodingThreadTag.resolve(CodingThreadOrder(project: "nowhere", agent: "claude", threadID: nil, prompt: "p"), in: index) == .unknownProject("nowhere"))
        if case .unknownThread(_, let id) = CodingThreadTag.resolve(CodingThreadOrder(project: "shopfront", agent: "claude", threadID: "zzzz9999", prompt: "p"), in: index) {
            #expect(id == "zzzz9999")
        } else { Issue.record("expected an unknown thread") }
        if case .new(let project, let harness) = CodingThreadTag.resolve(CodingThreadOrder(project: "Recipe-Box", agent: "Codex", threadID: nil, prompt: "p"), in: index) {
            #expect(project.name == "recipe-box")
            #expect(harness == "codex")
        } else { Issue.record("expected a new thread") }
    }

    @Test func theHowToSaysOneLineNoInventionAndAsksWhenUnsure() {
        let howTo = BotProtocol.codingThreadsHowTo(owner: "Priya")
        #expect(howTo.contains("ONE line [THREAD:"))
        #expect(howTo.contains("never one that isn't there"))
        #expect(howTo.contains("ask Priya in words"))
        #expect(howTo.contains(CodingThreadIndex.blockHeading))
        // It must not contradict the harness line the CEO already has, or claim a run started before the owner's yes.
        #expect(howTo.contains("[TELL:] line for a harness still applies"))
        #expect(!howTo.contains("never use [TELL"))
        #expect(howTo.contains("so don't say it has started"))
        #expect(!howTo.contains("  "))
    }
}

struct CodingThreadStreamTests {
    @Test func aThreadLineSplitAcrossChunksIsNeverSpoken() {
        var stream = CodingThreadStream()
        var spoken = ""
        var orders: [CodingThreadOrder] = []
        for chunk in ["I'll send it there. [TH", "READ: shop | claude | ", "new | fix it] Anything else?"] {
            let out = stream.feed(chunk)
            spoken += out.speech
            orders += out.orders
        }
        let end = stream.finish()
        spoken += end.speech
        #expect(spoken == "I'll send it there.  Anything else?")
        #expect(orders.first?.project == "shop")
    }

    @Test func otherBracketsAreSpokenAndAnUnfinishedTagIsDropped() {
        var stream = CodingThreadStream()
        let first = stream.feed("A [note] here [THREAD: a | b | new | never closes")
        let end = stream.finish()
        #expect(first.speech + end.speech == "A [note] here ")
        #expect(end.orders.isEmpty)
    }
}

struct CodingThreadFilesTests {
    @Test func claudeSessionsSayTheirFolder() {
        let lines = [#"{"type":"summary","summary":"x"}"#, #"{"type":"user","cwd":"/Users/me/Projects/shop","message":{"content":"hi"}}"#]
        #expect(CodingThreadFiles.claudeFolder(lines: lines) == "/Users/me/Projects/shop")
    }

    @Test func codexRowsCarryTheirFolder() {
        let json = #"[{"id":"t1","cwd":"/p/a","title":"","first_user_message":"Speed up search","updated_at_ms":1800000000000}]"#
        let rows = CodingThreadFiles.codexThreads(sqliteJSON: json)
        #expect(rows.first?.folder == "/p/a")
        #expect(rows.first?.title == "Speed up search")
    }

    @Test func antigravityConversationsNeedAWorkspace() {
        let json = #"[{"conversation_id":"c1","title":"","preview":"Add a chart","last_modified_time":"2026-07-08 15:43:21.406307+00:00","workspace_uris":"[\"file:///Users/me/Projects/dash\"]"},{"conversation_id":"c2","title":"t","preview":"","last_modified_time":"2026-07-08 15:43:21+00:00","workspace_uris":""}]"#
        let rows = CodingThreadFiles.antigravityConversations(sqliteJSON: json)
        #expect(rows.count == 1)
        #expect(rows.first?.folder == "/Users/me/Projects/dash")
        #expect(rows.first?.title == "Add a chart")
        #expect(rows.first?.updatedAt == ISO8601DateFormatter().date(from: "2026-07-08T15:43:21Z"))
    }
}
