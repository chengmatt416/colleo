import AppKit
import SwiftUI

/// Transparent panel covering one screen at screen-saver level. Click-through
/// everywhere except over the Spotlight menu (`pillRect`): `OverlayController`
/// turns mouse events on only while the pointer is over it. Never activates
/// Colleo. `sharingType = .none` keeps it out of ScreenCaptureKit unless the
/// user lets the model see Colleo.
final class OverlayPanel: NSPanel {
    let displayID: CGDirectDisplayID
    weak var model: BuddyModel?

    init(screen: NSScreen, displayID: CGDirectDisplayID) {
        self.displayID = displayID
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        sharingType = .none
        setFrame(screen.frame, display: false)
    }

    /// Drive mode lets clicks through this window only while it ignores mouse events.
    override var ignoresMouseEvents: Bool {
        didSet { OwnWindows.set(windowNumber, ignoresMouseEvents: ignoresMouseEvents) }
    }
    override var canBecomeKey: Bool { true }  // Esc on confirm/decision, 1-4 on decision
    override var canBecomeMain: Bool { false }

    /// Input Colleo posted itself never reaches the menu: the agent cannot
    /// answer its own question.
    override func sendEvent(_ event: NSEvent) {
        if Self.dropsInjected(event.type, event.cgEvent) { return }
        super.sendEvent(event)
    }

    override func keyDown(with event: NSEvent) {
        if let model {
            if event.keyCode == 53 {  // Escape
                if model.decision != nil { model.flashAndAnswerDecision(nil, source: .key); return }
                if model.confirm != nil { model.flashAndAnswerConfirm(false, source: .key); return }
                if model.clarify != nil { model.answerClarify(nil, source: .key); return }
            }
            if let d = model.decision, let chars = event.charactersIgnoringModifiers,
               let choice = Int(chars), (1...d.options.count).contains(choice) {
                model.flashAndAnswerDecision(choice, source: .key)
                return
            }
        }
        super.keyDown(with: event)
    }

    static let inputTypes: Set<NSEvent.EventType> = [
        .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
        .otherMouseDown, .otherMouseUp,
    ]

    static func dropsInjected(_ type: NSEvent.EventType, _ event: CGEvent?) -> Bool {
        inputTypes.contains(type) && InjectedInput.isOurs(event)
    }
}

struct PillFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .null
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let n = nextValue()
        if !n.isNull { value = n }
    }
}

/// Everything drawn on one screen: ink, subtle click ripple, and the single
/// simplified Spotlight menu (expanded / confirm / decision).
struct OverlayRootView: View {
    @ObservedObject var model: BuddyModel
    /// Quartz origin of this screen (global points, top-left).
    let origin: CGPoint
    let size: CGSize

    func local(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - origin.x, y: p.y - origin.y) }

    /// Show the Spotlight overlay only when the main command window isn't already open
    /// and there is something active (listening, thinking, working, confirm, decision, error, done).
    private var showsSpotlightMenu: Bool {
        if model.commandBoxShowing { return false }
        if model.confirm != nil || model.decision != nil || model.clarify != nil { return true }
        return model.visible && model.state != .idle
    }

    /// The choice menu grows downward from where the bar sits.
    private var menuDrop: CGFloat {
        model.decision.map { (SpotlightMetrics.menuHeight(options: $0.options.count) - SpotlightMetrics.height) / 2 } ?? 0
    }

    var body: some View {
        let pose = model.pose
        ZStack(alignment: .topLeading) {
            Color.clear
            if !model.ink.isEmpty { InkLayer(inks: model.ink, origin: origin, time: pose.time) }
            if let r = model.ripple {
                let k = max(0, (pose.time - r.time) / 0.6)
                Circle().stroke(Theme.Palette.ink.opacity(0.45), lineWidth: 1.5)
                    .frame(width: 24, height: 24)
                    .scaleEffect(0.4 + 1.2 * k)
                    .opacity(max(0, 0.7 * (1 - k)))
                    .position(local(r.point))
                    .allowsHitTesting(false)
            }
            if showsSpotlightMenu {
                PillContent(model: model, time: pose.time)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: PillFrameKey.self, value: g.frame(in: .named("overlay")))
                    })
                    .position(x: size.width * 0.5, y: max(76, min(140, size.height * 0.14)) + menuDrop)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.94)).combined(with: .offset(y: -10)),
                        removal: .opacity.combined(with: .scale(scale: 0.96)).combined(with: .offset(y: -6))
                    ))
            }
        }
        .animation(SpotlightMotion.summon, value: showsSpotlightMenu)
        .coordinateSpace(name: "overlay")
        .frame(width: size.width, height: size.height)
        .onPreferenceChange(PillFrameKey.self) { r in
            if showsSpotlightMenu && !r.isNull {
                model.pillRect = r.offsetBy(dx: origin.x, dy: origin.y)
            } else {
                model.pillRect = nil
            }
        }
        .onChange(of: showsSpotlightMenu) { _, showing in
            if !showing { model.pillRect = nil }
        }
        .accessibilityHidden(model.confirm == nil && model.decision == nil && model.clarify == nil)
    }
}

/// All ink on one screen, drawn in one canvas. Shapes are clipped to their
/// `clip` rects (the target app's windows); labels are not, so a label next
/// to a window edge stays readable.
struct InkLayer: View {
    let inks: [BuddyModel.Ink]
    let origin: CGPoint
    let time: Double

    var body: some View {
        Canvas { ctx, size in
            for ink in inks {
                var c = ctx
                c.opacity = ink.opacity(at: time)
                let r = ink.rect.offsetBy(dx: -origin.x, dy: -origin.y)
                if let clip = ink.clip, ink.shape != "label" {
                    var p = Path()
                    for w in clip { p.addRect(w.offsetBy(dx: -origin.x, dy: -origin.y)) }
                    c.clip(to: p)
                }
                switch ink.shape {
                case "circle":
                    c.stroke(Path(ellipseIn: r), with: .color(ink.color), lineWidth: 3)
                case "highlight":
                    let p = Path(roundedRect: r.insetBy(dx: -3, dy: -3), cornerRadius: 6)
                    c.fill(p, with: .color(ink.color.opacity(0.14)))
                    c.stroke(p, with: .color(ink.color), lineWidth: 2.5)
                case "arrow":
                    guard let e = ink.end else { continue }
                    Self.arrow(&c, from: r.origin, to: CGPoint(x: e.x - origin.x, y: e.y - origin.y), color: ink.color)
                case "label":
                    Self.label(&c, ink.text ?? "", near: r, size: size, color: ink.color)
                case "text":
                    c.draw(c.resolve(Text(ink.text ?? "").font(Theme.Typography.headline).foregroundColor(ink.color)),
                           at: CGPoint(x: r.midX, y: r.midY))
                default:  // rect (inspect)
                    c.stroke(Path(roundedRect: r, cornerRadius: 6), with: .color(ink.color),
                             style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                }
            }
        }
        .allowsHitTesting(false)
    }

    static func arrow(_ c: inout GraphicsContext, from a: CGPoint, to b: CGPoint, color: Color) {
        let angle = atan2(b.y - a.y, b.x - a.x), head: CGFloat = 14
        var line = Path()
        line.move(to: a)
        line.addLine(to: CGPoint(x: b.x - cos(angle) * head * 0.6, y: b.y - sin(angle) * head * 0.6))
        c.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        var tip = Path()
        tip.move(to: b)
        tip.addLine(to: CGPoint(x: b.x - cos(angle - .pi / 7) * head, y: b.y - sin(angle - .pi / 7) * head))
        tip.addLine(to: CGPoint(x: b.x - cos(angle + .pi / 7) * head, y: b.y - sin(angle + .pi / 7) * head))
        tip.closeSubpath()
        c.fill(tip, with: .color(color))
    }

    /// A bubble below the target (above it near the bottom edge), kept on screen.
    static func label(_ c: inout GraphicsContext, _ text: String, near r: CGRect, size: CGSize, color: Color) {
        guard !text.isEmpty else { return }
        let t = c.resolve(Text(text).font(Theme.Typography.headline).foregroundColor(.white))
        let m = t.measure(in: CGSize(width: 280, height: 60))
        let w = m.width + 20, h = m.height + 10
        let below = r.maxY + 10 + h < size.height
        let x = min(max(8, r.midX - w / 2), size.width - w - 8)
        let y = below ? r.maxY + 10 : r.minY - 10 - h
        let box = CGRect(x: x, y: y, width: w, height: h)
        c.fill(Path(roundedRect: box, cornerRadius: h / 2), with: .color(color))
        c.draw(t, in: box.insetBy(dx: 10, dy: 5))
    }
}

/// Unified Spotlight menu for the overlay: decision, confirm, voice, or status.
struct PillContent: View {
    @ObservedObject var model: BuddyModel
    let time: Double
    var body: some View {
        let mode: SpotlightMode = model.state == .listening ? .voice : .cursor
        Group {
            if let d = model.decision {
                DecisionPill(prompt: d.prompt, options: d.options, remaining: d.remaining(at: time),
                             total: d.total, hovering: d.hoverStart != nil, mode: mode,
                             micLevel: model.micLevel, time: time,
                             flashingOption: model.activeOptionFlash, highlighted: model.highlighted,
                             onChoose: { choice, source in model.flashAndAnswerDecision(choice, source: source) },
                             onCancel: { model.flashAndAnswerDecision(nil, source: .click) })
                    .onHover { model.hoverDecision($0) }
            } else if let c = model.confirm {
                ConfirmPill(summary: c.summary, remaining: c.remaining(at: time), total: c.total,
                            hovering: c.hoverStart != nil, mode: mode,
                            micLevel: model.micLevel, time: time,
                            cancelFlashing: model.cancelFlash,
                            confirmFlashing: model.confirmFlash,
                            onApprove: { model.flashAndAnswerConfirm(true, source: $0) },
                            onCancel: { model.flashAndAnswerConfirm(false, source: .click) })
                    .onHover { model.hoverConfirm($0) }
            } else if let q = model.clarify {
                SpotlightStatusMenuView(mode: mode, text: q.prompt,
                                        micLevel: model.micLevel, time: time,
                                        waveformActive: mode == .voice,
                                        shimmering: true,
                                        onStop: { model.answerClarify(nil, source: .click) })
                    .onHover { model.hoverClarify($0) }
            } else if model.state == .listening {
                SpotlightStatusMenuView(mode: .voice, text: model.labelText.isEmpty ? model.state.word : model.labelText,
                                        micLevel: model.micLevel, time: time,
                                        waveformActive: true,
                                        shimmering: true,
                                        onStop: { model.onStop?() })
            } else if model.state != .idle {
                SpotlightOrbView(status: SpotlightOrbStatus(buddyState: model.state),
                                 detail: model.labelText.isEmpty ? nil : model.labelText,
                                 micLevel: model.micLevel, time: time,
                                 onTap: { model.onStop?() })
            }
        }
        .animation(SpotlightMotion.morph, value: model.state)
        .animation(SpotlightMotion.morph, value: model.confirm?.id)
        .animation(SpotlightMotion.morph, value: model.decision?.id)
    }
}

/// Owns the overlay windows and steps the model at 60 Hz.
public final class OverlayController {
    public let model: BuddyModel
    /// The drawing layer: shapes, ink and the answer card (DrawOverlay.swift).
    public let drawing = DrawOverlayController()
    var panels: [OverlayPanel] = []
    var timer: Timer?
    var observer: NSObjectProtocol?

    public init(model: BuddyModel = BuddyModel()) {
        self.model = model
    }

    public func show() {
        drawing.show()
        rebuild()
        timer?.invalidate()
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.drawing.rebuild()
                self?.rebuild()
            }
        }
    }

    public func hide() {
        timer?.invalidate()
        timer = nil
        panels.forEach { $0.orderOut(nil) }
        OwnWindows.setTakingClicks([])
        drawing.hide()
    }

    /// Let the model see Colleo: include the overlay in screen capture.
    public func setVisibleToCapture(_ on: Bool) {
        visibleToCapture = on
        panels.forEach { $0.sharingType = on ? .readOnly : .none }
    }

    /// True when the user lets the model see Colleo: then anything on the
    /// menu can reach the model through a frame.
    public private(set) var visibleToCapture = false

    /// Window numbers to exclude from capture by id (belt and braces).
    public var windowNumbers: [Int] { panels.map(\.windowNumber) }

    func rebuild() {
        for p in panels {
            p.orderOut(nil)
            OwnWindows.set(p.windowNumber, ignoresMouseEvents: false)
        }
        panels = NSScreen.screens.map { screen in
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
            let p = OverlayPanel(screen: screen, displayID: id)
            p.model = model
            let b = CGDisplayBounds(id)
            let host = NSHostingView(rootView: OverlayRootView(model: model, origin: b.origin, size: b.size).exactPlaces())
            p.contentView = host
            p.orderFrontRegardless()
            OwnWindows.set(p.windowNumber, ignoresMouseEvents: p.ignoresMouseEvents)
            return p
        }
    }

    func step() {
        let pointer = Displays.pointer
        model.advance(pointer: pointer)
        drawing.step(pointer: pointer, now: model.pose.time)
        // Clicks pass through except over the Spotlight menu.
        let pill = model.pillRect?.insetBy(dx: -2, dy: -2)
        OwnWindows.setTakingClicks(pill.map { [$0] } ?? [])
        let overPill = pill?.contains(pointer) ?? false
        for p in panels where p.ignoresMouseEvents == overPill {
            p.ignoresMouseEvents = !overPill
        }
    }
}
