//
//  PixelTestCommands.swift
//  leanring-buddy
//
//  Test-profile commands for the Pixel faces and the status language (TheoUIDriver only runs in the test profile):
//  uiPixel {action: "gallery", look?, theme?}      a Theo window with every state at 16, 28, 36 and 112 pt.
//  uiPixel {action: "seed"}                         the crew, each bot in a different state, for the list, Home and the menu bar.
//  uiPixel {action: "fail", bot, reason, step?}     a failure as a run or reply would record it.
//  uiPixel {action: "block", bot, connector}        a bot that reached for an app that needs a sign-in.
//  uiPixel {action: "connector", id, status}        stands in for `claude mcp list` (connected | needsSignIn | failed:<reason> | missing | clear).
//  uiPixel {action: "state", bot}                   which face shows and why.
//  uiPixel {action: "opened"}                       what the cards' buttons would have opened (links are recorded, never opened).
//  uiPixel {action: "alert", which?}                shows the newest alert inside a Theo window.
//  uiPixel {action: "reply", bot, text?}            a bot shown replying (text nil: stop).
//  uiPixel {action: "botFiles", bot, text, fromOwner?}  a finished reply's [PDF:], [FILE:] and [SAVE FILE:] lines, carried out as after a turn.
//  uiPixel {action: "checkout" | "checkoutPress" | "checkoutStop" | "checkoutState", …}  ShoppingTestCommands.swift.
//  uiPixel {action: "memoryNote" | "memoryNoteOpen" | "memoryForget" | "suggest" | "suggestAnswer" | "smarterState", …}  SmarterBotsTestCommands.swift.
//  uiPixel {action: "chat", bot | group, messages: [{from, text, minutesAgo}], append?}  plain messages written straight into a
//                                                   chat, with old and new times, for the bubbles and time lines (no model runs).
//  uiPixel {action: "windowSize", width, height}    the main window resized (clamped to its minimum), for layout checks.
//

import AppKit
import ClickyCore
import Combine
import SwiftUI

@MainActor
enum PixelTestCommands {
    private static var windows: [String: NSWindow] = [:]

    /// `uiPixel {action: "notchFaces", dir?, before?: [png paths]}`: the collapsed island ("a face in the notch") on the
    /// MacBook Air's geometry (1470 wide, notch 646…825 × 32, status items at 869, 917, 951) with the app's own bot faces
    /// (each bot's real look and state, drawn by PixelDrawing.faceImage, the still frame of the avatar's own drawing, since
    /// ImageRenderer can't draw the live Core Animation avatar), the black hardware notch and a grey camera dot painted on
    /// top. Rest, Vello thinking, a bot working, a bot needing you, a bot failed, no bots, dark and light; the expanded
    /// panel with 2 and 6 bots; and `sheet-dark.png` / `sheet-light.png`: the `before` pictures (rows) above the AFTER rows.
    /// Rendered offscreen; the display is never captured.
    static func renderNotchFaces(directory: String?, beforePaths: [String]) -> [String: Any] {
        let outputDirectory = URL(fileURLWithPath: directory ?? (NSHomeDirectory() + "/Library/Logs/Clicky/renders/notch-faces"), isDirectory: true)
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
        var layout = NotchGeometry.layout(for: NotchScreenMetrics(screenFrame: screen, safeAreaTopInset: 32,
                                                                  auxiliaryTopLeftArea: CGRect(x: 0, y: 924, width: 646, height: 32),
                                                                  auxiliaryTopRightArea: CGRect(x: 825, y: 924, width: 645, height: 32), menuBarHeight: 32))
        let statusItems = NotchScreenMetrics.simulatedStatusItemFrames(from: NotchScreenMetrics.defaultSimulatedStatusItems, screenFrame: screen, height: 32)
        layout.freeWidthRightOfNotch = (statusItems.map(\.minX).min() ?? 869) - layout.notchRect.maxX
        let others = BotsStore.shared.bots.filter { $0.id != NotchContent.defaultSelfBotID }
        func line(_ index: Int, _ lane: NotchBotLane) -> NotchBotLine {
            let bot = others.isEmpty ? nil : others[index % others.count]
            let state: String
            switch lane {
            case .needsYou: state = "needs"
            case .failed: state = "failed"
            case .working: state = "working"
            case .done: state = "done"
            case .ready: state = "awake"
            }
            return NotchBotLine(botID: bot?.id ?? NotchContent.defaultSelfBotID, name: bot?.name ?? "Vello", state: state, lane: lane,
                                line: lane == .needsYou ? "Sign in to Notion" : lane == .failed ? "GitHub sign-in expired" : lane == .working ? "Reading 6 sources" : "Nothing running",
                                button: lane == .working ? nil : lane == .needsYou ? "Sign in" : lane == .failed ? "Fix" : "Open", sinceText: lane == .working ? "4:12" : nil)
        }
        func makeContent(_ lines: [NotchBotLine], phase: NotchCompanionPhase = .idle) -> NotchContent {
            var made = NotchContent(phase: phase, statusText: phase == .thinking ? "thinking…" : "")
            made.apply(botBoard: NotchBots.board(from: lines))
            return made
        }
        let ready = [line(3, .ready), line(4, .ready), line(5, .ready)]
        let states: [(name: String, content: NotchContent, isExpanded: Bool)] = [
            ("rest", makeContent(ready), false),
            ("vello-thinking", makeContent(ready, phase: .thinking), false),
            ("bot-working", makeContent([line(0, .working)] + ready), false),
            ("bot-needs-you", makeContent([line(1, .needsYou), line(0, .working)] + ready), false),
            ("bot-failed", makeContent([line(2, .failed)] + ready), false),
            ("no-bots", NotchContent(), false),
            ("expanded-2bots", makeContent([line(1, .needsYou), line(0, .working)]), true),
            ("expanded-6bots", makeContent([line(1, .needsYou), line(2, .failed), line(0, .working), line(3, .working), line(4, .ready), line(5, .ready)]), true)
        ]
        var actions = NotchActions.inert
        actions.botFace = { botID, state in
            let bot = BotsStore.shared.bot(botID) ?? BotImport.starter(on: BotImport.starterEngineBeforeAnyBrain)
            return AnyView(Image(nsImage: PixelDrawing.faceImage(look: bot.crewLook.pixel, state: PixelState(rawValue: state) ?? .awake, size: 26,
                                                                 isDark: true, scale: 4))
                .resizable().interpolation(.high))
        }
        var written: [String] = []
        var faces: [String: String] = [:]
        var afterRows: [Bool: [URL]] = [true: [], false: []]
        for state in states {
            if !state.isExpanded {
                let choice = NotchFaceChoice.choose(for: state.content)
                faces[state.name] = "\(BotsStore.shared.bot(choice.botID)?.name ?? choice.botID):\(choice.state)"
            }
            for isDark in [true, false] {
                guard let data = NotchSimulationRender.pngData(content: state.content, layout: layout, isExpanded: state.isExpanded, actions: actions, scale: 2,
                                                               statusItemFrames: statusItems, isDark: isDark) else { continue }
                let url = outputDirectory.appendingPathComponent("\(state.name)-\(isDark ? "dark" : "light").png")
                try? data.write(to: url)
                written.append(url.path)
                if !state.isExpanded && state.name != "no-bots" { afterRows[isDark, default: []].append(url) }
            }
        }
        for isDark in [true, false] {
            let before = beforePaths.filter { $0.contains(isDark ? "-dark" : "-light") }.map { URL(fileURLWithPath: $0) }
            let url = outputDirectory.appendingPathComponent("sheet-\(isDark ? "dark" : "light").png")
            if writeSheet(before: before, after: afterRows[isDark] ?? [], to: url) { written.append(url.path) }
        }
        return ["written": written, "faces": faces, "island": ["x": layout.notchRect.minX - NotchGeometry.islandWingWidth, "freeWidthRightOfNotch": layout.freeWidthRightOfNotch ?? 0]]
    }

    /// BEFORE pictures stacked above AFTER pictures, each row labelled, one PNG.
    private static func writeSheet(before: [URL], after: [URL], to url: URL) -> Bool {
        let rows = before.map { ("BEFORE  " + $0.deletingPathExtension().lastPathComponent, $0) } + after.map { ("AFTER  " + $0.deletingPathExtension().lastPathComponent, $0) }
        let images = rows.compactMap { label, file -> (String, CGImage)? in
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
            return (label, image)
        }
        guard !images.isEmpty else { return false }
        let labelHeight = 36, gap = 12
        let width = images.map { $0.1.width }.max() ?? 0
        let height = images.reduce(0) { $0 + $1.1.height + labelHeight + gap }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.setFillColor(NSColor(white: 0.08, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var top = height
        for (label, image) in images {
            top -= labelHeight
            let graphics = NSGraphicsContext(cgContext: context, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            (label as NSString).draw(at: NSPoint(x: 12, y: top + 8), withAttributes: [.font: NSFont.systemFont(ofSize: 20, weight: .semibold),
                                                                                    .foregroundColor: label.hasPrefix("BEFORE") ? NSColor.systemOrange : NSColor.systemGreen])
            NSGraphicsContext.restoreGraphicsState()
            top -= image.height
            context.draw(image, in: CGRect(x: (width - image.width) / 2, y: top, width: image.width, height: image.height))
            top -= gap
        }
        guard let sheet = context.makeImage(), let data = NSBitmapImageRep(cgImage: sheet).representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: url)) != nil
    }

    static func run(_ command: [String: Any]) -> Any {
        let store = BotsStore.shared
        func bot(_ key: String = "bot") -> NativeBot? {
            guard let value = command[key] as? String else { return nil }
            return store.bot(value) ?? store.bots.first { $0.name.lowercased() == value.lowercased() }
        }
        switch command["action"] as? String ?? "" {
        case "gallery":
            return showGallery(look: command["look"] as? String ?? "theo", theme: command["theme"] as? String)
        case "seed":
            return seed()
        case "fail":
            guard let bot = bot() else { return ["error": "No such bot."] }
            store.recordFailure(of: bot.id, reason: command["reason"] as? String ?? "It stopped.", step: command["step"] as? String, runID: command["run"] as? String)
            return ["state": store.pixelState(of: bot).state.rawValue]
        case "clearFailure":
            guard let bot = bot() else { return ["error": "No such bot."] }
            store.clearFailure(of: bot.id)
            return ["state": store.pixelState(of: bot).state.rawValue]
        case "block":
            guard let bot = bot(), let connector = command["connector"] as? String else { return ["error": "Needs bot and connector."] }
            ConnectorHealth.shared.setBlock(bot.id, connectorID: connector, room: bot.id)
            return ["state": store.pixelState(of: bot).state.rawValue]
        case "connector":
            guard let id = command["id"] as? String, let status = command["status"] as? String else { return ["error": "Needs id and status."] }
            var map = UserDefaults.standard.dictionary(forKey: ConnectorHealth.testStatusKey) as? [String: String] ?? [:]
            map[id] = status == "clear" ? nil : status
            UserDefaults.standard.set(map, forKey: ConnectorHealth.testStatusKey)
            ConnectorHealth.shared.objectWillChange.send()
            store.objectWillChange.send()
            Task { await ConnectorHealth.shared.refresh() }
            return ["map": map]
        case "state":
            guard let bot = bot() else { return ["error": "No such bot."] }
            let facts = store.pixelFacts(of: bot)
            return ["state": store.pixelState(of: bot).state.rawValue, "status": store.liveStatus(of: bot), "failure": bot.lastFailure?.reason ?? NSNull(),
                    "blockedOn": ConnectorHealth.shared.block(of: bot.id)?.connectorID ?? NSNull(),
                    "facts": ["waiting": facts.isWaitingOnOwner, "failed": facts.hasUnseenFailure, "working": facts.isWorking, "thinking": facts.isThinking,
                              "done": facts.finishedRecently, "awake": facts.isAwake, "on": facts.isOn]] as [String: Any]
        case "opened":
            return ["opened": TheoOpen.recorded]
        case "alert":
            return showAlert()
        case "menubar":
            let summary = MenuBarFace.summary()
            let view = MenuBarPreview(current: summary).environment(\.colorScheme, .dark)
            var result = show(id: "menubar", title: "Menu bar", size: NSSize(width: 720, height: 300), view: view, theme: nil) as? [String: Any] ?? [:]
            result["state"] = summary.state.rawValue
            result["count"] = summary.count
            return result
        case "notch":
            let view = NotchPreview().environment(\.colorScheme, .dark)
            return show(id: "notch", title: "Notch", size: NSSize(width: 620, height: 760), view: view, theme: nil)
        case "notchFaces":
            // The collapsed island with the app's own bot faces over a simulated Air menu bar, rendered offscreen to PNGs.
            return renderNotchFaces(directory: command["dir"] as? String, beforePaths: command["before"] as? [String] ?? [])
        case "notchLine":
            // The notch's bot board right now: the chips' counts and each row, most urgent first.
            let board = NotchPanelController.botBoard(store: store, now: Date())
            let first = board.lines.first
            return ["title": first?.title as Any? ?? NSNull(), "line": first?.line as Any? ?? NSNull(), "button": first?.button as Any? ?? NSNull(),
                    "tally": ["needsYou": board.tally.needsYou, "failed": board.tally.failed, "working": board.tally.working],
                    "hidden": board.hiddenCount,
                    "rows": board.lines.map { ["bot": $0.botID, "lane": $0.title, "line": $0.line, "button": $0.button as Any? ?? NSNull()] as [String: Any] }] as [String: Any]
        case "panel":
            guard let manager = CompanionManager.current else { return ["error": "No companion."] }
            let view = TheoPanelView(companionManager: manager, close: {}).padding(16).background(Color.black)
            return show(id: "panel", title: "Menu bar panel", size: NSSize(width: 360, height: 820), view: view, theme: nil)
        case "alerts":
            return ["alerts": BotAlerts.shared.recent.map { ["bot": $0.botID, "state": $0.state.rawValue, "title": $0.title, "line": $0.line] }]
        case "reply":
            guard let bot = bot() else { return ["error": "No such bot."] }
            store.setReplyingForTest(bot.id, text: command["text"] as? String)
            return ["state": store.pixelState(of: bot).state.rawValue]
        case "unread":
            guard let bot = bot() else { return ["error": "No such bot."] }
            store.setUnreadForTest(bot.id, count: command["count"] as? Int ?? 1)
            return ["state": store.pixelState(of: bot).state.rawValue]
        case "grokBot":
            // A bot on Grok whose last reply failed because Grok was signed out, as BotRunner reports it.
            let bot = store.bots.first { $0.name == "Grok Scout" }
                ?? store.addBot(name: "Grok Scout", description: "Quick web lookups", instructions: "You are Grok Scout. Answer in one short line.", provider: "grok", model: "grok-4.7-build-fast", groupID: nil)
            var item = BotChatMessage(author: "user", text: "Say hello in three words.")
            item.at = Date().addingTimeInterval(-90)
            var failed = BotChatMessage(author: bot.id, text: "Couldn't reply: Grok isn't signed in. Run grok login, then try again.")
            failed.at = Date().addingTimeInterval(-80)
            store.seedForTest(bot.id, messages: [item, failed])
            store.recordFailure(of: bot.id, reason: "Grok isn't signed in. Run grok login, then try again.")
            HarnessCenter.shared.refresh(force: true)
            return ["bot": bot.id, "state": store.pixelState(of: bot).state.rawValue]
        case "noteTurn":
            // A bot's finished reply, through the same path BotsStore.reply uses after every turn.
            guard let bot = bot(), let text = command["text"] as? String else { return ["error": "Needs bot and text."] }
            var item = BotChatMessage(author: bot.id, text: text)
            item.at = Date()
            store.seedForTest(bot.id, messages: store.conversation(bot.id).messages + [item])
            ConnectorHealth.shared.noteTurn(bot: bot, answer: text, room: bot.id)
            return ["state": store.pixelState(of: bot).state.rawValue, "failure": store.bot(bot.id)?.lastFailure?.reason ?? NSNull(),
                    "block": ConnectorHealth.shared.block(of: bot.id)?.connectorID ?? NSNull()] as [String: Any]
        case "windowSize":
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Vello" }) else { return ["error": "No Vello window."] }
            let width = max(window.minSize.width, command["width"] as? Double ?? 1280)
            let height = max(window.minSize.height, command["height"] as? Double ?? 820)
            window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - height, width: width, height: height), display: true)
            return ["width": window.frame.width, "height": window.frame.height, "minWidth": window.minSize.width, "minHeight": window.minSize.height]
        case "chat":
            // Plain messages straight into a bot's or a group's chat, as if written then: no model runs.
            let conversationID: String
            if let groupID = command["group"] as? String {
                guard let group = store.group(groupID) ?? store.groups.first(where: { $0.name.lowercased() == groupID.lowercased() }) else { return ["error": "No such group."] }
                conversationID = group.roomID
            } else {
                guard let bot = bot() else { return ["error": "Needs bot or group."] }
                conversationID = bot.id
            }
            let items = (command["messages"] as? [[String: Any]] ?? []).compactMap { entry -> BotChatMessage? in
                guard let text = entry["text"] as? String else { return nil }
                let from = entry["from"] as? String ?? "user"
                let author = from == "user" ? "user" : (store.bot(from) ?? store.bots.first { $0.name.lowercased() == from.lowercased() })?.id
                guard let author else { return nil }
                var item = BotChatMessage(author: author, text: text)
                item.at = Date().addingTimeInterval(-60 * ((entry["minutesAgo"] as? Double) ?? 0))
                return item
            }
            let before = (command["append"] as? Bool ?? false) ? store.conversation(conversationID).messages : []
            store.seedForTest(conversationID, messages: before + items)
            return ["conversation": conversationID, "count": before.count + items.count]
        case "botFiles":
            // A bot's finished reply with file lines, through the same steps BotsStore.reply takes after a turn (BotFileCards.swift).
            guard let bot = bot(), let text = command["text"] as? String else { return ["error": "Needs bot and text."] }
            let pdfs = BotPDFOrder.extract(from: text)
            let files = BotFileOrder.extract(from: pdfs.text)
            if !files.text.isEmpty {
                store.seedForTest(bot.id, messages: store.conversation(bot.id).messages + [BotChatMessage(author: bot.id, text: files.text)])
            }
            store.carryOutFileOrders(pdfs: pdfs.files, attached: files.attached, saves: files.saves, bot: bot, conversationID: bot.id,
                                     fromOwner: command["fromOwner"] as? Bool ?? true, exchangeID: nil)
            let messages = store.conversation(bot.id).messages.suffix(pdfs.files.count + files.attached.count + files.saves.count)
            return ["said": files.text, "notes": messages.map { ["text": $0.text, "card": $0.card ?? NSNull()] as [String: Any] },
                    "opened": TheoOpen.recorded]
        case let action where ShoppingTestCommands.actions.contains(action):
            // Shopping: the checkout card against a stand-in store (ShoppingTestCommands.swift).
            return ShoppingTestCommands.run(command)
        case let action where SmarterBotsTestCommands.actions.contains(action):
            // Bots getting smarter: memory notes and [SUGGEST:] cards (SmarterBotsTestCommands.swift).
            return SmarterBotsTestCommands.run(command)
        case "makeYourBot":
            let target = bot() ?? store.bots.first { $0.name == "Builder" } ?? store.primary
            guard let target else { return ["error": "No bot."] }
            var look = target.crewLook
            if let shell = command["shell"] as? String { look.shell = shell }
            if let hat = (command["hat"] as? String).flatMap(CrewLook.Hat.init(rawValue:)) { look.hat = hat; look.antenna = .none }
            if let extra = (command["extra"] as? String).flatMap(CrewLook.Extra.init(rawValue:)) { look.extra = extra }
            if let eyes = (command["eyes"] as? String).flatMap(CrewLook.Eyes.init(rawValue:)) { look.eyes = eyes }
            let view = MakeYourBotSheet(name: target.name, look: look, isClicky: false) { saved in
                if let saved { store.setLook(saved, for: target.id) }
                windows["make"]?.close()
            }
            return show(id: "make", title: "Make your bot", size: NSSize(width: 1000, height: 640), view: view, theme: command["theme"] as? String)
        case "setup":
            guard let manager = CompanionManager.current else { return ["error": "No companion."] }
            let names: [String: SetupStep] = Dictionary(uniqueKeysWithValues: SetupStep.allCases.map { ("\($0)", $0) })
            let step = (command["step"] as? String).flatMap { names[$0] } ?? .welcome
            SetupGuideWindowController.show(companionManager: manager, step: step, activates: false)
            let window = NSApp.windows.first { $0.title == "Set up Vello" }
            return ["window": window?.windowNumber ?? 0, "step": "\(step)"]
        case "products":
            for (name, on) in command["on"] as? [String: Bool] ?? [:] {
                if let product = TheoProduct(rawValue: name) { TheoProducts.shared.set(product, on: on) }
            }
            return ["picked": TheoProducts.shared.picked.map(\.rawValue)]
        case "clearFolds":
            for id in PixelCardFolds.shared.folds.keys { PixelCardFolds.shared.unfold(id) }
            return ["ok": true]
        case "facesKey":
            return show(id: "faces", title: "What the faces mean", size: NSSize(width: 460, height: 470), view: FacesKeyView().environment(\.colorScheme, .dark), theme: nil)
        case "close":
            windows.values.forEach { $0.close() }
            windows = [:]
            SetupGuideWindowController.close()
            return ["ok": true]
        default:
            return ["error": "Unknown action."]
        }
    }

    // MARK: Gallery

    private static func showGallery(look: String, theme: String?) -> Any {
        let crew: [String: CrewLook] = ["theo": .theo, "clicky": .clicky, "builder": .builder, "researcher": .researcher, "designer": .designer,
                                        "reviewer": .reviewer, "inbox": .inbox, "editor": .copyEditor, "release": .release, "manager": .manager, "accountant": .accountant]
        let chosen = crew[look] ?? .theo
        let view = PixelGalleryView(look: chosen, name: look.capitalized)
            .environment(\.colorScheme, theme == "light" ? .light : .dark)
        return show(id: "gallery", title: "Pixel gallery", size: NSSize(width: 1180, height: 760), view: view, theme: theme)
    }

    private static func showAlert() -> Any {
        guard let alert = BotAlerts.shared.recent.first else { return ["error": "No alert yet."] }
        let view = BotAlertView(alert: alert).padding(24).background(DS.Colors.background)
        return show(id: "alert", title: "Alert", size: NSSize(width: 420, height: 200), view: view, theme: nil)
    }

    private static func show<Content: View>(id: String, title: String, size: NSSize, view: Content, theme: String?) -> Any {
        windows[id]?.close()
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: theme == "light" ? .aqua : .darkAqua)
        window.contentView = NSHostingView(rootView: view)
        // Beside Theo's own window, on Theo's monitor.
        if let main = NSApp.windows.first(where: { $0.isVisible && $0.title.contains("Vello") }) ?? NSApp.mainWindow {
            window.setFrameOrigin(NSPoint(x: main.frame.minX + 40, y: main.frame.maxY - size.height - 60))
        }
        window.orderFrontRegardless()
        windows[id] = window
        return ["window": window.windowNumber]
    }

    // MARK: Seeding the crew

    /// The crew from the design, each bot in a different state: needs you (a sign-in and a question), failed, working,
    /// thinking, done with an unread result, ready, asleep and off.
    private static func seed() -> Any {
        let store = BotsStore.shared
        func bot(_ name: String, _ role: String, provider: String = "claude") -> NativeBot {
            store.bots.first { $0.name == name } ?? store.addBot(name: name, description: role, instructions: "You are \(name).", provider: provider, model: "claude-haiku-5-5", groupID: nil)
        }
        let team: [(String, [(String, String)])] = [
            ("Engineering", [("Builder", "Builds what's asked"), ("Designer", "Draws screens"), ("Code Reviewer", "Reviews every change"), ("Release Mgr", "Ships releases")]),
            ("Growth", [("Researcher", "Reads and summarises"), ("Inbox Triage", "Sorts the mail"), ("Copy Editor", "Polishes the words")]),
            ("Planning", [("Manager", "Plans the week"), ("Accountant", "Keeps the books")]),
        ]
        var made: [String: NativeBot] = [:]
        for (section, members) in team {
            let id = store.layout.sections.first { $0.name == section }?.id ?? store.addSection(named: section)
            for (name, role) in members {
                var dressed = bot(name, role)
                dressed.look = .standard(id: dressed.id, name: name)
                dressed.lastFailure = nil
                dressed.enabled = true
                if name == "Researcher" { dressed.apps = ["notion", "drive", "chrome", "sheets"] }
                if name == "Inbox Triage" { dressed.apps = ["gmail"] }
                store.save(dressed)
                made[name] = dressed
                if let id { store.move("bot:\(dressed.id)", toSection: id) }
            }
        }
        let now = Date()
        func message(_ author: String, _ text: String, _ ago: TimeInterval) -> BotChatMessage {
            var item = BotChatMessage(author: author, text: text)
            item.at = now.addingTimeInterval(-ago)
            return item
        }
        // Needs you: a sign-in.
        if let researcher = made["Researcher"] {
            store.seedForTest(researcher.id, messages: [
                message("user", "Read the Q4 spec in Notion and list what changed since March.", 260),
                message(researcher.id, "On it. I'll read the spec and compare it with the March version. I can't access Notion right now: it needs you to sign in.", 240),
            ])
            ConnectorHealth.shared.setBlock(researcher.id, connectorID: "notion", room: researcher.id)
        }
        // Needs you: a question.
        if let inbox = made["Inbox Triage"] {
            store.seedForTest(inbox.id, messages: [
                message("user", "Go through this morning's mail.", 800),
                message(inbox.id, "3 emails want a reply from you. I drafted all three.\n\n[CHOOSE: Send the drafts? | Review drafts | Later]", 60),
            ])
        }
        // Failed.
        if let release = made["Release Mgr"] {
            store.seedForTest(release.id, messages: [
                message("user", "In one line, what does a release manager do? Don't run anything.", 900),
                message(release.id, "Couldn't reply: Your GitHub sign-in has expired. The changes are saved on this Mac and nothing was lost.", 540),
            ])
            store.recordFailure(of: release.id, reason: "Your GitHub sign-in has expired. The changes are saved on this Mac and nothing was lost.", step: "Push")
        }
        // Working: a live run.
        if let builder = made["Builder"] {
            var run = T3Run(id: "pixel-run-builder", title: "fix-login-test", folder: "/tmp/theo-demo", branch: "fix-login-test")
            run.phase = "running"
            run.stage = nil
            run.activity = "swift test ▸ 12 of 31 passed"
            run.startedAt = now.addingTimeInterval(-102)
            run.room = builder.id
            run.harness = "claude"
            run.model = "claude-haiku-5-5"
            store.injectRunForTest(run)
            store.seedForTest(builder.id, messages: [message("user", "Fix the failing login test.", 110)])
        }
        // Thinking: replying, nothing streamed yet.
        if let designer = made["Designer"] {
            store.seedForTest(designer.id, messages: [message("user", "Sketch the new settings screen.", 6)])
            store.setReplyingForTest(designer.id, text: "")
        }
        // Done, with an unread result.
        if let reviewer = made["Code Reviewer"] {
            store.seedForTest(reviewer.id, messages: [
                message("user", "Review PR #41.", 400),
                message(reviewer.id, "Approved PR #41. Two small notes left inline.", 100),
            ])
            store.setUnreadForTest(reviewer.id, count: 1)
        }
        // Asleep.
        for name in ["Copy Editor", "Manager"] {
            if let quiet = made[name] { store.seedForTest(quiet.id, messages: [message(quiet.id, "Nothing to do.", 7200)]) }
        }
        // Off.
        if var accountant = made["Accountant"] {
            accountant.enabled = false
            store.save(accountant)
        }
        return ["bots": made.mapValues { store.pixelState(of: $0).state.rawValue }]
    }
}

/// The notch as it draws the bots: the live board (from the store) collapsed and expanded, then Listening.
struct NotchPreview: View {
    var body: some View {
        let layout = NotchLayout.sample(hasPhysicalNotch: false)
        var actions = NotchActions.inert
        actions.botFace = { botID, state in
            guard let bot = BotsStore.shared.bot(botID) else { return AnyView(EmptyView()) }
            return AnyView(CrewAvatar(look: bot.crewLook, size: 26, pose: PixelState(rawValue: state) ?? .awake, interactive: false, name: bot.name, ring: .black))
        }
        var live = NotchContent()
        live.apply(botBoard: NotchPanelController.botBoard(store: BotsStore.shared, now: Date()))
        var listening = NotchContent(phase: .listening, statusText: "Listening…", captionText: "\u{201C}Hey Vello, what's Builder doing?\u{201D}")
        listening.apply(botBoard: NotchPanelController.botBoard(store: BotsStore.shared, now: Date()))
        let examples: [(NotchContent, Bool)] = [(live, false), (live, true), (listening, true)]
        return VStack(spacing: 14) {
            ForEach(Array(examples.enumerated()), id: \.offset) { _, example in
                NotchView(content: example.0, layout: layout, isExpanded: example.1, actions: actions, fixedAnimationDate: Date(timeIntervalSinceReferenceDate: 0))
                    .frame(height: NotchView.pillSize(content: example.0, layout: layout, isExpanded: example.1).height)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(white: 0.16))
    }
}

/// The menu bar icon as it is drawn, on a dark and a light menu bar: calm, working, needs you, failed, and what it shows now.
struct MenuBarPreview: View {
    let current: MenuBarFace.Summary
    private let samples: [(String, PixelState, Int)] = [("Calm", .awake, 0), ("Working", .working, 2), ("Needs you", .needs, 2), ("Failed", .failed, 1)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach([true, false], id: \.self) { dark in
                HStack(spacing: 34) {
                    ForEach(samples, id: \.0) { sample in item(sample.1, count: sample.2, dark: dark, label: sample.0) }
                }
                .padding(.horizontal, 18).frame(height: 54)
                .background(RoundedRectangle(cornerRadius: 10).fill(dark ? Color(white: 0.12) : Color(white: 0.93)))
            }
            HStack(spacing: 10) {
                Text("Now:").font(.system(size: 12)).foregroundColor(DS.Colors.textSecondary)
                item(current.state, count: current.count, dark: true, label: current.count > 0 ? "\(current.count) \(current.state.label.lowercased())" : "Calm")
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DS.Colors.background)
    }

    private func item(_ state: PixelState, count: Int, dark: Bool, label: String) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 3) {
                Image(nsImage: MenuBarFace.image(for: state, darkMenuBar: dark)).frame(width: 18, height: 18)
                if count > 0 { Text("\(count)").font(.system(size: 13, weight: .medium)).foregroundColor(dark ? .white : .black) }
            }
            Text(label).font(.system(size: 10)).foregroundColor(dark ? Color(white: 0.6) : Color(white: 0.35))
        }
    }
}

/// Every state at 16, 28, 36 and 112 pt, the pills, and the crew, for checking against kit/svg.
struct PixelGalleryView: View {
    let look: CrewLook
    let name: String
    private let sizes: [CGFloat] = [16, 28, 36, 112]
    private let crew: [(String, CrewLook)] = [("Vello", .theo), ("Pointer Assistant", .clicky), ("Builder", .builder), ("Researcher", .researcher), ("Designer", .designer),
                                              ("Code Reviewer", .reviewer), ("Inbox Triage", .inbox), ("Copy Editor", .copyEditor), ("Release Mgr", .release),
                                              ("Manager", .manager), ("Accountant", .accountant)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("\(name) in all ten states at 16, 28, 36 and 112 pt").font(.system(size: 13, weight: .semibold)).foregroundColor(DS.Colors.textSecondary)
                HStack(alignment: .top, spacing: 10) {
                    ForEach(PixelState.allCases, id: \.self) { state in
                        VStack(spacing: 10) {
                            ForEach(sizes, id: \.self) { size in
                                CrewAvatar(look: look, size: size, pose: state, interactive: false, name: name)
                                    .frame(width: max(size, 40), height: size)
                            }
                            StatusPill(state: state)
                        }
                        .frame(width: 104)
                    }
                }
                Rectangle().fill(DS.Colors.borderSubtle).frame(height: 1)
                HStack(spacing: 18) {
                    ForEach(crew, id: \.0) { item in
                        VStack(spacing: 6) {
                            CrewAvatar(look: item.1, size: 64, pose: .awake, interactive: false, name: item.0)
                            Text(item.0).font(.system(size: 11)).foregroundColor(DS.Colors.textSecondary).lineLimit(1)
                        }
                    }
                }
                HStack(spacing: 8) {
                    StatusPill(text: "Connected", tone: .good)
                    StatusPill(text: "Needs sign-in", tone: .warn)
                    StatusPill(text: "Can't connect", tone: .bad)
                    StatusPill(text: "Not connected", tone: .neutral)
                    StatusPill(text: "Checking", tone: .checking)
                    StatusPill(text: "Skills", tone: .neutral)
                    StatusPill(text: "Asleep", tone: .asleep)
                }
            }
            .padding(24)
        }
        .background(DS.Colors.background)
    }
}
