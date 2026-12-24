// Colleo's light browser: the WebKit that is already in macOS, for Colleo's
// helpers. One program per user, started and stopped by the brain
// (src/colleo/browser/webkit.py), which talks to it over a socket in a folder
// only the user can open:
//   colleo-webkit --folder DIR --store UUID --how hidden|shown|sign-in [ADDRESS ...]
//   colleo-webkit --forget --store UUID
import AppKit
import WebKit

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)
var given = Array(CommandLine.arguments.dropFirst()), options: [String: String] = [:], addresses: [String] = [], forget = false
while !given.isEmpty {
    let a = given.removeFirst()
    if a == "--forget" { forget = true } else if a.hasPrefix("--"), !given.isEmpty { options[String(a.dropFirst(2))] = given.removeFirst() } else { addresses.append(a) }
}
guard let id = options["store"].flatMap(UUID.init(uuidString:)) else { print("error no store"); exit(2) }
let app = NSApplication.shared
nonisolated(unsafe) var keep: Any?

MainActor.assumeIsolated {
    if forget {
        app.setActivationPolicy(.prohibited)
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        keep = WKWebView(frame: .zero, configuration: c)  // WebKit crashes here without one
        Task { @MainActor in
            do { try await WKWebsiteDataStore.remove(forIdentifier: id) } catch { print("error \(error.localizedDescription)"); exit(1) }
            print("ready")
            exit(0)
        }
        return
    }
    guard let folder = options["folder"], let how = How(rawValue: options["how"] ?? "") else { print("error no folder"); exit(2) }
    let browser = Browser(how: how, store: WKWebsiteDataStore(forIdentifier: id), folder: URL(fileURLWithPath: folder))
    app.setActivationPolicy(how == .hidden ? .prohibited : .regular)
    let closing = Closing(browser)
    Task { @MainActor in
        await browser.recall()
        if how != .hidden {
            app.mainMenu = editMenu()
            for a in addresses.isEmpty ? ["about:blank"] : addresses {
                guard let t = browser.newTab(for: "user"), let u = URL(string: a) else { continue }
                Task { try? await t.open(u) }
            }
            app.activate(ignoringOtherApps: true)
        }
        if how != .signIn {  // nobody can steer it while the user types a password
            guard listen(folder + "/webkit.sock", browser) else { print("error no socket"); exit(1) }
        }
        print("ready")
    }
    let end = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    signal(SIGTERM, SIG_IGN)
    end.setEventHandler { MainActor.assumeIsolated { closing.leave() } }
    end.resume()
    keep = (end, closing)
}
app.run()

/// Quits at once, so it never holds up a logout; the session sign-ins are kept as they change.
@MainActor final class Closing: NSObject, WKHTTPCookieStoreObserver {
    let browser: Browser
    private var soon: Task<Void, Never>?
    init(_ b: Browser) {
        browser = b
        super.init()
        b.store.httpCookieStore.add(self)
    }
    nonisolated func cookiesDidChange(in _: WKHTTPCookieStore) {
        Task { @MainActor in
            soon?.cancel()
            soon = Task {
                try? await Task.sleep(for: .milliseconds(500))
                if !Task.isCancelled { await browser.remember() }
            }
        }
    }
    @objc func leave() {
        // Without a page, WebKit may never answer. What was kept before then stays.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
        Task {
            await browser.remember()
            exit(0)
        }
    }
}

/// Copy, paste and close need a menu to work from the keyboard.
@MainActor func editMenu() -> NSMenu {
    let menu = NSMenu()
    func add(_ title: String, _ items: [(String, Selector, String)]) {
        let m = NSMenu(title: title), top = NSMenuItem()
        for (t, s, k) in items { m.addItem(NSMenuItem(title: t, action: s, keyEquivalent: k)) }
        top.submenu = m
        menu.addItem(top)
    }
    add("Colleo Browser", [("Quit", #selector(NSApplication.terminate(_:)), "q")])
    add("Edit", [("Undo", Selector(("undo:")), "z"), ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                 ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
    add("Window", [("Close", #selector(NSWindow.performClose(_:)), "w"), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
    return menu
}

/// One JSON line in, one out, per connection.
@MainActor func listen(_ path: String, _ browser: Browser) -> Bool {
    unlink(path)
    let s = socket(AF_UNIX, SOCK_STREAM, 0)
    var a = sockaddr_un()
    a.sun_family = sa_family_t(AF_UNIX)
    guard s >= 0, path.utf8.count < MemoryLayout.size(ofValue: a.sun_path) else { return false }
    withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: path.utf8) }
    umask(0o177)
    let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    umask(0o077)
    guard bound == 0, Darwin.listen(s, 32) == 0 else { return false }
    Thread.detachNewThread {
        while true {
            let c = accept(s, nil, nil)
            guard c >= 0 else { continue }
            Thread.detachNewThread {
                let h = FileHandle(fileDescriptor: c, closeOnDealloc: true)
                var line = Data()
                while !line.contains(10), case let d = h.availableData, !d.isEmpty { line.append(d) }
                guard let asked = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
                let done = DispatchSemaphore(value: 0)
                nonisolated(unsafe) var reply: [String: Any] = [:]
                nonisolated(unsafe) let request = asked
                Task { @MainActor in
                    do {
                        if let cookies = request["cookies"] as? [[String: Any]] {
                            reply = ["success": true, "data": ["count": await browser.put(cookies)]]
                        } else if let script = request["dump"] as? String {
                            reply = ["success": true, "data": await browser.dump(script, only: request["only"] as? [String])]
                        } else if let data = request["load"] as? [String: Any], let script = request["script"] as? String {
                            await browser.load(data, script)
                            reply = ["success": true]
                        } else {
                            let r = try await browser.run(request["session"] as? String ?? "", request["argv"] as? [String] ?? [])
                            reply = ["success": true, "text": r.text, "data": r.data]
                        }
                    } catch { reply = ["success": false, "error": (error as? Failure)?.why ?? error.localizedDescription] }
                    done.signal()
                }
                done.wait()
                if var out = try? JSONSerialization.data(withJSONObject: reply) { out.append(10); try? h.write(contentsOf: out) }
            }
        }
    }
    return true
}
