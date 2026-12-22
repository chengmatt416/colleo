import AppKit
import Combine
import ColleoClient
import ColleoCore
import SwiftUI

/// The live preview while Colleo works in a window behind the user's own:
/// small in the corner, larger on a click, with Take over and Hand back.
@MainActor
final class PiPWindow {
    static let originKey = "pipOrigin"
    static let small = CGSize(width: 300, height: 220)
    private let state: AppState
    let feed = PiPFeed()
    private var panel: NSPanel?
    private var watch: AnyCancellable?
    private var frontWatch: NSObjectProtocol?
    private(set) var expanded = false

    init(state: AppState) {
        self.state = state
        watch = state.objectWillChange.receive(on: DispatchQueue.main)
            .throttle(for: .milliseconds(80), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
        frontWatch = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
    }

    /// Whether the preview belongs on screen.
    static func wanted(on: Bool, background: Bool, working: Bool, handsOn: Bool, dismissed: Bool,
                       agentPID: pid_t?, frontPID: pid_t?) -> Bool {
        guard on, background, working, !dismissed, let agentPID else { return false }
        // The user can see that window already, unless they took it over: then
        // Hand back must stay in reach.
        return handsOn || agentPID != frontPID
    }

    func update() {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let show = Self.wanted(on: state.showPreview && state.screens.screens(.wall).isEmpty, background: state.session?.activeMode == .background,
                               working: state.current?.state == "active", handsOn: state.previewHandsOn,
                               dismissed: state.previewDismissed, agentPID: state.agentPID, frontPID: front)
        guard show, let pid = state.agentPID else {
            close()
            return
        }
        feed.show(pid: pid)
        let p = panel ?? make()
        panel = p
        if !p.isVisible {
            place(p)
            p.orderFrontRegardless()
        }
    }

    private func close() {
        guard panel?.isVisible == true || feed.pid != nil else { return }
        panel?.orderOut(nil)
        expanded = false
        feed.large = false
        feed.stop()
    }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.small), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityLabel("Colleo live preview")
        p.contentView = NSHostingView(rootView: PiPHost(state: state, feed: feed, window: self))
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { [weak self, weak p] _ in
            MainActor.assumeIsolated {
                guard let self, let p, !self.expanded else { return }
                self.state.defaults.set([Double(p.frame.maxX), Double(p.frame.minY)], forKey: Self.originKey)
            }
        }
        return p
    }

    static func size(expanded: Bool, window: CGRect?, screen: CGRect) -> CGSize {
        guard expanded else { return small }
        let ratio = window.map { $0.height / max(1, $0.width) } ?? 0.66
        let w = min(screen.width * 0.62, (screen.height * 0.72 - 44) / ratio)
        return CGSize(width: max(480, w), height: max(320, w * ratio + 44))
    }

    private func place(_ p: NSPanel) {
        let screen = (p.isVisible && !state.screens.isMine(p.screen) ? p.screen : nil) ?? state.screens.shared
        guard let area = screen?.visibleFrame else { return }
        let size = Self.size(expanded: expanded, window: feed.window, screen: area)
        var corner = CGPoint(x: area.maxX - 18, y: area.minY + 18)  // the preview's lower right
        if let c = state.defaults.array(forKey: Self.originKey) as? [Double], c.count == 2,
           state.screens.plan.reserved.isEmpty || area.contains(CGPoint(x: c[0] - 1, y: c[1] + 1)) { corner = CGPoint(x: c[0], y: c[1]) }
        var frame = expanded
            ? CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
            : CGRect(x: corner.x - size.width, y: corner.y, width: size.width, height: size.height)
        frame.origin.x = min(max(frame.minX, area.minX), area.maxX - size.width)
        frame.origin.y = min(max(frame.minY, area.minY), area.maxY - size.height)
        p.setFrame(frame, display: true, animate: p.isVisible && !Theme.Motion.reduce)
    }

    func toggleSize() {
        guard let p = panel else { return }
        expanded.toggle()
        feed.large = expanded
        place(p)
        state.objectWillChange.send()
    }

    /// The real window comes to the front, the agent waits.
    func takeOver() {
        if expanded { toggleSize() }
        state.takePreviewWindow()
    }
}

private struct PiPHost: View {
    @ObservedObject var state: AppState
    @ObservedObject var feed: PiPFeed
    let window: PiPWindow

    var body: some View {
        GeometryReader { geo in
            PiPSurfaceCardView(
                surface: snapshot, cardSize: geo.size, feed: feed, expanded: window.expanded, handsOn: state.previewHandsOn,
                onPauseToggle: { state.runState.paused ? state.resumeTask() : state.pauseTask() },
                onTakeOver: { state.previewHandsOn ? state.handBack() : window.takeOver() },
                onNudge: { state.ask($0) },
                onExpand: { window.toggleSize() },
                onClose: { state.previewDismissed = true })
        }
    }

    private var snapshot: PiPSurfaceSnapshot {
        let app = state.agentPID.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "Colleo"
        var ghost: CGPoint?
        if let c = state.agentCursor, let w = feed.window, w.contains(c) {
            ghost = CGPoint(x: (c.x - w.minX) / w.width, y: (c.y - w.minY) / w.height)
        }
        return PiPSurfaceSnapshot(
            id: "agent", appName: app,
            state: state.previewHandsOn ? "YOUR_TURN" : state.runState.paused ? "PAUSED" : "WORKING",
            intentText: state.current?.steps.last?.text ?? "", ghostCursorNormalized: ghost,
            redactionRectsNormalized: feed.secure, isPaused: state.runState.paused)
    }
}
