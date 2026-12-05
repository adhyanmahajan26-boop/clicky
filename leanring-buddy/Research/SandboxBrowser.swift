//
//  SandboxBrowser.swift
//  leanring-buddy
//
//  Vello's own sandboxed browser (ClickyCore `SandboxBrowsing`): a web view with a private, throwaway store (none of the owner's
//  sign-ins or cookies, nothing kept after) in a window nobody sees, so it never touches the owner's screen, mouse or keys.
//
//  - `readPage` reads a page a plain fetch can't (built by JavaScript, or turning away bare requests): Researcher's fallback, and
//    the `claudia_read_page` tool.
//  - `runJob` does a small web job a bot handed out on a hidden screen, step by step through the page itself, with the same
//    helper brain as the screen jobs. Before this, browsers were refused on hidden screens, so web jobs fought the owner's mouse.
//

import AppKit
import ClickyCore
import WebKit

@MainActor
final class SandboxBrowser: NSObject, WKNavigationDelegate {
    struct Page {
        let title: String
        let text: String
        let url: String
    }

    private let window: NSWindow
    private let webView: WKWebView
    private var loading: CheckedContinuation<String?, Never>?

    private override init() {
        let configuration = WKWebViewConfiguration()
        // Private and throwaway: no cookies, sign-ins or storage from the owner's browsers, and nothing kept after.
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let frame = NSRect(x: 0, y: 0, width: 1280, height: 900)
        webView = WKWebView(frame: frame, configuration: configuration)
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        // Far off every screen, never key, never in the window list: pages still load and run their scripts.
        window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: frame.width, height: frame.height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        window.contentView = webView
        super.init()
        webView.navigationDelegate = self
        window.orderBack(nil)
    }

    private func close() {
        webView.stopLoading()
        webView.navigationDelegate = nil
        window.orderOut(nil)
        window.contentView = nil
        if let loading { self.loading = nil; loading.resume(returning: "closed") }
    }

    // MARK: Loading

    /// Loads `url` and waits for it (at most `SandboxBrowsing.loadTimeoutSeconds`) and then for the page to settle. Nil when it loaded,
    /// else why not.
    private func load(_ url: URL) async -> String? {
        guard SandboxBrowsing.mayOpen(url) else { return "Vello's browser only opens public web pages" }
        if let loading { self.loading = nil; loading.resume(returning: "replaced") }
        webView.load(URLRequest(url: url, timeoutInterval: SandboxBrowsing.loadTimeoutSeconds))
        return await waitForLoad()
    }

    private func waitForLoad() async -> String? {
        let timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(SandboxBrowsing.loadTimeoutSeconds * 1_000_000_000))
            // A page that never finishes (ads, streams) still has words by now.
            if let self, let loading = self.loading { self.loading = nil; loading.resume(returning: nil) }
        }
        let problem = await withCheckedContinuation { continuation in loading = continuation }
        timeout.cancel()
        try? await Task.sleep(nanoseconds: UInt64(SandboxBrowsing.settleSeconds * 1_000_000_000))
        return problem
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoad(nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishLoad(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishLoad(error.localizedDescription)
    }

    /// Only the open web, in this view: no downloads, no other apps' links, no local addresses.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" || scheme == "data" || scheme == "blob" { decisionHandler(.allow); return }
        decisionHandler(SandboxBrowsing.mayOpen(url) ? .allow : .cancel)
    }

    private func finishLoad(_ problem: String?) {
        guard let loading else { return }
        self.loading = nil
        // A page cancelled by a redirect of its own isn't a failure.
        loading.resume(returning: problem.flatMap { $0.localizedCaseInsensitiveContains("cancel") ? nil : $0 })
    }

    private func evaluate(_ script: String) async -> String? {
        try? await webView.evaluateJavaScript(script) as? String
    }

    private func pageNow() async -> Page {
        let json = await evaluate(SandboxBrowsing.pageTextScript) ?? "{}"
        let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        return Page(title: object["title"] as? String ?? webView.title ?? "", text: object["text"] as? String ?? "",
                    url: object["url"] as? String ?? webView.url?.absoluteString ?? "")
    }

    // MARK: Reading a page

    /// The words of one page, read the way a browser shows it. Nil with a reason when it couldn't be read.
    static func readPage(_ url: URL) async -> (page: Page?, problem: String?) {
        let browser = SandboxBrowser()
        defer { browser.close() }
        if let problem = await browser.load(url) { return (nil, "the page didn't load: \(problem)") }
        let page = await browser.pageNow()
        guard page.text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 40 else { return (page, "the page showed no words") }
        return (page, nil)
    }

    // MARK: A web job

    /// One web job, step by step, in a fresh sandbox. Returns whether it finished and the words for the bot that asked.
    static func runJob(_ job: String, onStep: @escaping @MainActor (String) -> Void = { _ in }) async -> (finished: Bool, report: String) {
        let browser = SandboxBrowser()
        defer { browser.close() }
        var history: [String] = []
        func stopped(_ why: String) -> (Bool, String) {
            (false, "I couldn't finish that in Vello's own browser: \(why). " + (history.isEmpty ? "Nothing was done." : "What happened: " + history.joined(separator: "; ") + "."))
        }
        // Start where the job says, or with a search for it.
        if let first = SandboxBrowsing.firstURL(in: job) ?? SandboxBrowsing.searchURL(for: job) {
            onStep("opening \(first.host ?? first.absoluteString)")
            if let problem = await browser.load(first) { history.append("\(first.host ?? "the page") didn't load (\(problem))") } else { history.append("opened \(first.absoluteString)") }
        }
        for _ in 0..<SandboxBrowsing.maximumSteps {
            let page = await browser.pageNow()
            let elements = SandboxBrowsing.elementLines(fromJSON: await browser.evaluate(SandboxBrowsing.elementsScript) ?? "[]")
            let prompt = SandboxBrowsing.prompt(job: job, history: history, url: page.url, title: page.title, pageText: page.text, elements: elements)
            guard let step = await nextStep(prompt: prompt) else { return stopped("Pointer Assistant's helper didn't give a step it could use") }
            switch step {
            case .done(let say):
                return (true, say + " (Read in Vello's own browser" + (page.url.isEmpty ? "" : " at \(page.url)") + ".)")
            case .cant(let say):
                return stopped(say)
            case .open(let url):
                onStep("opening \(url.host ?? url.absoluteString)")
                if let problem = await browser.load(url) { history.append("\(url.absoluteString) didn't load (\(problem))") } else { history.append("opened \(url.absoluteString)") }
            case .click(let id):
                let label = elementLabel(id, in: elements)
                if let refusal = SandboxBrowsing.refusal(clicking: label) { return stopped(refusal) }
                onStep("clicking \(label)")
                let said = await browser.evaluate(SandboxBrowsing.clickScript(id: id)) ?? "the click didn't run"
                history.append(said == "ok" ? "clicked \(label)" : said)
                _ = await browser.waitIfNavigating()
            case .type(let id, let text, let submit):
                let label = elementLabel(id, in: elements)
                onStep("writing \"\(text.prefix(40))\"")
                let said = await browser.evaluate(SandboxBrowsing.typeScript(id: id, text: text, submit: submit)) ?? "the typing didn't run"
                history.append(said == "ok" ? "wrote \"\(text)\" in \(label)" + (submit ? " and sent it" : "") : said)
                if submit { _ = await browser.waitIfNavigating() }
            case .scroll(let down):
                _ = await browser.evaluate(SandboxBrowsing.scrollScript(down: down))
                history.append("scrolled \(down ? "down" : "up")")
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
        }
        return stopped("it took more than \(SandboxBrowsing.maximumSteps) steps")
    }

    /// After a click or a sent form: if a new page started loading, wait for it; else give the page a moment.
    private func waitIfNavigating() async -> String? {
        try? await Task.sleep(nanoseconds: 600_000_000)
        guard webView.isLoading else {
            try? await Task.sleep(nanoseconds: 900_000_000)
            return nil
        }
        return await waitForLoad()
    }

    private static func elementLabel(_ id: Int, in lines: String) -> String {
        let prefix = "[\(id)] "
        guard let line = lines.split(separator: "\n").first(where: { $0.hasPrefix(prefix) }) else { return "element \(id)" }
        return String(line.dropFirst(prefix.count).prefix(80))
    }

    private static func nextStep(prompt: String) async -> SandboxBrowsing.Step? {
        let turn = Task { () -> String? in
            try? await CompanionWorkerRunner.makeWorkerClaudeCodeBridge().runTurn(
                systemPromptFileName: "sandbox-web-job-prompt.md", systemPrompt: SandboxBrowsing.systemPrompt,
                contentBlocks: [.text(prompt)]).text
        }
        let timeout = Task { try? await Task.sleep(nanoseconds: 60_000_000_000); turn.cancel() }
        defer { timeout.cancel() }
        return await turn.value.flatMap(SandboxBrowsing.parse)
    }
}
