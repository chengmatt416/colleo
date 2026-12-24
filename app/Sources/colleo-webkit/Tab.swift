import AppKit
import WebKit

struct Failure: Error { var why: String }

let world = WKContentWorld.world(name: "colleo")

/// One page of one helper. Asleep, only its address, history and scroll
/// position are kept, and its web process is gone.
@MainActor
final class Tab: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    static let size = NSSize(width: 1280, height: 900)
    let id: String
    let session: String
    private unowned let browser: Browser
    private(set) var web: WKWebView!
    private(set) var window: NSWindow!
    private var address: NSTextField?
    private var kept: (state: Any?, url: URL?, title: String)?
    /// Embedded pages of another address, in the order they reported.
    private(set) var frames: [WKFrameInfo] = []
    private(set) var loads = 0
    private(set) var failed: String?
    /// What the page did that a helper should know (a question, a download).
    var notes: [String] = []

    init(id: String, session: String, browser: Browser, configuration: WKWebViewConfiguration? = nil) {
        (self.id, self.session, self.browser) = (id, session, browser)
        super.init()
        make(configuration)
    }

    var asleep: Bool { kept != nil }
    var url: String { (kept?.url ?? web?.url)?.absoluteString ?? "about:blank" }
    var title: String { kept?.title ?? web?.title ?? "" }

    private func make(_ given: WKWebViewConfiguration?) {
        let c = given ?? WKWebViewConfiguration()
        if given == nil {
            c.websiteDataStore = browser.store
            c.preferences.inactiveSchedulingPolicy = .suspend  // out of its window it does not run
            c.preferences.isElementFullscreenEnabled = false
            c.mediaTypesRequiringUserActionForPlayback = .all
            c.applicationNameForUserAgent = "Version/\(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).0 Safari/605.1.15 Colleo"
        }
        // A new window shares its opener's configuration object, scripts included.
        let own = WKUserContentController()
        own.addUserScript(WKUserScript(source: pageScript + "\nwebkit.messageHandlers.colleo.postMessage(0)",
                                       injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        own.add(Weak(self), contentWorld: world, name: "colleo")
        c.userContentController = own
        web = WKWebView(frame: NSRect(origin: .zero, size: Self.size), configuration: c)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = browser.how != .hidden
        if window == nil { makeWindow() }
        attach()
    }

    // MARK: Being on screen, quiet, or asleep

    private func makeWindow() {
        if browser.how == .hidden {
            // Outside every screen: the page believes it is shown, the user sees nothing.
            window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: Self.size), styleMask: .borderless, backing: .buffered, defer: false)
            window.ignoresMouseEvents = true
            window.isExcludedFromWindowsMenu = true
            window.collectionBehavior = [.stationary, .ignoresCycle, .canJoinAllSpaces]
        } else {
            window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.center()
            window.delegate = browser
            window.tabbingMode = .preferred
        }
        window.isReleasedWhenClosed = false
    }

    private func attach() {
        guard web.window == nil else { return }
        if browser.how == .hidden {
            window.contentView = web
            window.orderBack(nil)
        } else {
            window.contentView = chrome()
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Nobody uses it for the moment: out of its window, where WebKit stops the page's work.
    func quiet() {
        guard !asleep, browser.how == .hidden, web.window != nil else { return }
        window.contentView = NSView()
        window.orderOut(nil)
    }

    func sleep() async {
        guard !asleep, browser.how == .hidden else { return }
        // What was typed and not sent stays.
        let typed = "return [...document.querySelectorAll('input,textarea')].some((e) => !/^(hidden|submit|button|checkbox|radio|image|reset)$/.test(e.type) && e.value && e.value !== e.defaultValue)"
        guard (try? await call(typed)) as? Bool == false else { return quiet() }
        kept = (web.interactionState, web.url, web.title ?? "")
        end(web)
        web = nil
        frames = []
        window.contentView = NSView()
        window.orderOut(nil)
    }

    func wake() async throws {
        if let k = kept {
            kept = nil
            make(nil)
            let before = loads
            if let s = k.state { web.interactionState = s } else if let u = k.url { web.load(URLRequest(url: u)) }
            if k.url != nil { try await loaded(after: before) }
        }
        attach()
    }

    private func end(_ w: WKWebView) {
        w.stopLoading()
        w.configuration.userContentController.removeAllUserScripts()
        w.configuration.userContentController.removeAllScriptMessageHandlers()
        w.navigationDelegate = nil
        w.uiDelegate = nil
        w.removeFromSuperview()
    }

    func close() {
        if let web { end(web) }
        window.delegate = nil
        window.close()
    }

    // MARK: Loading

    func open(_ url: URL) async throws {
        let before = loads
        (failed, frames) = (nil, [])
        web.load(URLRequest(url: url))
        try await loaded(after: before)
    }

    /// The new page is there, or slow parts of it no longer matter.
    func loaded(after before: Int) async throws {
        let start = Date()
        while loads == before || web.isLoading {
            if let why = failed { failed = nil; throw Failure(why: "The page did not open: \(why)") }
            let s = Date().timeIntervalSince(start)
            if s > (loads == before ? 25 : 8) {
                if loads == before { throw Failure(why: "The page did not answer in time.") }
                break
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        // A page without scripts is as full as it gets; the others may still build themselves.
        if (try? await call("return document.scripts.length")) as? Int == 0 { return }
        for _ in 0..<15 {
            try await Task.sleep(for: .milliseconds(120))
            if let n = try? await call("return document.body ? document.body.innerText.trim().length + document.body.querySelectorAll('input,button,iframe,img').length : 0") as? Int, n > 20 { break }
        }
    }

    /// After a click or a key: a page it opened is waited for.
    func settle(after before: Int) async throws {
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(60))
            if web.isLoading || loads != before { return try await loaded(after: before) }
        }
    }

    // MARK: Talking to the page

    func call(_ body: String, _ arguments: [String: Any] = [:], in frame: WKFrameInfo? = nil) async throws -> Any? {
        do {
            return try await web.callAsyncJavaScript(body, arguments: arguments, in: frame, contentWorld: world)
        } catch let e as NSError {
            let why = (e.userInfo["WKJavaScriptExceptionMessage"] as? String ?? "the page did not answer").replacingOccurrences(of: "Error: ", with: "")
            throw Failure(why: why)
        }
    }

    /// The page and what is embedded in it, with the prefix of its numbers.
    func parts() async -> [(prefix: String, frame: WKFrameInfo?)] {
        var out: [(String, WKFrameInfo?)] = [("", nil)]
        for (i, f) in frames.enumerated() {
            if let s = try? await call("return colleo.size()", in: f) as? [Int], s.count == 2, s[0] > 40, s[1] > 24 { out.append(("f\(i + 1)", f)) }
        }
        return out
    }

    func look() async throws -> [String] {
        var out: [String] = []
        for p in await parts() {
            do { out += try await call("return colleo.look(p)", ["p": p.prefix], in: p.frame) as? [String] ?? [] } catch { if p.frame == nil { throw error } }
        }
        return out
    }

    func text() async throws -> String {
        var out: [String] = []
        for p in await parts() { if let t = try? await call("return colleo.text()", in: p.frame) as? String, !t.isEmpty { out.append(t) } }
        return out.joined(separator: "\n")
    }

    /// "@f2e14" is element 14 of the second embedded page.
    func element(_ ref: String) throws -> (Int, WKFrameInfo?) {
        guard let m = ref.wholeMatch(of: #/@?(?:f(\d+))?e(\d+)/#), let n = Int(m.2) else { throw Failure(why: "that is not an element number") }
        guard let f = m.1.flatMap({ Int($0) }) else { return (n, nil) }
        guard frames.indices.contains(f - 1) else { throw Failure(why: "that element is gone. Look again") }
        return (n, frames[f - 1])
    }

    func picture(quality: Double) async throws -> Data {
        let c = WKSnapshotConfiguration()
        c.snapshotWidth = NSNumber(value: 1280 / Double(window.backingScaleFactor))
        guard let image = try? await web.takeSnapshot(configuration: c), let t = image.tiffRepresentation,
              let jpeg = NSBitmapImageRep(data: t)?.representation(using: .jpeg, properties: [.compressionFactor: quality])
        else { throw Failure(why: "no picture of this page") }
        return jpeg
    }

    func userContentController(_: WKUserContentController, didReceive m: WKScriptMessage) {
        if !m.frameInfo.isMainFrame { frames.append(m.frameInfo) }
    }

    // MARK: What the page wants

    func webView(_: WKWebView, didCommit _: WKNavigation!) {
        loads += 1
        frames = []
        failed = nil
        browser.visited(web?.url)
    }
    func webView(_ w: WKWebView, didFinish _: WKNavigation!) {
        window.title = w.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Colleo Browser"
        address?.stringValue = w.url?.absoluteString ?? ""
    }
    func webView(_: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError e: Error) {
        // -999: replaced by another address; 102: it became a download.
        let code = (e as NSError).code
        if code != -999, code != 102 { failed = e.localizedDescription }
    }
    func webViewWebContentProcessDidTerminate(_: WKWebView) { failed = "the page crashed" }

    func webView(_: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        let scheme = a.request.url?.scheme?.lowercased() ?? ""
        if ["http", "https", "about", "blob", "data"].contains(scheme) { return a.shouldPerformDownload ? .cancel : .allow }
        notes.append("The page tried to open another app (\(scheme)). That was not done.")
        return .cancel
    }
    func webView(_: WKWebView, decidePolicyFor r: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if r.canShowMIMEType { return .allow }
        notes.append("That address is a file to download (\(r.response.suggestedFilename ?? "unknown")). Files are not downloaded here.")
        if r.isForMainFrame { failed = "it is a file to download, and files are not downloaded here" }
        return .cancel
    }

    func webView(_: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures _: WKWindowFeatures) -> WKWebView? {
        browser.newTab(for: session, configuration: c)?.web
    }
    func webViewDidClose(_: WKWebView) { browser.close(self) }

    private func ask(_ text: String, cancel: Bool) -> Bool {
        guard browser.how != .hidden else { return !cancel }
        let a = NSAlert()
        a.messageText = web.url?.host ?? ""
        a.informativeText = text
        a.addButton(withTitle: NSLocalizedString("OK", bundle: Bundle(for: NSAlert.self), comment: ""))
        if cancel { a.addButton(withTitle: NSLocalizedString("Cancel", bundle: Bundle(for: NSAlert.self), comment: "")) }
        return a.runModal() == .alertFirstButtonReturn
    }
    func webView(_: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame _: WKFrameInfo) async {
        notes.append("The page said: \(m.prefix(300))")
        _ = ask(m, cancel: false)
    }
    func webView(_: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame _: WKFrameInfo) async -> Bool {
        let yes = ask(m, cancel: true)
        notes.append("The page asked: \(m.prefix(300)) It was answered with \(yes ? "OK" : "Cancel, because nobody could be asked here").")
        return yes
    }
    func webView(_: WKWebView, runJavaScriptTextInputPanelWithPrompt m: String, defaultText _: String?, initiatedByFrame _: WKFrameInfo) async -> String? {
        notes.append("The page asked for a text: \(m.prefix(300)) It got no answer.")
        return nil
    }
    func webView(_: WKWebView, runOpenPanelWith p: WKOpenPanelParameters, initiatedByFrame _: WKFrameInfo) async -> [URL]? {
        guard browser.how != .hidden else { return nil }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = p.allowsMultipleSelection
        panel.canChooseDirectories = p.allowsDirectories
        return panel.runModal() == .OK ? panel.urls : nil
    }
    func webView(_: WKWebView, decideMediaCapturePermissionsFor _: WKSecurityOrigin, initiatedBy _: WKFrameInfo, type _: WKMediaCaptureType) async -> WKPermissionDecision { .deny }

    // MARK: The window a person uses

    private func chrome() -> NSView {
        let field = NSTextField(string: web.url?.absoluteString ?? "")
        field.placeholderString = "https://"
        field.target = self
        field.action = #selector(go)
        field.bezelStyle = .roundedBezel
        address = field
        func button(_ symbol: String, _ action: Selector) -> NSButton {
            let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: symbol) ?? NSImage(), target: web, action: action)
            b.bezelStyle = .texturedRounded
            return b
        }
        let bar = NSStackView(views: [button("chevron.left", #selector(WKWebView.goBack(_:))), button("chevron.right", #selector(WKWebView.goForward(_:))),
                                      button("arrow.clockwise", #selector(WKWebView.reload(_:))), field])
        bar.edgeInsets = NSEdgeInsets(top: 7, left: 10, bottom: 7, right: 10)
        let all = NSStackView(views: [bar, web])
        all.orientation = .vertical
        all.spacing = 0
        web.translatesAutoresizingMaskIntoConstraints = false
        web.setContentHuggingPriority(.defaultLow, for: .vertical)
        bar.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true
        web.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true
        return all
    }

    @objc private func go() {
        let t = (address?.stringValue ?? "").trimmingCharacters(in: .whitespaces)
        guard let u = URL(string: t.contains("://") ? t : "https://" + t), ["http", "https"].contains(u.scheme?.lowercased()) else { return }
        web.load(URLRequest(url: u))
    }

    /// The content controller holds its handler for good; the tab must be able to end.
    private final class Weak: NSObject, WKScriptMessageHandler {
        weak var tab: Tab?
        init(_ t: Tab) { tab = t }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { tab?.userContentController(c, didReceive: m) }
    }
}
