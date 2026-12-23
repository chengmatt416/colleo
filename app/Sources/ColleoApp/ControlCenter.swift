import AppKit
import ColleoCore
import SwiftUI
import WebKit

/// The iPad app on an iPad that is a second screen (Sidecar): the page phones
/// get, but served from this app and connected to the brain directly. It
/// needs no server and no internet.
struct ControlCenterView: NSViewRepresentable {
    let team: TeamModel

    func makeCoordinator() -> ControlCenter { ControlCenter(team: team) }
    func makeNSView(context: Context) -> NSView { context.coordinator.page }
    func updateNSView(_ v: NSView, context: Context) {}
    static func dismantleNSView(_ v: NSView, coordinator: ControlCenter) { coordinator.close() }
}

final class ControlCenter: NSObject, WKScriptMessageHandler, WKURLSchemeHandler, WKNavigationDelegate {
    static let home = URL(string: "colleo://app/")!
    /// Everything comes from this app; nothing on the page can reach the network.
    static let policy = "default-src 'none'; script-src colleo:; style-src colleo:; img-src colleo: blob: data:; media-src colleo: blob:; form-action 'none'; base-uri 'none'"
    static let types = ["html": "text/html", "css": "text/css", "txt": "text/javascript", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
                        "webp": "image/webp", "heic": "image/heic", "mp4": "video/mp4", "m4v": "video/mp4", "mov": "video/quicktime", "pdf": "application/pdf"]

    /// The Pencil is often the first click in a window that is not in front.
    private final class Page: WKWebView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private weak var team: TeamModel?
    private(set) var page: WKWebView!
    /// Pictures on the boards: name on the page -> file on this Mac.
    private(set) var files: [String: URL] = [:]
    private var inbox: URL?
    private var pencil: Any?

    init(team: TeamModel) {
        self.team = team
        super.init()
        let c = WKWebViewConfiguration()
        c.setURLSchemeHandler(self, forURLScheme: "colleo")
        c.userContentController.add(Weak(self), name: "colleo")
        c.mediaTypesRequiringUserActionForPlayback = .all
        page = Page(frame: .zero, configuration: c)
        page.navigationDelegate = self
        team.toPage = { [weak self] m in self?.pass(m.message) }
        team.reloadPage = { [weak self] in self?.load() }
        // How hard the Pencil presses: web pages on the Mac are not told.
        pencil = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged]) { [weak self] e in
            if let self, e.window === self.page.window {
                self.page.evaluateJavaScript(e.subtype == .tabletPoint ? "penForce=\(e.pressure)" : "penForce=undefined", completionHandler: nil)
            }
            return e
        }
        load()
    }

    func load() { page.load(URLRequest(url: Self.home)) }

    func close() {
        if let pencil { NSEvent.removeMonitor(pencil) }
        pencil = nil
        page.configuration.userContentController.removeAllScriptMessageHandlers()
        team?.toPage = nil
        team?.reloadPage = nil
        if team?.state.status == .connected { tell(["t": "close"]) }
    }

    // MARK: Page and brain

    /// From the brain. Where files are stays here; the page gets their names.
    func pass(_ message: [String: JSONValue]) {
        var m = message
        if case .object(let places)? = m.removeValue(forKey: "files") {
            for (name, v) in places { if case .string(let path) = v { files[name] = URL(fileURLWithPath: path) } }
        }
        if case .string(let path)? = m.removeValue(forKey: "inbox") { inbox = URL(fileURLWithPath: path, isDirectory: true) }
        guard let d = try? JSONEncoder().encode(m), let text = String(data: d, encoding: .utf8) else { return }
        page.evaluateJavaScript("window.fromMac&&fromMac(\(text))", completionHandler: nil)
    }

    private func tell(_ m: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: m), let text = String(data: d, encoding: .utf8) else { return }
        team?.send(TeamCommand("phone.local", text: text))
    }

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let m = message.body as? [String: Any], let kind = m["t"] as? String else { return }
        switch kind {
        case "open" where team?.state.status != .connected: break  // comes back with `reloadPage`
        case "open", "do", "frame": tell(m)
        case "talk": m["on"] as? Bool == true ? team?.startWalkie() : team?.stopWalkie()
        case "file": keep(m)
        default: break
        }
    }

    /// A drawing on its way to the board. Only a name the page may make up, only into the inbox.
    private func keep(_ m: [String: Any]) {
        guard let inbox, let name = m["name"] as? String, name.wholeMatch(of: #/[0-9a-f]{32}\.(png|jpg)/#) != nil,
              let text = m["data"] as? String, let data = Data(base64Encoded: text) else { return }
        try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: inbox.appendingPathComponent(name))
    }

    // MARK: What the page may load

    static var folder: URL?  // tests: the pages of this checkout
    static func resource(_ name: String) -> URL? {
        let own = Bundle.main.resourceURL?.appendingPathComponent("phone/\(name)")
        let repo = URL(fileURLWithPath: BrainLaunch.rootNextTo(bundlePath: Bundle.main.bundlePath)).appendingPathComponent("src/colleo/phone/worker/\(name)")
        return [folder?.appendingPathComponent(name), own, repo].compactMap { $0 }.first { FileManager.default.isReadableFile(atPath: $0.path) }
    }

    func file(for url: URL) -> URL? {
        switch url.path {
        case "", "/": return Self.resource("app.html")
        case "/app.css": return Self.resource("app.css")
        case "/app.js": return Self.resource("app.js.txt")
        case "/words.txt": return Self.resource("words.txt")
        case "/public/icon.png": return Self.resource("icon.png")
        default: return url.path.hasPrefix("/file/") ? files[url.lastPathComponent] : nil
        }
    }

    func webView(_ v: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let f = file(for: url), let data = try? Data(contentsOf: f, options: .mappedIfSafe) else {
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        var head = ["Content-Type": Self.types[f.pathExtension.lowercased()] ?? "application/octet-stream", "Content-Security-Policy": Self.policy, "Accept-Ranges": "bytes"]
        var part = data, status = 200
        if let range = task.request.value(forHTTPHeaderField: "Range"), let m = range.firstMatch(of: #/bytes=(\d+)-(\d*)/#),
           let from = Int(m.1), from < data.count {
            let to = min(Int(m.2) ?? data.count - 1, data.count - 1)
            if to >= from {
                part = data.subdata(in: from..<to + 1)
                status = 206
                head["Content-Range"] = "bytes \(from)-\(to)/\(data.count)"
            }
        }
        head["Content-Length"] = "\(part.count)"
        task.didReceive(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: head)!)
        task.didReceive(part)
        task.didFinish()
    }

    func webView(_ v: WKWebView, stop task: WKURLSchemeTask) {}

    /// Links open in the browser, never in here.
    func webView(_ v: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = a.request.url, url.scheme != "colleo" || a.targetFrame == nil else { return decisionHandler(.allow) }
        if ["http", "https"].contains(url.scheme) { NSWorkspace.shared.open(url) }
        else if let f = file(for: url) { NSWorkspace.shared.open(f) }
        decisionHandler(.cancel)
    }
}

/// WebKit keeps its message handlers alive; this one lets the page go.
private final class Weak: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { target?.userContentController(c, didReceive: m) }
}
