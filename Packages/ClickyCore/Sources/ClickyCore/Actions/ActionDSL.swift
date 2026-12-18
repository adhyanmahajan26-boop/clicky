//
//  ActionDSL.swift
//  ClickyCore
//
//  P7 computer-use actions: the <actions> block Claude answers with when the
//  owner asks Clicky to *do* something on his Mac ("open chrome and google
//  this", "open the second link", "highlight the important facts",
//  "summarize the article on screen"). The block body is one JSON object:
//
//    <actions>{"goal":"find ramen near me",
//              "steps":[{"do":"open_app","name":"Google Chrome"},
//                       {"do":"search","query":"ramen near me","engine":"google"}],
//              "done":false}</actions>
//
//  Steps (field names exactly as the prompt teaches them):
//    open_app {name | bundle}            open_url {url}  (http/https only)
//    search {query, engine: google|youtube}
//    click {id} | {text} | {x, y, screen?} type {id?, text, enter?}
//      (5 Dec: a button may be clicked by its visible words or by its pixel position on SCREEN n's screenshot, so
//       Pointer Assistant never has to reach a button it can see by tabbing or arrowing to it)
//    key {combo}  ("cmd+t", "shift+tab", "return")
//    scroll {id?, direction: up|down|left|right, amount 1…10}
//    select_copy {id | text}             wait {seconds ≤ 5}
//    switch_window {app | title}
//    highlight {targets: [id | "#id" | "exact text"], notes?: [String]}
//    summarize {text?, title?}           code_task {project?, instructions}
//    read_article {}                     (P8: the whole article's text comes back)
//    notes {title?, summary, items: [{note, quote}]}   (P8: the notes panel)
//
//  A highlight target that is a sentence (ActionHighlightTarget.isSentence)
//  is drawn as a highlighter stroke over the exact text runs, per line,
//  that follows the page as it scrolls (the app's ArticleHighlightController);
//  an element id or a short label is still an underline / box mark.
//
//  `id` is an element id of the screen the answer was given for (the
//  grounding lists, #n). "done": true says these are the last steps (no
//  observe turn after them). The parser is strict about the envelope
//  (size, JSON, step count) and lenient per step: a step it can't use is
//  listed in `rejectedSteps` (the model hears why) and the rest still run.
//

import Foundation

public enum ActionSearchEngine: String, Equatable, Sendable, CaseIterable {
    case google
    case youtube

    /// The results page for `query` (percent-encoded as a query value).
    public func resultsURL(for query: String) -> URL? {
        var components: URLComponents
        switch self {
        case .google:
            components = URLComponents(string: "https://www.google.com/search")!
            components.queryItems = [URLQueryItem(name: "q", value: query)]
        case .youtube:
            components = URLComponents(string: "https://www.youtube.com/results")!
            components.queryItems = [URLQueryItem(name: "search_query", value: query)]
        }
        // URLComponents leaves "+" and "&"-safe characters alone; "+" would read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }
}

public enum ActionScrollDirection: String, Equatable, Sendable, CaseIterable {
    case up, down, left, right
}

/// What a highlight step marks: an element id or exact on-screen text.
public enum ActionHighlightTarget: Equatable, Sendable {
    case element(Int)
    case text(String)

    /// Text long enough to be a sentence (≥ 5 words or ≥ 40 characters):
    /// drawn as a highlighter stroke over the text, not as a mark.
    public var isSentence: Bool {
        guard case .text(let text) = self else { return false }
        return text.count >= 40 || text.split(whereSeparator: \.isWhitespace).count >= 5
    }

    public var text: String? {
        if case .text(let text) = self { return text }
        return nil
    }
}

public enum ActionKeyModifier: String, Equatable, Hashable, Sendable, CaseIterable, Comparable {
    case control, option, shift, command

    public static func < (lhs: ActionKeyModifier, rhs: ActionKeyModifier) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    var shortName: String {
        switch self {
        case .control: return "ctrl"
        case .option: return "opt"
        case .shift: return "shift"
        case .command: return "cmd"
        }
    }
}

/// One key press with its modifiers, e.g. cmd+shift+n.
public struct ActionKeyCombo: Equatable, Hashable, Sendable {
    public var modifiers: Set<ActionKeyModifier>
    /// Normalised key name: "a"…"z", "0"…"9", "return", "tab", "space",
    /// "delete", "forwarddelete", "escape", "left", "right", "up", "down",
    /// "pageup", "pagedown", "home", "end", "f1"…"f12", or punctuation.
    public var key: String
    /// macOS virtual key code (kVK_*).
    public var virtualKeyCode: UInt16

    public init(modifiers: Set<ActionKeyModifier>, key: String, virtualKeyCode: UInt16) {
        self.modifiers = modifiers
        self.key = key
        self.virtualKeyCode = virtualKeyCode
    }

    /// Return or keypad Enter, with or without modifiers.
    public var isReturnKey: Bool { key == "return" || key == "enter" }

    /// "cmd+shift+n" (modifiers in a fixed order).
    public var displayText: String {
        (modifiers.sorted().map(\.shortName) + [key]).joined(separator: "+")
    }

    static let modifierAliases: [String: ActionKeyModifier] = [
        "cmd": .command, "command": .command, "⌘": .command, "meta": .command, "super": .command,
        "shift": .shift, "⇧": .shift,
        "opt": .option, "option": .option, "alt": .option, "⌥": .option,
        "ctrl": .control, "control": .control, "ctl": .control, "⌃": .control
    ]

    static let keyAliases: [String: String] = [
        "enter": "enter", "return": "return", "ret": "return", "↩": "return",
        "esc": "escape", "escape": "escape",
        "tab": "tab", "space": "space", "spacebar": "space",
        "backspace": "delete", "delete": "delete", "del": "delete", "⌫": "delete",
        "forwarddelete": "forwarddelete", "fwddelete": "forwarddelete",
        "left": "left", "leftarrow": "left", "arrowleft": "left", "←": "left",
        "right": "right", "rightarrow": "right", "arrowright": "right", "→": "right",
        "up": "up", "uparrow": "up", "arrowup": "up", "↑": "up",
        "down": "down", "downarrow": "down", "arrowdown": "down", "↓": "down",
        "pageup": "pageup", "pgup": "pageup", "pagedown": "pagedown", "pgdn": "pagedown",
        "home": "home", "end": "end"
    ]

    /// kVK_ codes (Carbon Events.h) for every key the DSL accepts.
    static let virtualKeyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51, "enter": 76, "escape": 53,
        "f5": 96, "f6": 97, "f7": 98, "f3": 99, "f8": 100, "f9": 101, "f11": 103, "f10": 109, "f12": 111, "home": 115, "pageup": 116,
        "forwarddelete": 117, "f4": 118, "end": 119, "f2": 120, "pagedown": 121, "f1": 122, "left": 123, "right": 124, "down": 125, "up": 126
    ]

    /// "cmd+shift+n", "Cmd-T", "⌘L", "shift + tab". Nil for an unknown key,
    /// two non-modifier keys, or a bare modifier.
    public static func parse(_ text: String) -> ActionKeyCombo? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed.count <= 40 else { return nil }
        // "⌘L" / "⌘⇧N": symbols glued to the key.
        for symbol in ["⌘", "⇧", "⌥", "⌃"] { trimmed = trimmed.replacingOccurrences(of: symbol, with: symbol + "+") }
        let separators = CharacterSet(charactersIn: "+ ")
        var parts = trimmed.components(separatedBy: separators).filter { !$0.isEmpty }
        // "cmd-t" (but "-" alone is a key, and "cmd+-" keeps it).
        if parts.count == 1, parts[0].count > 1, parts[0].contains("-") {
            parts = parts[0].split(separator: "-", omittingEmptySubsequences: true).map(String.init)
            if trimmed.hasSuffix("--") { parts.append("-") }
        }
        if trimmed.hasSuffix("++") || trimmed == "+" { return nil }
        var modifiers: Set<ActionKeyModifier> = []
        var keyName: String?
        for part in parts {
            if let modifier = modifierAliases[part] {
                modifiers.insert(modifier)
                continue
            }
            guard keyName == nil else { return nil }
            keyName = keyAliases[part] ?? part
        }
        guard let keyName, let virtualKeyCode = virtualKeyCodes[keyName] else { return nil }
        return ActionKeyCombo(modifiers: modifiers, key: keyName, virtualKeyCode: virtualKeyCode)
    }
}

public enum ActionStep: Equatable, Sendable {
    case openApp(name: String?, bundleIdentifier: String?)
    case openURL(URL)
    case search(query: String, engine: ActionSearchEngine)
    case click(elementID: Int)
    /// A click on the visible thing whose words (its label or accessibility title) are these.
    case clickText(String)
    /// A click at a pixel of SCREEN `screen`'s screenshot (the image the model was shown, top-left origin).
    case clickAt(screen: Int, x: Double, y: Double)
    /// `pressesReturn` = the model asked for Return after typing ("enter": true).
    case type(elementID: Int?, text: String, pressesReturn: Bool)
    case key(ActionKeyCombo)
    case scroll(elementID: Int?, direction: ActionScrollDirection, amount: Int)
    case selectCopy(elementID: Int?, text: String?)
    case wait(seconds: Double)
    case switchWindow(app: String?, title: String?)
    case highlight(targets: [ActionHighlightTarget], notes: [String])
    case summarize(text: String?, title: String?)
    case codeTask(project: String?, instructions: String)
    /// P8: read the whole article in the front browser (the text goes back to the model).
    case readArticle
    /// P8: show the notes panel beside the article.
    case notes(ArticleNotes)
    /// Flies the spark to an element and leaves it there: pointing, with nothing pressed.
    case point(elementID: Int)
    /// Draws a glowing box, ring or arrow on something for a few seconds (ClickyCore `ScreenHighlight`), nothing pressed:
    /// so people watching see what "this button" means.
    case outline(ScreenHighlightSpec)

    /// The DSL verb ("open_app").
    public var verb: String {
        switch self {
        case .openApp: return "open_app"
        case .openURL: return "open_url"
        case .search: return "search"
        case .click, .clickText, .clickAt: return "click"
        case .type: return "type"
        case .key: return "key"
        case .scroll: return "scroll"
        case .selectCopy: return "select_copy"
        case .wait: return "wait"
        case .switchWindow: return "switch_window"
        case .highlight: return "highlight"
        case .summarize: return "summarize"
        case .codeTask: return "code_task"
        case .readArticle: return "read_article"
        case .notes: return "notes"
        case .point: return "point"
        case .outline: return "outline"
        }
    }

    /// Element ids of the current screen the step depends on.
    public var referencedElementIDs: [Int] {
        switch self {
        case .click(let elementID), .point(let elementID): return [elementID]
        case .outline(let spec):
            if case .element(let elementID) = spec.target { return [elementID] }
            return []
        case .type(let elementID, _, _), .scroll(let elementID, _, _), .selectCopy(let elementID, _): return elementID.map { [$0] } ?? []
        case .highlight(let targets, _):
            return targets.compactMap { target in
                if case .element(let elementID) = target { return elementID }
                return nil
            }
        default: return []
        }
    }

    /// After this step the screen (and so every element id) is likely different.
    public var changesScreen: Bool {
        switch self {
        case .openApp, .openURL, .search, .click, .clickText, .clickAt, .key, .switchWindow, .codeTask: return true
        case .type(_, _, let pressesReturn): return pressesReturn
        case .scroll: return true
        case .selectCopy, .wait, .highlight, .summarize, .readArticle, .notes, .point, .outline: return false
        }
    }

    /// Text-entry roles: clicking one only focuses it, so the ids that follow stay valid (a live
    /// "click the search box, type …, press enter" skipped the typing as stale).
    public static let focusOnlyClickRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"]

    /// `changesScreen`, except a click that only focuses a text field.
    public func changesScreen(targetRole: String?) -> Bool {
        if isClick, let targetRole, Self.focusOnlyClickRoles.contains(targetRole) { return false }
        return changesScreen
    }

    /// Any click: by element number, by its words or by its position on the screenshot.
    public var isClick: Bool {
        switch self {
        case .click, .clickText, .clickAt: return true
        default: return false
        }
    }

    /// The same step without its Return (a type step's "enter" dropped; other steps unchanged).
    public var withoutReturn: ActionStep {
        if case .type(let elementID, let text, true) = self { return .type(elementID: elementID, text: text, pressesReturn: false) }
        return self
    }

    /// A type step with "enter":true, or a key step that is Return / Enter.
    public var pressesReturn: Bool {
        switch self {
        case .type(_, _, let pressesReturn): return pressesReturn
        case .key(let combo): return combo.isReturnKey
        default: return false
        }
    }

    /// Steps that read or mark the screen only (they never send an event to an app).
    public var isReadOnly: Bool {
        switch self {
        case .highlight, .summarize, .selectCopy, .wait, .readArticle, .notes, .point: return true
        default: return false
        }
    }

    /// One short line for the notch / dashboard / the model's results ("type “hello wor…” into #4").
    public var shortDescription: String {
        func quoted(_ text: String, limit: Int = 28) -> String {
            let flattened = text.replacingOccurrences(of: "\n", with: " ")
            return "\u{201C}" + (flattened.count > limit ? String(flattened.prefix(limit - 1)) + "…" : flattened) + "\u{201D}"
        }
        switch self {
        case .openApp(let name, let bundleIdentifier): return "open \(name ?? bundleIdentifier ?? "app")"
        case .openURL(let url): return "open \(url.host ?? url.absoluteString)"
        case .search(let query, let engine): return "search \(engine.rawValue) for \(quoted(query))"
        case .click(let elementID): return "click #\(elementID)"
        case .clickText(let text): return "click \(quoted(text, limit: 40))"
        case .clickAt(let screen, let x, let y): return "click at (\(Int(x.rounded())), \(Int(y.rounded())))" + (screen == 1 ? "" : " on screen \(screen)")
        case .type(let elementID, let text, let pressesReturn):
            return "type \(quoted(text))" + (elementID.map { " into #\($0)" } ?? "") + (pressesReturn ? " + return" : "")
        case .key(let combo): return "press \(combo.displayText)"
        case .scroll(let elementID, let direction, let amount): return "scroll \(direction.rawValue) \(amount)" + (elementID.map { " in #\($0)" } ?? "")
        case .selectCopy(let elementID, let text): return "copy " + (text.map { quoted($0) } ?? elementID.map { "#\($0)" } ?? "selection")
        case .wait(let seconds): return "wait \(seconds.formatted(.number.precision(.fractionLength(0...1)))) s"
        case .switchWindow(let app, let title): return "switch to \(title.map { quoted($0) } ?? app ?? "window")"
        case .highlight(let targets, _): return "highlight \(targets.count) thing\(targets.count == 1 ? "" : "s")"
        case .summarize(let text, _): return text == nil ? "read the page for a summary" : "show the summary"
        case .codeTask(let project, _): return "code task" + (project.map { " in \($0)" } ?? "")
        case .readArticle: return "read the article"
        case .notes(let notes): return "show \(notes.items.count) note\(notes.items.count == 1 ? "" : "s")"
        case .point(let elementID): return "point at #\(elementID)"
        case .outline(let spec): return "outline \(spec.target.shortDescription)" + (spec.label.map { " (\(quoted($0, limit: 24)))" } ?? "")
        }
    }
}

/// A step the parser couldn't use, and why (told to the model in the results).
public struct ActionStepRejection: Equatable, Sendable {
    /// 1-based position in the block.
    public var position: Int
    public var verb: String?
    public var reason: String

    public init(position: Int, verb: String?, reason: String) {
        self.position = position
        self.verb = verb
        self.reason = reason
    }
}

public struct ActionPlan: Equatable, Sendable {
    public var goal: String
    public var steps: [ActionStep]
    /// "done": true — these are the last steps; no observe turn after them.
    public var isDone: Bool
    public var rejectedSteps: [ActionStepRejection]

    public init(goal: String, steps: [ActionStep], isDone: Bool, rejectedSteps: [ActionStepRejection] = []) {
        self.goal = goal
        self.steps = steps
        self.isDone = isDone
        self.rejectedSteps = rejectedSteps
    }
}

public enum ActionPlanParseError: Error, Equatable, Sendable {
    case empty
    case tooLong(characterCount: Int)
    case notJSON
    case noStepsArray
    case tooManySteps(count: Int)
    /// Steps were given but none was usable (and the block isn't a bare "done").
    case noUsableSteps([ActionStepRejection])

    /// One line for the log / the model.
    public var explanation: String {
        switch self {
        case .empty: return "the actions block was empty"
        case .tooLong(let characterCount): return "the actions block was \(characterCount) characters (limit \(ActionDSL.maximumBodyLength))"
        case .notJSON: return "the actions block wasn't one JSON object"
        case .noStepsArray: return "the actions block had no \"steps\" array"
        case .tooManySteps(let count): return "the actions block had \(count) steps (limit \(ActionDSL.maximumStepsPerBlock))"
        case .noUsableSteps(let rejections): return "no usable steps: " + rejections.map { "step \($0.position): \($0.reason)" }.joined(separator: "; ")
        }
    }
}

public enum ActionDSL {
    public static let blockName = "actions"
    public static let maximumBodyLength = 16_000
    public static let maximumStepsPerBlock = 12
    public static let maximumTypedTextLength = 2_000
    public static let maximumSummaryLength = 6_000
    public static let maximumWaitSeconds: Double = 5
    public static let maximumScrollAmount = 10
    public static let maximumHighlightTargets = 9
    public static let maximumURLLength = 2_048
    public static let maximumNameLength = 120
    public static let maximumNoteLength = 60
    /// A highlight target sentence copied from the article.
    public static let maximumHighlightTextLength = 400

    public static func parse(_ blockBody: String) -> Result<ActionPlan, ActionPlanParseError> {
        var body = blockBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return .failure(.empty) }
        guard body.count <= maximumBodyLength else { return .failure(.tooLong(characterCount: body.count)) }
        // Tolerate a ```json fence around the object.
        if body.hasPrefix("```") {
            body = body.components(separatedBy: "\n").dropFirst().joined(separator: "\n")
            if body.hasSuffix("```") { body = String(body.dropLast(3)) }
            body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = body.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failure(.notJSON) }
        let goal = (object["goal"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isDone = (object["done"] as? Bool) ?? false
        guard let rawSteps = object["steps"] as? [Any] else {
            // {"done": true} alone: the task is finished.
            if isDone { return .success(ActionPlan(goal: String(goal.prefix(200)), steps: [], isDone: true)) }
            return .failure(.noStepsArray)
        }
        guard rawSteps.count <= maximumStepsPerBlock else { return .failure(.tooManySteps(count: rawSteps.count)) }
        var steps: [ActionStep] = []
        var rejections: [ActionStepRejection] = []
        for (offset, rawStep) in rawSteps.enumerated() {
            let position = offset + 1
            guard let stepObject = rawStep as? [String: Any] else {
                rejections.append(ActionStepRejection(position: position, verb: nil, reason: "not an object"))
                continue
            }
            switch parseStep(stepObject) {
            case .success(let step): steps.append(step)
            case .failure(let rejection):
                rejections.append(ActionStepRejection(position: position, verb: rejection.verb, reason: rejection.reason))
            }
        }
        if steps.isEmpty && !isDone {
            return .failure(rawSteps.isEmpty ? .noUsableSteps([]) : .noUsableSteps(rejections))
        }
        return .success(ActionPlan(goal: String(goal.prefix(200)), steps: steps, isDone: isDone, rejectedSteps: rejections))
    }

    struct StepRejection: Error {
        var verb: String?
        var reason: String
    }

    static func parseStep(_ object: [String: Any]) -> Result<ActionStep, StepRejection> {
        guard let rawVerb = (object["do"] as? String) ?? (object["action"] as? String) else {
            return .failure(StepRejection(verb: nil, reason: "no \"do\""))
        }
        let verb = rawVerb.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "-", with: "_")
        func reject(_ reason: String) -> Result<ActionStep, StepRejection> { .failure(StepRejection(verb: verb, reason: reason)) }
        func string(_ key: String, limit: Int = maximumNameLength) -> String? {
            guard let value = object[key] as? String else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= limit else { return nil }
            return trimmed
        }

        switch verb {
        case "open_app":
            let name = string("name") ?? string("app")
            let bundleIdentifier = string("bundle") ?? string("bundle_id")
            guard name != nil || bundleIdentifier != nil else { return reject("open_app needs a name or bundle") }
            return .success(.openApp(name: name, bundleIdentifier: bundleIdentifier))

        case "open_url":
            guard let rawURL = string("url", limit: maximumURLLength) else { return reject("open_url needs a url") }
            guard let url = webURL(from: rawURL) else { return reject("only http and https links can be opened") }
            return .success(.openURL(url))

        case "search", "google":
            guard let query = string("query", limit: 500) ?? string("text", limit: 500) else { return reject("search needs a query") }
            let engineName = (string("engine") ?? (verb == "google" ? "google" : "google")).lowercased()
            guard let engine = ActionSearchEngine(rawValue: engineName) else { return reject("engine must be google or youtube") }
            return .success(.search(query: query, engine: engine))

        case "click", "press_button", "click_text", "click_at", "tap":
            if let elementID = elementIdentifier(object["id"]) { return .success(.click(elementID: elementID)) }
            // A pixel on the screenshot: {"x": 812, "y": 440, "screen": 1}.
            if let x = number(object["x"]), let y = number(object["y"]) {
                guard x >= 0, y >= 0, x < 20_000, y < 20_000 else { return reject("click x and y must be pixels on the screenshot") }
                let screen = integer(object["screen"]) ?? 1
                guard screen >= 1, screen <= 16 else { return reject("bad screen number") }
                return .success(.clickAt(screen: screen, x: x, y: y))
            }
            // The words on the button: {"text": "Add to cart"} (or a non-number id, as the model sometimes writes it).
            if let label = string("text", limit: 200) ?? string("label", limit: 200) ?? string("name", limit: 200) ?? string("id", limit: 200) {
                let unquoted = label.trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D}"))
                guard !unquoted.isEmpty else { return reject("click needs an id, the button's words or x and y") }
                return .success(.clickText(unquoted))
            }
            return reject("click needs an id, the button's words (\"text\") or its position (\"x\", \"y\")")

        case "point", "point_at":
            guard let elementID = elementIdentifier(object["id"]) else { return reject("point needs the element's number from the list") }
            return .success(.point(elementID: elementID))

        case "outline", "show", "box", "glow", "spotlight", "mark_box":
            // {"do":"outline","id":12,"label":"Share","seconds":4} · {"text":"Equals"} · {"x":120,"y":40,"screen":2} (screenshot pixels).
            var arguments = object
            arguments.removeValue(forKey: "do")
            arguments.removeValue(forKey: "action")
            if let elementID = elementIdentifier(object["id"]) { arguments["id"] = elementID }
            switch ScreenHighlightRequest.parse(arguments) {
            case .success(let spec): return .success(.outline(spec))
            case .failure(let error): return reject("outline: " + error.message)
            }

        case "type":
            guard let text = object["text"] as? String, !text.isEmpty else { return reject("type needs text") }
            guard text.count <= maximumTypedTextLength else { return reject("text over \(maximumTypedTextLength) characters") }
            let elementID: Int?
            if object["id"] == nil || object["id"] is NSNull {
                elementID = nil
            } else {
                guard let parsedID = elementIdentifier(object["id"]) else { return reject("bad element id") }
                elementID = parsedID
            }
            let pressesReturn = (object["enter"] as? Bool) ?? (object["submit"] as? Bool) ?? (object["press_return"] as? Bool) ?? false
            return .success(.type(elementID: elementID, text: text, pressesReturn: pressesReturn))

        case "key", "keys", "press":
            guard let comboText = string("combo") ?? string("key") ?? string("keys"),
                  let combo = ActionKeyCombo.parse(comboText) else { return reject("unknown key combo") }
            return .success(.key(combo))

        case "scroll":
            let directionName = (string("direction") ?? "down").lowercased()
            guard let direction = ActionScrollDirection(rawValue: directionName) else { return reject("direction must be up, down, left or right") }
            let amount = max(1, min(maximumScrollAmount, integer(object["amount"]) ?? 3))
            let elementID = object["id"].flatMap(elementIdentifier)
            return .success(.scroll(elementID: elementID, direction: direction, amount: amount))

        case "select_copy", "copy", "select":
            let elementID = object["id"].flatMap(elementIdentifier)
            let text = string("text", limit: maximumTypedTextLength)
            guard elementID != nil || text != nil else { return reject("select_copy needs an id or text") }
            return .success(.selectCopy(elementID: elementID, text: text))

        case "wait":
            guard let seconds = number(object["seconds"]) ?? number(object["s"]), seconds > 0 else { return reject("wait needs seconds > 0") }
            return .success(.wait(seconds: min(seconds, maximumWaitSeconds)))

        case "switch_window", "switch":
            let app = string("app") ?? string("name")
            let title = string("title", limit: 200)
            guard app != nil || title != nil else { return reject("switch_window needs an app or title") }
            return .success(.switchWindow(app: app, title: title))

        case "highlight":
            let rawTargets: [Any]
            if let array = object["targets"] as? [Any] { rawTargets = array } else if let single = object["target"] ?? object["id"] { rawTargets = [single] } else { rawTargets = [] }
            let targets = rawTargets.compactMap(highlightTarget)
            guard !targets.isEmpty else { return reject("highlight needs targets") }
            guard targets.count <= maximumHighlightTargets else { return reject("at most \(maximumHighlightTargets) highlight targets") }
            let rawNotes: [Any] = (object["notes"] as? [Any]) ?? ((object["note"] as? String).map { [$0] } ?? [])
            let notes = rawNotes.compactMap { $0 as? String }.map(cleanNote)
            return .success(.highlight(targets: targets, notes: notes))

        case "summarize", "summary":
            let title = string("title", limit: 100)
            if let rawText = object["text"] as? String {
                let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard text.count <= maximumSummaryLength else { return reject("summary over \(maximumSummaryLength) characters") }
                return .success(.summarize(text: text.isEmpty ? nil : text, title: title))
            }
            return .success(.summarize(text: nil, title: title))

        case "read_article", "readarticle", "read_page", "read":
            return .success(.readArticle)

        case "notes", "make_notes", "show_notes", "note":
            return parseNotes(object).map { .success(.notes($0)) } ?? reject("notes needs a summary or items [{note, quote}]")

        case "code_task", "codetask", "code":
            guard let instructions = string("instructions", limit: 4_000) ?? string("task", limit: 4_000) else { return reject("code_task needs instructions") }
            return .success(.codeTask(project: string("project") ?? string("repo"), instructions: instructions))

        default:
            return reject("unknown step \"\(verb.prefix(30))\"")
        }
    }

    /// 12, "12", "#12" → 12 (ids start at 1).
    public static func elementIdentifier(_ value: Any?) -> Int? {
        if let number = value as? NSNumber, !isBoolean(number) {
            let doubleValue = number.doubleValue
            guard doubleValue == doubleValue.rounded(), doubleValue >= 1, doubleValue < 100_000 else { return nil }
            return Int(doubleValue)
        }
        guard var text = (value as? String)?.trimmingCharacters(in: .whitespaces) else { return nil }
        if text.hasPrefix("#") { text.removeFirst() }
        guard let parsed = Int(text), parsed >= 1, parsed < 100_000 else { return nil }
        return parsed
    }

    static func highlightTarget(_ value: Any) -> ActionHighlightTarget? {
        if let elementID = elementIdentifier(value) {
            if value is String, let text = value as? String, !text.hasPrefix("#"), Int(text) == nil { return .text(text) }
            return .element(elementID)
        }
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        // Quotes around exact text are optional.
        let unquoted = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D}"))
        guard !unquoted.isEmpty, unquoted.count <= maximumHighlightTextLength else { return nil }
        return .text(unquoted)
    }

    /// {title?, summary, items: [{note, quote}] | ["note", …]} → notes (≤ 10, notes ≤ 15 words).
    static func parseNotes(_ object: [String: Any]) -> ArticleNotes? {
        func trimmed(_ value: Any?, limit: Int) -> String? {
            guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
        }
        let title = trimmed(object["title"], limit: 160) ?? ""
        let summary = trimmed(object["summary"] ?? object["text"], limit: ArticleNotes.maximumSummaryLength) ?? ""
        let rawItems = (object["items"] as? [Any]) ?? (object["notes"] as? [Any]) ?? []
        var items: [ArticleNoteItem] = []
        for rawItem in rawItems.prefix(ArticleNotes.maximumItemCount) {
            if let itemObject = rawItem as? [String: Any] {
                guard let note = trimmed(itemObject["note"] ?? itemObject["text"], limit: 200) else { continue }
                let quote = trimmed(itemObject["quote"] ?? itemObject["sentence"], limit: ArticleNotes.maximumQuoteLength) ?? ""
                items.append(ArticleNoteItem(note: ArticleNotes.clippedNote(note), quote: quote.trimmingCharacters(in: CharacterSet(charactersIn: "\"\u{201C}\u{201D}"))))
            } else if let note = trimmed(rawItem, limit: 200) {
                items.append(ArticleNoteItem(note: ArticleNotes.clippedNote(note), quote: ""))
            }
        }
        guard !summary.isEmpty || !items.isEmpty else { return nil }
        return ArticleNotes(title: title, url: nil, summary: summary, items: items)
    }

    static func cleanNote(_ note: String) -> String {
        // "]" and "|" would break the MARK tag the note travels in.
        let cleaned = note.replacingOccurrences(of: "]", with: ")").replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "|", with: "/").replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.count > maximumNoteLength ? String(cleaned.prefix(maximumNoteLength - 1)) + "…" : cleaned
    }

    static func integer(_ value: Any?) -> Int? {
        number(value).map { Int($0.rounded()) }
    }

    /// JSON true/false (an NSNumber 1 also casts to Bool in Swift, so ask CF).
    static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber, !isBoolean(number) { return number.doubleValue }
        if let text = value as? String { return Double(text.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    /// "example.com/x" → https://example.com/x; anything but http(s) → nil.
    public static func webURL(from rawURL: String) -> URL? {
        var text = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        let lowercased = text.lowercased()
        if !lowercased.hasPrefix("http://") && !lowercased.hasPrefix("https://") {
            // A bare domain gets https; any other scheme (file:, javascript:, x-apple…) is refused.
            if lowercased.range(of: #"^[a-z][a-z0-9+.-]*:"#, options: .regularExpression) != nil && !lowercased.hasPrefix("localhost:") { return nil }
            guard lowercased.range(of: #"^[a-z0-9-]+(\.[a-z0-9-]+)+(:\d+)?(/.*)?$"#, options: .regularExpression) != nil else { return nil }
            text = "https://" + text
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}
