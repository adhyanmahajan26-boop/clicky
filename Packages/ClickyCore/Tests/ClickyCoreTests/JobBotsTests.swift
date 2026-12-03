import Foundation
import Testing
@testable import ClickyCore

/// The ready-made job bots ("start with a bot that knows the job") and the Look ahead routine ("bots take initiative").
struct JobBotsTests {
    private func team(_ id: String) -> ReadyMadeTeam { ReadyMadeTeams.builtIn.first { $0.id == id }! }

    @Test func theCatalogDecodesWithTheNewJobTeams() {
        #expect(ReadyMadeTeams.builtIn.count == 11)
        let names = ReadyMadeTeams.builtIn.map(\.name)
        for wanted in ["Talent Scout", "Paid Media", "Bug Reproduction", "Sales Team", "Money Desk", "Personal Office"] {
            #expect(names.contains(wanted), "\(wanted) is missing")
        }
        // The eight teams that shipped before keep their ids and order, so a saved change or a removed team still finds its team.
        #expect(Array(ReadyMadeTeams.builtIn.map(\.id).prefix(8)) == ["research", "content", "code", "office", "sales", "money", "support", "digger"])
    }

    @Test func everyBotHasAUniqueNameAShortEnoughJobAndAValidManager() {
        var names: [String] = []
        for team in ReadyMadeTeams.builtIn {
            #expect(ReadyMadeTeams.problem(with: team) == nil, "\(team.name)")
            #expect(!team.manager.name.isEmpty && !team.workers.isEmpty && team.workers.count <= ReadyMadeTeams.mostWorkers)
            let order = ReadyMadeTeams.order(for: team, existingBotNames: [], existingCategoryNames: [])
            #expect(order.categories.first?.manager == team.manager.name, "\(team.name)'s manager isn't its first bot")
            for member in team.members {
                #expect(member.instructions.count <= 4_000, "\(member.name): \(member.instructions.count) characters")
                names.append(member.name.lowercased())
            }
        }
        #expect(Set(names).count == names.count)
    }

    /// Bots that were already shipped keep their names (owners may have them installed); the near-matches only gained bots.
    @Test func theNearMatchesKeepEveryBotTheyHad() {
        #expect(team("sales").members.map(\.name) == ["Sales Lead", "Lead Finder", "Outreach Writer", "Follow-up Keeper", "Intent Scorer"])
        #expect(team("money").members.map(\.name) == ["Finance Lead", "Bookkeeper", "Budget Watcher", "Invoice Chaser", "Receipt Logger"])
        #expect(team("office").members.map(\.name) == ["Chief of Staff", "Inbox Sorter", "Scheduler", "Task Keeper", "Thread Follower"])
    }

    @Test func theNearMatchesCoverTheReferenceJobs() {
        let sales = team("sales").members.map(\.instructions).joined(separator: " ")
        for needed in ["researches accounts", "score", "owner's own voice", "outreach-review.md", "Approve / Edit / Skip", "Nothing is sent until the owner approves"] {
            #expect(sales.contains(needed), "Sales Team: \(needed)")
        }
        let money = team("money").members.map(\.instructions).joined(separator: " ")
        for needed in ["receipts from", "receipts-log.md", "weekly-money.md", "missing a category", "nudge", "only after the owner's yes"] {
            #expect(money.contains(needed), "Money Desk: \(needed)")
        }
        let office = team("office").members.map(\.instructions).joined(separator: " ")
        for needed in ["email app, a calendar app, a chat app and a notes app", "daily-digest.md", "dropped threads", "follow-up draft"] {
            #expect(office.contains(needed), "Personal Office: \(needed)")
        }
    }

    @Test func theNewTeamsRunCheapWithASonnetManager() {
        for id in ["talent", "paidmedia", "bugrepro"] {
            let team = team(id)
            #expect(team.manager.model == "sonnet", "\(team.name)")
            #expect(team.workers.allSatisfy { $0.model == "haiku" }, "\(team.name)")
            #expect((1...3).contains(team.workers.count))
        }
        for id in ["sales", "money", "office"] {
            #expect(team(id).workers.last?.model == "haiku")
        }
    }

    /// Honest about what Vello can do: apps come from Connectors, a missing app is asked about once, every send waits for a yes,
    /// deliverables are files.
    @Test func theJobInstructionsAreHonestAboutVellosAbilities() {
        let talent = team("talent").members.map(\.instructions).joined(separator: " ")
        #expect(talent.contains("skip anyone already in it") && talent.contains("candidates-review.md") && talent.contains("Never book, send or move anything"))
        #expect(talent.contains("calendar app in Connectors"))
        let media = team("paidmedia").members.map(\.instructions).joined(separator: " ")
        #expect(media.contains("budget-changes.md") && media.contains("held until the owner approves") && media.contains("never change a budget"))
        let bugs = team("bugrepro").members.map(\.instructions).joined(separator: " ")
        #expect(bugs.contains("repro-steps.md") && bugs.contains("console-log.txt") && bugs.contains("[FILE: repro-steps.md]"))
        #expect(bugs.contains("[TELL: Vello:") && bugs.contains("Pointer Assistant") && bugs.contains("no browser or screen of your own"))
        for id in ["talent", "paidmedia", "bugrepro", "sales", "money", "office"] {
            for member in team(id).members where member.instructions.contains("[CHOOSE:") {
                // The card in BotProtocol.askingStyle's form: a question, then options with a few words each.
                #expect(member.instructions.range(of: #"\[CHOOSE: [^|\]]+\?( \| [^|\]:]+: [^|\]]+){2,4}\]"#, options: .regularExpression) != nil, "\(member.name)")
            }
        }
    }

    /// A stranger can use any of them: no owner's name, no fixed path, nothing that needs Claude Code, no old product names.
    @Test func noInstructionNamesTheOwnerAPathOrAHarness() {
        for team in ReadyMadeTeams.builtIn {
            for member in team.members {
                let text = member.instructions + member.does + team.purpose
                for banned in ["Addy", "Adhyan", "/Users/", "~/", "Claude Code", "Theo", "Clicky"] {
                    #expect(!text.contains(banned), "\(member.name) says \(banned)")
                }
            }
        }
    }

    @Test func addingTalentScoutTwiceNumbersTheSecond() {
        let first = ReadyMadeTeams.order(for: team("talent"), existingBotNames: ["Vello"], existingCategoryNames: [])
        #expect(first.categories.first?.name == "Talent Scout")
        #expect(first.bots.map(\.model) == ["sonnet", "haiku", "haiku", "haiku"])
        let second = ReadyMadeTeams.order(for: team("talent"), existingBotNames: first.bots.map(\.name), existingCategoryNames: ["Talent Scout"])
        #expect(second.categories.first?.name == "Talent Scout 2")
        #expect(second.bots.first?.name == "Talent Lead 2")
        #expect(second.bots[0].instructions.contains("Candidate Sourcer 2 the search"))
    }

    // MARK: - Look ahead

    private var prompt: String {
        LookAheadRoutine.prompt(botName: "Account Keeper", job: "Keeps the customer accounts healthy and renewing.", apps: ["Gmail", "Notion Calendar"], owner: "Priya")
    }

    @Test func theLookAheadPromptCarriesTheJobAndTheApps() {
        #expect(prompt.contains("You are Account Keeper. Your job: Keeps the customer accounts healthy and renewing."))
        #expect(prompt.contains("Look in your apps (Gmail, Notion Calendar), your memory, your files and your chat."))
        #expect(prompt.contains("next 7 days"))
        #expect(prompt.contains("which Priya switched on"))
        let bare = LookAheadRoutine.prompt(botName: "Solo", job: "", apps: [], owner: "the owner")
        #expect(bare.contains("You are Solo.\n") && bare.contains("You have no apps right now"))
    }

    @Test func theLookAheadPromptProposesDraftsOnlyAndOneCard() {
        #expect(prompt.contains("only as drafts and files"))
        #expect(prompt.contains("[FILE: file name]"))
        #expect(prompt.contains("Never say anything was sent, posted, booked or bought"))
        #expect(prompt.components(separatedBy: "[CHOOSE:").count == 2, "exactly one card")
        #expect(prompt.contains("Not now: leave it for today]"))
        #expect(prompt.contains("at most 3 concrete next steps"))
        #expect(prompt.contains("answer with exactly [SILENT] and nothing else"))
        // The chat's card takes its first option by itself after a while, so no option may be one that sends.
        #expect(prompt.contains("never a send, post, booking, purchase or deletion. If nobody answers, the card waits"))
        // A card that offers "Not now" never picks its first step by itself; an ordinary choice card still does.
        let proposal = BotCallPrompt.parse("Drafts are ready.\n[CHOOSE: What should I do next? | Review the drafts: open them | Not now: leave it for today]")
        #expect(proposal?.waitsForTheOwner == true)
        let ordinary = BotCallPrompt.parse("[CHOOSE: How should each screen be split? | Side by side: best for code | Stacked: better for timelines]")
        #expect(ordinary?.waitsForTheOwner == false)
    }

    @Test func theLookAheadPromptNeverStartsWorkOnItsOwn() {
        for forbidden in ["do not send, post, reply, book, buy, pay, move money or delete anything", "do not start a coding run",
                          "do not set up a routine or write a ```routine block", "do not hand screen jobs to anyone"] {
            #expect(prompt.contains(forbidden), "\(forbidden)")
        }
        #expect(!prompt.contains("Addy") && !prompt.contains("Theo") && !prompt.contains("Clicky"))
    }

    /// The look-ahead run rides on top of the bot's usual how-tos: it must not say anything they contradict.
    @Test func theLookAheadPromptAgreesWithTheBotProtocol() {
        // Its card is the asking card every bot knows: same opening, and its option count is within "two to four".
        #expect(BotProtocol.askingStyle.contains("[CHOOSE: the question | First option: a few words on it"))
        #expect(BotProtocol.askingStyle.contains("Two to four options"))
        #expect((2...4).contains(LookAheadRoutine.mostSteps + 1))
        #expect(BotProtocol.askingStyle.contains("don't also list the options in your words") && prompt.contains("don't also list the steps in your words"))
        // Its quiet answer is the one a routine run is recorded quiet by, and a look-ahead run is a check, not a delivery.
        #expect(prompt.contains(RoutineQuiet.marker))
        #expect(RoutineQuiet.isQuiet(RoutineQuiet.marker))
        #expect(RoutineQuiet.howTo(owner: "Priya").contains("If this run is a check and nothing has changed"))
        // Routines and coding runs only ever come from the owner's own words, as the how-tos say.
        #expect(BotProtocol.routineHowTo(owner: "Priya").contains("when Priya asks for something on a schedule"))
        #expect(BotProtocol.codingHowTo(harnessLabel: "Codex").contains("when the owner asks to build"))
        #expect(prompt.contains("Those wait for Priya's own words"))
        // Files go out the way BotFileOrder says.
        #expect(BotFileOrder.howTo(owner: "Priya").contains("put a line [FILE: file name] in your reply"))
        // Nothing in the how-tos tells a bot to send on its own, which the look-ahead run would otherwise contradict.
        let shared = [BotProtocol.houseStyle(owner: "Priya"), BotProtocol.askingStyle, BotProtocol.routineHowTo(owner: "Priya"),
                      BotFileOrder.howTo(owner: "Priya"), RoutineQuiet.howTo(owner: "Priya")].joined(separator: "\n")
        for phrase in ["send it yourself", "without asking", "post it straight"] { #expect(!shared.contains(phrase)) }
    }

    @Test func lookAheadIsWeekdayMornings() {
        #expect(LookAheadRoutine.scheduleWords == "weekdays 08:30")
        #expect(LookAheadRoutine.hour == 8 && LookAheadRoutine.minute == 30)
        #expect(LookAheadRoutine.caption == "Runs once each weekday morning on this bot's model.")
    }
}
