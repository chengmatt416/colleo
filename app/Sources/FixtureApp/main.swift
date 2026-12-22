import AppKit
import SwiftUI
import WebKit

// FixtureApp: a tiny, deterministic target for Colleo's input tests.
// A search field, a Search button, a result label, and a Send button that asks
// for confirmation. An Archive button, a More popover (with its own Archive
// and a password field) and an Actions menu test transient targets; set
// FIXTURE_SCENARIO=popover or menu to open one at launch. Every control has an accessibility identifier so tests can
// read state back through AX. It never activates itself, so tests can prove
// that input reaches it while another app stays frontmost.

final class FixtureModel: ObservableObject {
    @Published var query = ""
    @Published var result = "No search yet"
    @Published var sendState = "Not sent"
    @Published var confirming = false
    @Published var searches = 0
    @Published var results: [String] = []
    @Published var opened = "Nothing opened"
    @Published var showMore = false  // the More popover
    @Published var showMenu = false  // the Actions menu
    @Published var passcode = ""

    func search() {
        searches += 1
        result = query.isEmpty ? "Type something first" : "Results for \(query)"
        results = query.isEmpty ? [] : (1...3).map { "\(query) result \($0)" }
        opened = "Nothing opened"
    }
}

/// A menu drawn inside the window, the way web pages (role="menu") and
/// Electron apps draw theirs: AX role AXMenu with AXMenuItem children. Unlike
/// a native NSMenu it runs no tracking loop, so it opens in an inactive app
/// and never takes the user's keyboard or pointer.
struct InlineMenu: NSViewRepresentable {
    let items: [(String, String)]
    let picked: (String) -> Void

    final class MenuView: NSView {
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .menu }
        override func accessibilityLabel() -> String? { "Actions" }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
            NSColor.separatorColor.setStroke()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6).stroke()
        }
    }

    final class ItemButton: NSButton {
        override func accessibilityRole() -> NSAccessibility.Role? { .menuItem }
    }

    final class Target: NSObject {
        let picked: (String) -> Void
        init(_ picked: @escaping (String) -> Void) { self.picked = picked }
        @objc func pick(_ sender: NSButton) { picked(sender.title) }
    }

    func makeCoordinator() -> Target { Target(picked) }

    func makeNSView(context: Context) -> NSView {
        let menu = MenuView()
        for (i, (title, id)) in items.enumerated() {
            let b = ItemButton(title: title, target: context.coordinator, action: #selector(Target.pick(_:)))
            b.isBordered = false
            b.alignment = .left
            b.setAccessibilityIdentifier(id)
            b.frame = NSRect(x: 8, y: 4 + 22 * (items.count - 1 - i), width: 104, height: 20)
            menu.addSubview(b)
        }
        return menu
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct FixtureView: View {
    @ObservedObject var model: FixtureModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Fixture").font(.system(size: 20, weight: .semibold))
            HStack(spacing: 8) {
                TextField("Search", text: $model.query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("search-field")
                    .onSubmit { model.search() }
                Button("Search") { model.search() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("search-button")
            }
            Text(model.result)
                .font(.system(size: 14, design: .monospaced))
                .accessibilityIdentifier("result-label")
            // Search results: a list to point at ("open the second result").
            ForEach(Array(model.results.enumerated()), id: \.offset) { i, r in
                Button(r) { model.opened = "Opened \(r)" }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("result-\(i + 1)")
            }
            Text(model.opened)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("opened-label")
            Divider()
            HStack(spacing: 8) {
                Button("Send") { model.confirming = true }
                    .accessibilityIdentifier("send-button")
                Text(model.sendState)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("send-state")
                Spacer(minLength: 0)
                // Same name as the popover's button: the table must rank the
                // open popover's one first (transient targets).
                Button("Archive") { model.opened = "Archived from the window" }
                    .accessibilityIdentifier("window-archive")
                Button("Actions") { model.showMenu.toggle() }
                    .accessibilityIdentifier("actions-button")
                    .overlay(alignment: .topTrailing) {
                        if model.showMenu {
                            InlineMenu(items: [("Rename", "menu-rename"), ("Archive", "menu-archive")]) { title in
                                model.opened = "\(title) from the menu"
                                model.showMenu = false
                            }
                            .frame(width: 120, height: 52)
                            .offset(y: -58)
                        }
                    }
                Button("More") { model.showMore = true }
                    .accessibilityIdentifier("more-button")
                    .popover(isPresented: $model.showMore, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("More actions")
                            Button("Archive") { model.opened = "Archived from the popover"; model.showMore = false }
                                .accessibilityIdentifier("popover-archive")
                            Button("Keep") { model.showMore = false }
                                .accessibilityIdentifier("popover-keep")
                            SecureField("Passcode", text: $model.passcode)
                                .accessibilityIdentifier("popover-passcode")
                        }
                        .padding(12)
                        .frame(width: 180)
                    }
            }
            if model.confirming {
                HStack(spacing: 8) {
                    Text("Send this message?")
                    Button("Confirm") {
                        model.sendState = "Sent"
                        model.confirming = false
                    }.accessibilityIdentifier("confirm-send")
                    Button("Cancel") {
                        model.sendState = "Cancelled"
                        model.confirming = false
                    }.accessibilityIdentifier("cancel-send")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(width: 420, height: 340, alignment: .topLeading)
    }
}

/// FIXTURE_SCENARIO=canvas: writes every pointer event it draws with to the
/// log, so a test can compare the stroke with the line that asked for it.
final class CanvasView: NSView {
    var points: [NSPoint] = []
    var say: (String) -> Void = { _ in }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ r: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        NSColor.black.setStroke()
        let p = NSBezierPath()
        p.lineWidth = 3
        for (i, q) in points.enumerated() { i == 0 ? p.move(to: q) : p.line(to: q) }
        p.stroke()
    }
    func note(_ kind: String, _ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        points.append(p)
        needsDisplay = true
        say("pen \(kind) \(p.x) \(p.y) \(e.pressure) \(e.subtype == .tabletPoint) \(e.timestamp)")
    }
    override func mouseDown(with e: NSEvent) { points = []; note("down", e) }
    override func mouseDragged(with e: NSEvent) { note("drag", e) }
    override func mouseUp(with e: NSEvent) { note("up", e) }
}

/// FIXTURE_SCENARIO=game: a runner in the style of the browser dinosaur. A
/// block comes from the right; the up arrow jumps it. Logs jumps, blocks
/// passed and the crash.
final class RunnerView: NSView {
    var say: (String) -> Void = { _ in }
    private var x: CGFloat = 700, height: CGFloat = 0, up: CGFloat = 0, passed = 0, over = false
    private var speed: CGFloat = 330, last = CACurrentMediaTime(), timer: Timer?, shown = 0.0
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    func begin() {
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(timer!, forMode: .common)
    }
    private func step() {
        let now = CACurrentMediaTime(), dt = min(0.05, now - last)
        last = now
        guard !over else { return }
        x -= speed * dt
        if height > 0 || up > 0 { up -= 2600 * dt; height = max(0, height + up * dt); if height == 0 { up = 0 } }
        if x < 90, x + 22 > 60, height < 36 { over = true; say("game over \(passed)") }
        if x < -30 { x = 560 + CGFloat(passed % 3) * 70; passed += 1; speed = min(620, speed + 14); say("game passed \(passed)") }
        needsDisplay = true
    }
    override func keyDown(with e: NSEvent) {
        guard e.keyCode == 126 || e.keyCode == 49 else { return }
        if height == 0, up == 0 { up = 760; say("game jump") }
    }
    override func draw(_ r: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        NSColor.black.setFill()
        NSRect(x: 0, y: 200, width: bounds.width, height: 2).fill()
        NSRect(x: 60, y: 164 - height, width: 30, height: 36).fill()
        NSRect(x: x, y: 166, width: 22, height: 34).fill()
    }
}

/// FIXTURE_SCENARIO=web: the same kind of game as a web page, with a canvas
/// that logs strokes, the way online games and sketch pages are made.
final class WebGame: NSObject, WKScriptMessageHandler {
    var say: (String) -> Void = { _ in }
    static let page = """
    <body style="margin:0;background:#fff"><canvas id=c width=520 height=260 tabindex=0></canvas><script>
    const c=document.getElementById('c'),g=c.getContext('2d'),say=t=>webkit.messageHandlers.log.postMessage(t);
    let x=700,h=0,v=0,n=0,over=false,sp=330,last=performance.now(),pts=[];
    addEventListener('keydown',e=>{if((e.code=='ArrowUp'||e.code=='Space')&&!h&&!v){v=760;say('game jump')}});
    for(const k of ['pointerdown','pointermove','pointerup'])c.addEventListener(k,e=>{if(k=='pointermove'&&!e.buttons)return;
      for(const q of (e.getCoalescedEvents?.().length?e.getCoalescedEvents():[e])){pts.push([q.offsetX,q.offsetY]);
      say('pen '+k.slice(7)+' '+q.offsetX+' '+q.offsetY+' '+q.pressure+' '+(q.pointerType=='pen')+' '+e.timeStamp/1000)}});
    function f(){const t=performance.now(),d=Math.min(.05,(t-last)/1000);last=t;if(!over){x-=sp*d;
      if(h>0||v>0){v-=2600*d;h=Math.max(0,h+v*d);if(!h)v=0}
      if(x<90&&x+22>60&&h<36){over=true;say('game over '+n)}
      if(x<-30){x=560+n%3*70;n++;sp=Math.min(620,sp+14);say('game passed '+n)}}
      g.fillStyle='#fff';g.fillRect(0,0,520,260);g.fillStyle='#000';g.fillRect(0,200,520,2);g.fillRect(60,164-h,30,36);g.fillRect(x,166,22,34);
      g.beginPath();pts.forEach((p,i)=>i?g.lineTo(...p):g.moveTo(...p));g.stroke()}
    setInterval(f,16);c.focus();say('ready')</script>
    """
    func view() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.userContentController.add(self, name: "log")
        let v = WKWebView(frame: .zero, configuration: cfg)
        v.loadHTMLString(Self.page, baseURL: nil)
        return v
    }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) { say("\(m.body)") }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let web = WebGame()
    let model = FixtureModel()
    var window: NSWindow?

    func installMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit FixtureApp", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        startEventLog()
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 340),
            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "FixtureApp"
        w.contentView = NSHostingView(rootView: FixtureView(model: model))
        w.isReleasedWhenClosed = false
        if let screen = NSScreen.main {
            // bottom-right corner of the main screen, away from where people work
            let f = screen.visibleFrame
            w.setFrameOrigin(NSPoint(x: f.maxX - 460, y: f.minY + 40))
        }
        // On every Space (also next to full-screen apps), so tests do not depend
        // on which Space the user is in. Show without activating: tests run
        // while another app stays frontmost.
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.orderFront(nil)
        window = w
        FileHandle.standardError.write(Data("FixtureApp: window at \(w.frame) visible=\(w.isVisible)\n".utf8))
        if ProcessInfo.processInfo.environment["FIXTURE_ACTIVATE"] == "1" {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
        }
        // FIXTURE_SCENARIO=popover|menu: open the More popover or the
        // Actions menu at launch, without activating, so tests read them
        // through AX with no input at all.
        switch ProcessInfo.processInfo.environment["FIXTURE_SCENARIO"] {
        case "popover":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.model.showMore = true }
        case "menu":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.model.showMenu = true }
        case "canvas", "game", "web", "behind":  // behind: the game, under every other window
            w.setContentSize(NSSize(width: 520, height: 260))
            if let s = NSScreen.main?.visibleFrame { w.setFrameOrigin(NSPoint(x: s.maxX - 540, y: s.minY + 20)) }
            w.level = .floating  // in sight, without taking the keyboard
            if ProcessInfo.processInfo.environment["FIXTURE_SCENARIO"] == "canvas" {
                let v = CanvasView()
                v.say = log
                w.contentView = v
            } else if ProcessInfo.processInfo.environment["FIXTURE_SCENARIO"] == "web" {
                web.say = log
                let v = web.view()
                w.contentView = v
                w.makeFirstResponder(v)
            } else {
                let v = RunnerView()
                v.say = log
                w.contentView = v
                w.makeFirstResponder(v)
                v.begin()
            }
            w.orderFrontRegardless()
            if ProcessInfo.processInfo.environment["FIXTURE_SCENARIO"] == "behind" {
                w.level = .normal
                w.orderBack(nil)
            }
        default:
            break
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) { log("terminating") }

    /// FIXTURE_LOG=1: log every input event the app receives (stderr), so
    /// tests can see what reached it and how.
    func startEventLog() {
        guard ProcessInfo.processInfo.environment["FIXTURE_LOG"] == "1" else { return }
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .scrollWheel, .mouseMoved]) { e in
            var s = "event \(e.type.rawValue) win=\(e.windowNumber) loc=\(e.locationInWindow) mods=0x\(String(e.modifierFlags.rawValue, radix: 16))"
            if e.type == .keyDown || e.type == .keyUp { s += " key=\(e.keyCode) chars=\(e.characters ?? "")" }
            self.log(s)
            return e
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: nil) { _ in
            self.log("window will close\n" + Thread.callStackSymbols.prefix(12).joined(separator: "\n"))
        }
    }

    func log(_ s: String) { FileHandle.standardError.write(Data("FixtureApp: \(s)\n".utf8)) }
}

/// `FixtureApp --render out.png [--dark]`: draw the window's content offscreen
/// (never shown, nothing on screen read) after a search for "invoice", and
/// write the controls' frames (points, top-left) to out.json. Used by
/// `colleo-client draw-shots` to put drawings over the fixture in screenshots.
func renderFixture(to path: String, dark: Bool) -> Int32 {
    _ = NSApplication.shared
    let model = FixtureModel()
    model.query = "invoice"
    model.search()
    let size = NSSize(width: 420, height: 340)
    let root = FixtureView(model: model).background(Color(nsColor: .windowBackgroundColor))
    let view = NSHostingView(rootView: root)
    view.frame = NSRect(origin: .zero, size: size)
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    view.appearance = appearance
    let w = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: true)
    w.appearance = appearance
    w.contentView = view
    view.layoutSubtreeIfNeeded()
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return 1 }
    rep.size = size
    NSAppearance.current = appearance
    view.cacheDisplay(in: view.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { return 1 }
    var frames: [String: [Double]] = [:]
    func walk(_ v: NSView) {
        for s in v.subviews {
            if let c = s as? NSControl {
                var r = view.convert(s.bounds, from: s)
                if !view.isFlipped { r.origin.y = size.height - r.maxY }
                let name = (c as? NSTextField)?.placeholderString ?? (c as? NSButton)?.title ?? c.stringValue
                if !name.isEmpty, frames[name] == nil { frames[name] = [r.minX, r.minY, r.width, r.height] }
            }
            walk(s)
        }
    }
    walk(view)
    do {
        try png.write(to: URL(fileURLWithPath: path))
        let json = try JSONSerialization.data(withJSONObject: frames, options: [.sortedKeys, .prettyPrinted])
        try json.write(to: URL(fileURLWithPath: (path as NSString).deletingPathExtension + ".json"))
    } catch {
        FileHandle.standardError.write(Data("FixtureApp: \(error)\n".utf8))
        return 1
    }
    return 0
}

if let i = CommandLine.arguments.firstIndex(of: "--render"), i + 1 < CommandLine.arguments.count {
    exit(renderFixture(to: CommandLine.arguments[i + 1], dark: CommandLine.arguments.contains("--dark")))
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
