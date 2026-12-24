import AppKit
import ColleoClient
import ColleoCore
import SwiftUI

/// The pages the helpers have open in the background: a small picture in the
/// corner, and on the stage the live page itself, which the user can use.
/// Pictures come only while somebody looks at them.
@MainActor
final class BrowserStage: ObservableObject {
    static let small = CGSize(width: 300, height: 236)
    static let staysFor: TimeInterval = 20

    struct Page { var view: BrowserView; var picture: NSImage? }

    /// By colleague; "colleo" is Colleo itself.
    @Published private(set) var pages: [String: Page] = [:]
    /// Whose page the small panel and the large one show.
    @Published private(set) var latest: String?
    @Published private(set) var open: String?
    private let state: AppState
    private var preview: NSPanel?
    private var stage: NSPanel?
    private var ends: [String: DispatchWorkItem] = [:]
    private var looking: [String: Int] = [:]
    /// Closed by the user: stays away until this work is over.
    private(set) var dismissed = false
    /// The dashboard is in front and shows this colleague's project.
    var dashboardShows: (String) -> Bool = { _ in false }
    var send: (BrowserInput) -> Void
    /// No windows (tests and drawings).
    var windowless = false

    init(state: AppState) {
        self.state = state
        send = { [weak state] in state?.session?.browserInput($0) }
    }

    func name(_ who: String) -> String { who == "colleo" ? "Colleo" : state.team.name(who) }
    var ownBrowser: Bool { state.browser.use == .own }
    /// The user fixed WebKit, which cannot show a page live.
    private var still: Bool { state.browser.core == .webkit }

    func arrived(_ v: BrowserView) {
        guard let data = Data(base64Encoded: v.jpeg), let image = NSImage(data: data) else { return }
        let who = v.who ?? "colleo"
        pages[who] = Page(view: v, picture: image)
        lasts(who)
        if v.live == true { return }
        latest = who
        if v.place != nil, !windowless {
            preview?.orderOut(nil)
            if v.place == "stage", v.who != nil, dashboardShows(who) {
                state.team.onStage = who
                state.team.tab = .showcase
            } else { present(who) }
        } else if v.asks == nil { showSmall() }
    }

    /// A page without news leaves after a while, unless somebody needs it.
    private func lasts(_ who: String) {
        ends[who]?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, let p = pages[who] else { return }
            if p.view.asks != nil || (looking[who] ?? 0) > 0 { return lasts(who) }
            pages[who] = nil
            if latest == who { latest = nil; preview?.orderOut(nil); dismissed = false }
        }
        ends[who] = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.staysFor, execute: w)
    }

    // MARK: Looking and helping

    func look(_ who: String) {
        looking[who, default: 0] += 1
        if looking[who] == 1 { say("show", who) }
    }

    func away(_ who: String) {
        guard let n = looking[who] else { return }
        looking[who] = n > 1 ? n - 1 : nil
        if n == 1 { say("hide", who) }
    }

    private func say(_ kind: String, _ who: String) { hand(BrowserInput(kind), who) }

    func hand(_ i: BrowserInput, _ who: String) {
        var i = i
        i.who = who == "colleo" ? nil : who
        send(i)
    }

    /// The helper goes on.
    func done(_ who: String) {
        say("done", who)
        pages[who]?.view.asks = nil
        pages[who]?.view.place = nil
        if open == who { close() }
    }

    // MARK: The small picture

    private func showSmall() {
        guard !windowless, state.showPreview, !dismissed, open == nil, looking.isEmpty, state.browser.status?.window != true else { return }
        let p = preview ?? make(Small(stage: self), Self.small, movable: true)
        preview = p
        guard !p.isVisible, let area = state.screens.shared?.visibleFrame else { return }
        let above: CGFloat = (state.session?.activeMode == .background && state.agentPID != nil) ? PiPWindow.small.height + 12 : 0
        p.setFrame(CGRect(x: area.maxX - Self.small.width - 18, y: area.minY + 18 + above, width: Self.small.width, height: Self.small.height), display: true)
        p.orderFrontRegardless()
    }

    func closeSmall() {
        dismissed = true
        preview?.orderOut(nil)
    }

    // MARK: The stage

    /// The same page, large. It stays in the browser it is in, so nothing of it is lost.
    func present(_ who: String) {
        guard let page = pages[who] else { return }
        if still, page.view.place == nil {  // a real window instead; the task waits
            if who == "colleo", state.current?.state == "active" { state.pauseTask() }
            preview?.orderOut(nil)
            return state.browser.show(page.view.url)
        }
        preview?.orderOut(nil)
        open = who
        guard !windowless, let area = (state.screens.shared ?? NSScreen.main)?.visibleFrame else { return }
        let ardia = page.view.place == "ardia"
        let w = ardia ? 420 : min(1160, area.width * 0.8)
        let size = CGSize(width: w, height: ardia ? 330 : min(w * 0.625 + 96, area.height * 0.86))
        stage?.orderOut(nil)
        let p = make(Large(stage: self, who: who), size, movable: false)
        stage = p
        let at = ardia ? CGPoint(x: area.maxX - size.width - 18, y: area.minY + 18) : CGPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2)
        p.setFrame(CGRect(origin: at, size: size), display: true)
        p.orderFrontRegardless()
        p.recalculateKeyViewLoop()
    }

    func close() {
        open = nil
        stage?.orderOut(nil)
        stage?.contentView = nil  // ends the live pictures
        stage = nil
    }

    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    private func make(_ view: some View, _ size: CGSize, movable: Bool) -> NSPanel {
        let p = Panel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = movable
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityLabel(tr("Colleo's browser"))
        p.contentView = NSHostingView(rootView: view)
        return p
    }

    private struct Small: View {
        @ObservedObject var stage: BrowserStage
        var body: some View {
            let page = stage.latest.flatMap { stage.pages[$0] }
            BrowserPreviewCard(view: page?.view, picture: page?.picture, who: stage.latest.map(stage.name), canShow: stage.ownBrowser,
                               onShow: { if let w = stage.latest { stage.present(w) } }, onClose: stage.closeSmall)
        }
    }

    private struct Large: View {
        @ObservedObject var stage: BrowserStage
        let who: String
        var body: some View {
            StageCard(stage: stage, who: who, onClose: stage.close)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.Palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.Palette.ink.opacity(0.12), lineWidth: 0.8))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }
}

/// A helper's page with who it is, what they ask for, and the way back.
struct StageCard: View {
    @ObservedObject var stage: BrowserStage
    let who: String
    var onClose: (() -> Void)?
    @Environment(\.onboardingStatic) private var isStatic

    var body: some View {
        let page = stage.pages[who], ardia = page?.view.place == "ardia"
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    if let asks = page?.view.asks {
                        Text(verbatim: asks).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.Palette.ink)
                            .lineLimit(ardia ? 4 : 2).fixedSize(horizontal: false, vertical: true)
                        Text(ardia ? "\(stage.name(who)) moved this page to your Ardia and waits for you." : "\(stage.name(who)) waits. Click and type right here.")
                            .font(.system(size: 12.5)).foregroundStyle(Theme.Palette.ink2)
                    } else {
                        Text(verbatim: stage.name(who)).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.Palette.ink)
                        Text(verbatim: BrowserPreviewCard.host(page?.view)).font(.system(size: 12.5)).foregroundStyle(Theme.Palette.ink2).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if page?.view.asks != nil {
                    TeamButton(title: tr("Done")) { stage.done(who) }.help("\(stage.name(who)) goes on from here")
                }
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.Palette.ink2)
                            .frame(width: 28, height: 28).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("Close the stage. The work goes on.").accessibilityLabel("Close the stage")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            if ardia || isStatic { StagePicture(image: page?.picture) } else { StagePage(stage: stage, who: who, image: page?.picture) }
        }
    }
}

private struct StagePicture: View {
    let image: NSImage?
    var body: some View {
        GeometryReader { g in
            if let image { Image(nsImage: image).resizable().scaledToFill().frame(width: g.size.width, height: g.size.height, alignment: .top).clipped() }
        }
        .accessibilityHidden(true)
    }
}

/// The live page. What the user does on it goes to the page.
struct StagePage: NSViewRepresentable {
    let stage: BrowserStage
    let who: String
    let image: NSImage?

    func makeNSView(context: Context) -> StageNSView {
        let v = StageNSView()
        v.act = { [weak stage] in stage?.hand($0, who) }
        v.image = image
        stage.look(who)
        return v
    }

    func updateNSView(_ v: StageNSView, context: Context) { v.image = image }
    func makeCoordinator() -> Coordinator { Coordinator(stage: stage, who: who) }
    static func dismantleNSView(_ v: StageNSView, coordinator: Coordinator) { coordinator.stage?.away(coordinator.who) }

    @MainActor final class Coordinator {
        weak var stage: BrowserStage?
        let who: String
        init(stage: BrowserStage, who: String) { (self.stage, self.who) = (stage, who) }
    }
}

final class StageNSView: NSView, NSTextInputClient {
    var act: (BrowserInput) -> Void = { _ in }
    var image: NSImage? {
        didSet {
            guard image !== oldValue else { return }
            layer?.contents = image
        }
    }
    private var moved = 0.0
    private var marked = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        layer?.actions = ["contents": NSNull()]
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(tr("The live page. Click and type to use it."))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }

    /// Where on the page, 0...1; nil beside it.
    static func place(_ p: CGPoint, page: CGSize, in view: CGSize) -> CGPoint? {
        guard page.width > 0, page.height > 0 else { return nil }
        let k = min(view.width / page.width, view.height / page.height)
        let w = page.width * k, h = page.height * k
        let q = CGPoint(x: (p.x - (view.width - w) / 2) / w, y: (p.y - (view.height - h) / 2) / h)
        return (0...1).contains(q.x) && (0...1).contains(q.y) ? q : nil
    }

    static func mods(_ f: NSEvent.ModifierFlags) -> [String]? {
        let m = [(NSEvent.ModifierFlags.option, "alt"), (.control, "control"), (.command, "command"), (.shift, "shift")].filter { f.contains($0.0) }.map(\.1)
        return m.isEmpty ? nil : m
    }

    private func mouse(_ kind: String, _ e: NSEvent, right: Bool = false) {
        guard let image, let p = Self.place(convert(e.locationInWindow, from: nil), page: image.size, in: bounds.size) else { return }
        let clicks = kind == "down" || kind == "up" ? e.clickCount : nil
        act(BrowserInput(kind, x: p.x, y: p.y, clicks: clicks, right: right ? true : nil, mods: Self.mods(e.modifierFlags)))
    }

    override func mouseDown(with e: NSEvent) { window?.makeKey(); window?.makeFirstResponder(self); mouse("down", e) }
    override func mouseUp(with e: NSEvent) { mouse("up", e) }
    override func rightMouseDown(with e: NSEvent) { mouse("down", e, right: true) }
    override func rightMouseUp(with e: NSEvent) { mouse("up", e, right: true) }
    override func mouseDragged(with e: NSEvent) { if due(e) { mouse("drag", e) } }
    /// Only once the user has clicked into the page: passing over it is no help.
    override func mouseMoved(with e: NSEvent) { if window?.firstResponder === self, window?.isKeyWindow == true, due(e) { mouse("move", e) } }

    private func due(_ e: NSEvent) -> Bool {
        guard e.timestamp - moved > 1.0 / 40 else { return false }
        moved = e.timestamp
        return true
    }

    override func scrollWheel(with e: NSEvent) {
        guard let image, let p = Self.place(convert(e.locationInWindow, from: nil), page: image.size, in: bounds.size) else { return }
        let k = e.hasPreciseScrollingDeltas ? 1.0 : 24.0
        guard e.scrollingDeltaX != 0 || e.scrollingDeltaY != 0 else { return }
        act(BrowserInput("scroll", x: p.x, y: p.y, dx: -e.scrollingDeltaX * k, dy: -e.scrollingDeltaY * k))
    }

    // MARK: Typing, with every input method

    override func keyDown(with e: NSEvent) { interpretKeyEvents([e]) }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard window?.firstResponder === self, e.type == .keyDown, e.modifierFlags.contains(.command), let c = e.charactersIgnoringModifiers?.lowercased() else { return false }
        if c == "v" {
            if let t = NSPasteboard.general.string(forType: .string) { act(BrowserInput("text", text: String(t.prefix(20_000)))) }
            return true
        }
        guard ["a", "c", "x", "z"].contains(c) else { return false }
        act(BrowserInput("key", text: c, mods: Self.mods(e.modifierFlags)))
        return true
    }

    static let keys: [Selector: String] = [
        #selector(insertNewline(_:)): "Enter", #selector(insertTab(_:)): "Tab", #selector(insertBacktab(_:)): "Tab",
        #selector(deleteBackward(_:)): "Backspace", #selector(deleteForward(_:)): "Delete", #selector(cancelOperation(_:)): "Escape",
        #selector(moveLeft(_:)): "ArrowLeft", #selector(moveRight(_:)): "ArrowRight", #selector(moveUp(_:)): "ArrowUp", #selector(moveDown(_:)): "ArrowDown",
        #selector(moveLeftAndModifySelection(_:)): "ArrowLeft", #selector(moveRightAndModifySelection(_:)): "ArrowRight",
        #selector(moveUpAndModifySelection(_:)): "ArrowUp", #selector(moveDownAndModifySelection(_:)): "ArrowDown",
        #selector(scrollToBeginningOfDocument(_:)): "Home", #selector(scrollToEndOfDocument(_:)): "End",
        #selector(scrollPageUp(_:)): "PageUp", #selector(scrollPageDown(_:)): "PageDown",
    ]

    override func doCommand(by s: Selector) {
        guard let k = Self.keys[s] else { return }
        let shift = s == #selector(insertBacktab(_:)) || NSStringFromSelector(s).hasSuffix("AndModifySelection:")
        act(BrowserInput("key", text: k, mods: shift ? ["shift"] : nil))
    }

    func insertText(_ s: Any, replacementRange: NSRange) {
        marked = ""
        let t = (s as? NSAttributedString)?.string ?? s as? String ?? ""
        if !t.isEmpty { act(BrowserInput("text", text: t)) }
    }

    func setMarkedText(_ s: Any, selectedRange: NSRange, replacementRange: NSRange) { marked = (s as? NSAttributedString)?.string ?? s as? String ?? "" }
    func unmarkText() { marked = "" }
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count) }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    /// The list of characters opens where the pointer is: that is where the user clicked.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { NSRect(origin: NSEvent.mouseLocation, size: CGSize(width: 1, height: 18)) }
}

struct BrowserPreviewCard: View {
    let view: BrowserView?
    let picture: NSImage?
    let who: String?
    var canShow = true
    var onShow: () -> Void = {}
    var onClose: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "globe").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.Palette.ink2)
                Text(verbatim: who ?? "Colleo").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.Palette.ink).lineLimit(1)
                Text(verbatim: Self.host(view)).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.Palette.ink3).lineLimit(1)
                Spacer(minLength: 4)
                if canShow {
                    Button(action: onShow) {
                        Text("Take over").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.Palette.ink).fixedSize()
                            .padding(.horizontal, 9).frame(height: 22)
                            .background(Capsule().fill(Theme.Palette.ink.opacity(0.08))).contentShape(Capsule())
                    }
                    .buttonStyle(.plain).help("Use this page yourself")
                }
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.Palette.ink2).frame(width: 20, height: 22)
                }
                .buttonStyle(.plain).help("Hide for this task").accessibilityLabel("Hide preview for this task")
            }
            .padding(.horizontal, 11).frame(height: 32)
            GeometryReader { geo in
                if let picture {
                    Image(nsImage: picture).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .top).clipped()
                }
            }
            .background(Theme.Palette.ink.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityLabel(view?.title ?? "")
            .onTapGesture { if canShow { onShow() } }
            .padding([.horizontal, .bottom], 8)
        }
        .frame(width: BrowserStage.small.width, height: BrowserStage.small.height)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.Palette.ink.opacity(0.12), lineWidth: 0.8))
    }

    static func host(_ view: BrowserView?) -> String {
        let h = view.flatMap { URL(string: $0.url)?.host() } ?? ""
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }
}
