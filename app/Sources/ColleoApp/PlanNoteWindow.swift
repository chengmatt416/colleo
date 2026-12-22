import AppKit
import Combine
import ColleoClient
import ColleoCore
import SwiftUI

/// The sticky note at the top right while planned work runs. It only shows
/// progress: clicks go to whatever is under it.
@MainActor
final class PlanNoteWindow {
    private let state: AppState
    private var panel: NSPanel?
    private var watch: AnyCancellable?
    /// It appeared, moved or left: the dialogue makes room for it.
    var changed: (CGRect?) -> Void = { _ in }

    init(state: AppState) {
        self.state = state
        watch = state.$plan.map { _ in () }
            .merge(with: state.$showPlanNote.map { _ in () }, state.$runState.map { _ in () },
                   state.team.$now.map { _ in () }, state.screens.objectWillChange.map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in MainActor.assumeIsolated { self?.update() } }
    }

    static func shows(_ p: PlanUpdated?, on: Bool) -> Bool {
        guard on, let p, p.steps.count > 2 else { return false }  // for big work only
        // A proposal dropped in review never became work to follow.
        return p.underWay || (p.over && p.steps.contains { $0.status != "pending" })
    }

    private func update() {
        let project = state.showPlanNote ? state.team.followed : nil
        guard project != nil || Self.shows(state.plan, on: state.showPlanNote) else {
            if panel?.isVisible == true {
                panel?.orderOut(nil)
                changed(nil)
            }
            return
        }
        let w = panel ?? make()
        panel = w
        let host = NSHostingView(rootView: project.map { AnyView(ProjectNoteView(team: state.team, project: $0)) }
            ?? AnyView(PlanNoteView(plan: state.plan!, paused: state.runState.paused)))
        let size = host.fittingSize
        w.contentView = host
        if let area = state.screens.shared?.visibleFrame {
            w.setFrame(Self.place(size, in: area), display: true)
        }
        if !w.isVisible { w.orderFrontRegardless() }
        changed(w.frame)
    }

    static func place(_ size: CGSize, in area: CGRect) -> CGRect {
        CGRect(x: area.maxX - size.width, y: area.maxY - size.height, width: size.width, height: size.height)
    }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityLabel("Colleo plan progress")
        return p
    }
}
