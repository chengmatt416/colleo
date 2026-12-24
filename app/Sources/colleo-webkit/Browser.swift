import AppKit
import WebKit

enum How: String { case hidden, shown, signIn = "sign-in" }

/// Every helper's tabs. The commands and their answers are those of the
/// framework that drives Chromium, so src/colleo/browser/tool.py treats both alike.
@MainActor
final class Browser: NSObject, NSWindowDelegate {
    static let mostTabs = 24
    let how: How
    let store: WKWebsiteDataStore
    private var tabs: [Tab] = []
    private var current: [String: String] = [:]
    private var made = 0

    private let folder: URL
    /// Every address a page was at: only from there can its storage be read.
    private var origins: [String] = []

    init(how: How, store: WKWebsiteDataStore, folder: URL) {
        (self.how, self.store, self.folder) = (how, store, folder)
        if let d = try? Data(contentsOf: folder.appendingPathComponent("origins.json")) { origins = (try? JSONDecoder().decode([String].self, from: d)) ?? [] }
    }

    func visited(_ url: URL?) {
        guard let url, let s = url.scheme, ["http", "https"].contains(s), let h = url.host else { return }
        let o = "\(s)://\(h)" + (url.port.map { ":\($0)" } ?? "")
        guard origins.first != o else { return }
        origins = Array(([o] + origins.filter { $0 != o }).prefix(150))
        write(origins, "origins.json")
    }

    private func write(_ value: some Encodable, _ name: String) {
        let f = folder.appendingPathComponent(name)
        guard let d = try? JSONEncoder().encode(value) else { return }
        if !FileManager.default.fileExists(atPath: f.path) { FileManager.default.createFile(atPath: f.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        try? d.write(to: f)
    }

    func newTab(for session: String, configuration: WKWebViewConfiguration? = nil) -> Tab? {
        guard tabs.count < Self.mostTabs else { return nil }
        made += 1
        let t = Tab(id: "t\(made)", session: session, browser: self, configuration: configuration)
        tabs.append(t)
        current[session] = t.id
        return t
    }

    func close(_ t: Tab) {
        tabs.removeAll { $0 === t }
        if current[t.session] == t.id { current[t.session] = tabs.last { $0.session == t.session }?.id }
        t.close()
    }

    /// The user closed the last window: the browser ends, and helpers can start it again without one.
    func windowWillClose(_ n: Notification) {
        if let t = tabs.first(where: { $0.window === n.object as? NSWindow }) { DispatchQueue.main.async { self.close(t); if self.tabs.isEmpty { NSApp.terminate(nil) } } }
    }

    struct Answer { var text = ""; var data: [String: Any] = [:] }

    private func tab(_ session: String) async throws -> Tab {
        guard let t = tabs.first(where: { $0.session == session && $0.id == current[session] }) else { throw Failure(why: "No page is open yet. Begin with: open URL") }
        try await t.wake()
        return t
    }

    func run(_ session: String, _ argv: [String]) async throws -> Answer {
        guard let verb = argv.first else { throw Failure(why: "no command") }
        let rest = Array(argv.dropFirst())
        switch (verb, rest.first) {
        case ("open", let u?):
            guard let url = URL(string: u) else { throw Failure(why: "that is not an address") }
            let t: Tab
            if let old = try? await tab(session) { t = old } else if let new = newTab(for: session) { t = new } else { throw Failure(why: "Too many pages are open. Close one first.") }
            try await t.open(url)
            return Answer(text: try await page(t))
        case ("read", _):
            var urls: [URL] = [], most = 9000, i = 0
            while i < rest.count {
                if rest[i] == "--max-chars", i + 1 < rest.count { most = Int(rest[i + 1]) ?? most; i += 1 } else if let u = URL(string: rest[i]) { urls.append(u) }
                i += 1
            }
            if urls.isEmpty { return Answer(text: cut(try await tab(session).text(), most)) }
            return Answer(text: await read(urls, most: most, session: session))
        case ("snapshot", "find"):
            let t = try await tab(session), what = rest.dropFirst().joined(separator: " ")
            let hits = (try await t.look() + (try await t.text()).split(separator: "\n").map(String.init)).filter { $0.localizedCaseInsensitiveContains(what) }
            return Answer(text: hits.isEmpty ? "Not on this page." : hits.prefix(40).map { cut($0, 400) }.joined(separator: "\n"))
        case ("snapshot", _):
            let lines = try await tab(session).look()
            return Answer(text: lines.isEmpty ? "No controls on this page." : lines.map { "- " + $0 }.joined(separator: "\n"))
        case ("wait", let w?):
            let t = try await tab(session)
            if let ms = Int(w) { try await Task.sleep(for: .milliseconds(min(ms, 15_000))); return Answer(text: "✓") }
            let what = w.hasPrefix("--text=") ? String(w.dropFirst(7)) : w, end = Date().addingTimeInterval(15)
            while !(((try? await t.text()) ?? "").localizedCaseInsensitiveContains(what)) {
                if Date() > end { throw Failure(why: "That text did not appear within 15 seconds.") }
                try await Task.sleep(for: .milliseconds(200))
            }
            return Answer(text: "✓ It is there.")
        case ("scroll", let way?):
            let px = Int(rest.dropFirst().first ?? "") ?? 700
            let t = try await tab(session)
            let at = try await t.call("return colleo.scroll(by)", ["by": way == "up" ? -px : px]) as? String ?? ""
            try await Task.sleep(for: .milliseconds(150))  // more may load now
            return Answer(text: "✓ \(at)")
        case ("back", _), ("forward", _), ("reload", _):
            let t = try await tab(session), before = t.loads
            guard verb == "reload" || (verb == "back" ? t.web.canGoBack : t.web.canGoForward) else { throw Failure(why: "There is no page to go to.") }
            _ = verb == "back" ? t.web.goBack() : verb == "forward" ? t.web.goForward() : t.web.reload()
            try await t.settle(after: before)
            return Answer(text: try await page(t))
        case ("tab", "list"):
            let mine = tabs.filter { $0.session == session }
            let list = mine.map { ["tabId": $0.id, "title": $0.title, "url": $0.url, "active": $0.id == current[session], "openedBySession": true] as [String: Any] }
            return Answer(text: mine.isEmpty ? "No page is open." : mine.map { "\($0.id == current[session] ? "→" : " ") [\($0.id)] \($0.title) - \($0.url)" }.joined(separator: "\n"), data: ["tabs": list])
        case ("tab", "close"):
            close(try await tab(session))
            return Answer(text: "✓ Closed.")
        case ("tab", let id?):
            guard tabs.contains(where: { $0.session == session && $0.id == id }) else { throw Failure(why: "There is no tab \(id).") }
            current[session] = id
            return Answer(text: try await page(tab(session)))
        case ("press", let keys?):
            return try await act(session) { try await $0.call("colleo.press(k)", ["k": keys], in: await self.focused($0)) }
        case ("click", let ref?), ("fill", let ref?), ("select", let ref?), ("check", let ref?), ("uncheck", let ref?):
            return try await act(session) { t in
                let (n, frame) = try t.element(ref)
                return try await t.call("colleo.act(w, n, v)", ["w": verb, "n": n, "v": rest.count > 1 ? rest[1] : ""], in: frame)
            }
        case ("get", let what?):
            return Answer(data: try await get(what, rest, session))
        case ("screenshot", let file?):
            let q = rest.firstIndex(of: "--screenshot-quality").flatMap { rest.indices.contains($0 + 1) ? Double(rest[$0 + 1]) : nil } ?? 75
            try await tab(session).picture(quality: q / 100).write(to: URL(fileURLWithPath: file))
            return Answer(text: "✓")
        case ("close", _):
            tabs.filter { $0.session == session }.forEach(close)
            return Answer(text: "✓")
        case ("quiet", _):
            tabs.forEach { $0.quiet() }
            return Answer()
        case ("sleep", _):
            for t in tabs where t.session == session { await t.sleep() }
            return Answer()
        default: throw Failure(why: "that is not a browser step")
        }
    }

    private func get(_ what: String, _ rest: [String], _ session: String) async throws -> [String: Any] {
        let t = try await tab(session)
        switch what {
        case "url": return ["url": t.url]
        case "title": return ["title": t.title]
        case "facts":
            let (n, frame) = try t.element(rest.count > 1 ? rest[1] : "")
            return ["facts": try await t.call("return colleo.facts(n)", ["n": n], in: frame) as? [String: Any] ?? [:]]
        case "focus-facts":
            return ["facts": try await t.call("return colleo.facts(0)", in: await focused(t)) as? [String: Any] ?? [:]]
        default: throw Failure(why: "that is not a browser step")
        }
    }

    /// The embedded page that has the keyboard; nil is the page itself.
    private func focused(_ t: Tab) async -> WKFrameInfo? {
        guard let tag = try? await t.call("return document.activeElement ? document.activeElement.tagName : ''") as? String, tag == "IFRAME" else { return nil }
        for f in t.frames {
            if let on = try? await t.call("return document.hasFocus() && !!document.activeElement && !['BODY', 'IFRAME'].includes(document.activeElement.tagName)", in: f) as? Bool, on { return f }
        }
        return nil
    }

    /// Does something, then says what is different.
    private func act(_ session: String, _ what: (Tab) async throws -> Any?) async throws -> Answer {
        let t = try await tab(session), before = Set(try await t.look()), loads = t.loads, open = tabs.count
        _ = try await what(t)
        try await t.settle(after: loads)
        if tabs.count > open, let new = tabs.last, new.session == session, new !== t {
            try await new.loaded(after: 0)
            return Answer(text: notes(t) + "It opened in a new tab, \(new.id).\n" + (try await page(new)))
        }
        guard tabs.contains(where: { $0 === t }) else { return Answer(text: "✓ The page closed itself.") }
        if t.loads != loads { return Answer(text: notes(t) + (try await page(t))) }
        let new = try await t.look().filter { !before.contains($0) }
        return Answer(text: "✓\n" + notes(t) + (new.isEmpty ? "No control changed." : "changes:\n" + new.map { "+ " + $0 }.joined(separator: "\n")))
    }

    private func notes(_ t: Tab) -> String {
        defer { t.notes = [] }
        return t.notes.suffix(5).map { $0 + "\n" }.joined()
    }

    private func page(_ t: Tab) async throws -> String {
        let lines = try await t.look()
        return "✓ \(cut(t.title, 200))\n  \(cut(t.url, 500))\n" + notes(t) + (lines.isEmpty ? "No controls on this page." : lines.map { "- " + $0 }.joined(separator: "\n"))
    }

    /// Several pages at once, in tabs that close again.
    private func read(_ urls: [URL], most: Int, session: String) async -> String {
        let back = current[session]
        let reading = urls.map { ($0, newTab(for: session)) }
        current[session] = back
        var jobs: [Task<String, Never>] = []
        for (u, tab) in reading {
            jobs.append(Task { @MainActor in
                guard let t = tab else { return "Too many pages are open." }
                do {
                    try await t.open(u)
                    return "\(t.title)\n\(cut(try await t.text(), most))"
                } catch { return (error as? Failure)?.why ?? "The page did not open." }
            })
        }
        var out: [String] = []
        for (i, j) in jobs.enumerated() { out.append("## \(urls[i].absoluteString)\n\(await j.value)") }
        reading.forEach { $0.1.map(close) }
        current[session] = back
        return out.joined(separator: "\n\n")
    }

    // MARK: Moving to the other engine, and session sign-ins

    /// The same shape as in src/colleo/browser/bridge.py.
    private func neutral(_ c: HTTPCookie) -> [String: Any] {
        var out: [String: Any] = ["name": c.name, "value": c.value, "path": c.path, "secure": c.isSecure, "httpOnly": c.isHTTPOnly]
        if c.domain.hasPrefix(".") { out["domain"] = c.domain } else { out["url"] = "\(c.isSecure ? "https" : "http")://\(c.domain)\(c.path)" }
        if let e = c.expiresDate, !c.isSessionOnly { out["expires"] = e.timeIntervalSince1970 }
        if let s = c.sameSitePolicy?.rawValue.capitalized, ["Lax", "Strict"].contains(s) { out["sameSite"] = s } else if c.isSecure { out["sameSite"] = "None" }
        return out
    }

    /// Runs on an empty page of that address. Nothing is asked of the website.
    private func at(_ origin: String, _ web: WKWebView, _ body: String, _ arguments: [String: Any] = [:]) async -> Any? {
        guard let u = URL(string: origin + "/") else { return nil }
        web.loadHTMLString("<!doctype html>", baseURL: u)
        for _ in 0..<100 where web.isLoading || web.url?.host != u.host { try? await Task.sleep(for: .milliseconds(10)) }
        return try? await web.callAsyncJavaScript(body, arguments: arguments, contentWorld: world)
    }

    private func bare() -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = store
        return WKWebView(frame: .zero, configuration: c)
    }

    /// `only`: the addresses whose storage is wanted; nil is all of them.
    func dump(_ script: String, only: [String]? = nil) async -> [String: Any] {
        let web = bare()
        var storage: [String: Any] = [:]
        for o in only ?? origins { if let s = await at(o, web, "return await \(script.trimmingCharacters(in: .whitespacesAndNewlines)).dump()") { storage[o] = s } }
        return ["cookies": await store.httpCookieStore.allCookies().map(neutral), "storage": storage]
    }

    /// `drop` nil: the cookies become exactly these. Else these are added, and only those in `drop` go.
    func load(_ data: [String: Any], _ script: String) async {
        let cookies = data["cookies"] as? [[String: Any]] ?? []
        func who(_ name: Any?, _ host: String?, _ path: Any?) -> String { "\(name ?? "")\u{0}\(host ?? "")\u{0}\(path ?? "")" }
        let keep = Set(cookies.map { who($0["name"], $0["domain"] as? String ?? ($0["url"] as? String).flatMap(URL.init(string:))?.host, $0["path"]) })
        let drop = (data["drop"] as? [[String]]).map { Set($0.map { who($0.first, $0.dropFirst().first, $0.last) }) }
        func goes(_ c: HTTPCookie) -> Bool { let w = who(c.name, c.domain, c.path); return drop?.contains(w) ?? !keep.contains(w) }
        for c in await store.httpCookieStore.allCookies() where goes(c) { await store.httpCookieStore.deleteCookie(c) }
        _ = await put(cookies)
        let web = bare()
        for (o, kept) in data["storage"] as? [String: Any] ?? [:] {
            guard let json = try? JSONSerialization.data(withJSONObject: kept) else { continue }
            _ = await at(o, web, "return await \(script.trimmingCharacters(in: .whitespacesAndNewlines)).load(JSON.parse(kept))", ["kept": String(decoding: json, as: UTF8.self)])
            if !origins.contains(o) { origins.append(o) }
        }
        write(origins, "origins.json")
    }

    /// Sign-ins "until the browser closes" would be lost each time it closes to save memory.
    private var session: URL { folder.appendingPathComponent("webkit-session.json") }
    func remember() async {
        let left = await store.httpCookieStore.allCookies().filter(\.isSessionOnly).map(neutral)
        try? FileManager.default.removeItem(at: session)
        guard !left.isEmpty, let d = try? JSONSerialization.data(withJSONObject: left) else { return }
        FileManager.default.createFile(atPath: session.path, contents: d, attributes: [.posixPermissions: 0o600])
    }
    func recall() async {
        if let d = try? Data(contentsOf: session), let c = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] { _ = await put(c) }
    }

    /// Sign-ins the user picked in the wizard.
    func put(_ cookies: [[String: Any]]) async -> Int {
        var done = 0
        for c in cookies {
            guard let name = c["name"] as? String, let value = c["value"] as? String else { continue }
            let url = (c["url"] as? String).flatMap(URL.init(string:))
            guard let host = c["domain"] as? String ?? url?.host else { continue }
            var p: [HTTPCookiePropertyKey: Any] = [.name: name, .value: value, .domain: host, .path: c["path"] as? String ?? "/"]
            if c["secure"] as? Bool == true { p[.secure] = "TRUE" }
            if c["httpOnly"] as? Bool == true { p[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if let e = c["expires"] as? Double { p[.expires] = Date(timeIntervalSince1970: e) }
            if let s = c["sameSite"] as? String, s != "None" { p[.sameSitePolicy] = s.lowercased() }
            guard let cookie = HTTPCookie(properties: p) else { continue }
            await store.httpCookieStore.setCookie(cookie)
            done += 1
        }
        return done
    }
}

func cut(_ s: String, _ n: Int) -> String { s.count <= n ? s : s.prefix(n) + "\n(cut)" }
