import AppKit
import ColleoCore
import SwiftUI

/// Says on the Mac that a phone has the mouse and keyboard, with a way to end it.
@MainActor final class HandsPill {
    private var panel: NSPanel?
    nonisolated init() {}

    func show(_ name: String?, stop: @escaping () -> Void) {
        panel?.orderOut(nil)
        panel = nil
        guard let name else { return }
        let view = NSHostingView(rootView: HandsPillView(name: name, stop: stop))
        let size = view.fittingSize
        guard let screen = NSScreen.main?.visibleFrame else { return }
        let p = NSPanel(contentRect: NSRect(x: screen.midX - size.width / 2, y: screen.minY + 14, width: size.width, height: size.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityLabel("\(name) controls this Mac")
        p.contentView = view
        p.orderFrontRegardless()
        panel = p
    }
}

struct HandsPillView: View {
    let name: String
    let stop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: name == "iPad" ? "ipad" : "iphone").font(.system(size: 14, weight: .medium)).accessibilityHidden(true)
            Text("\(name) controls this Mac").font(.system(size: 13, weight: .medium)).fixedSize()
            Button("Stop", action: stop).buttonStyle(OBSecondaryButton())
        }
        .foregroundStyle(OB.ink)
        .padding(.leading, 16).padding(.trailing, 7).padding(.vertical, 7)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(OB.ink.opacity(0.12)))
        .padding(12)
    }
}
