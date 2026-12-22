import AppKit
import Carbon
import Foundation
import ColleoCore
import SwiftUI

/// Native macOS full-screen translucent input shield for Temporary Main Screen Lockdown (Section 3.2).
/// Leaves the configured emergency abort chord permanently unblocked and detects
/// Secure Event Input / system security dialogs to auto-abort and restore control cleanly.
public final class LockdownShieldController {
    public struct SavedState: Equatable, Sendable {
        public var frontmostBundleID: String
        public var frontmostPID: pid_t?
        public var cursorLocation: CGPoint
    }

    private var shieldPanels: [NSPanel] = []
    private var lastEscapeTime: Double = 0
    public private(set) var isActive: Bool = false
    public private(set) var savedState: SavedState?
    public var onAbort: ((String) -> Void)?

    public init() {}

    public func captureForeground() -> SavedState {
        let front = NSWorkspace.shared.frontmostApplication
        let loc = CGEvent(source: nil)?.location ?? .zero
        let s = SavedState(frontmostBundleID: front?.bundleIdentifier ?? "",
                           frontmostPID: front?.processIdentifier,
                           cursorLocation: loc)
        savedState = s
        return s
    }

    public func isSystemSecurityInterrupt(securityAgents: Set<String>) -> Bool {
        if IsSecureEventInputEnabled() { return true }
        if let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           securityAgents.contains(frontID)
        {
            return true
        }
        return false
    }

    /// Evaluates the unblockable emergency abort chord (`double_escape`).
    public func handleKeyForAbort(keyCode: UInt16, now: Double, windowMs: Int) -> Bool {
        guard keyCode == 53 else { return false }
        let deltaMs = (now - lastEscapeTime) * 1000.0
        lastEscapeTime = now
        if deltaMs > 0 && deltaMs <= Double(windowMs) {
            lastEscapeTime = 0
            onAbort?("EMERGENCY_ABORT_CHORD")
            return true
        }
        return false
    }

    public func engage(targetApp: String, abortChordLabel: String) {
        guard !isActive else { return }
        isActive = true
        shieldPanels = NSScreen.screens.map { screen in
            let p = NSPanel(contentRect: screen.frame,
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.level = .screenSaver
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = false
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView: LockdownBannerView(targetApp: targetApp, abortLabel: abortChordLabel))
            p.orderFrontRegardless()
            return p
        }
    }

    public func release(restoreCursor: Bool = true) {
        guard isActive else { return }
        isActive = false
        shieldPanels.forEach { $0.orderOut(nil) }
        shieldPanels.removeAll()
        if let saved = savedState {
            if let pid = saved.frontmostPID, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
                app.activate()
            }
            if restoreCursor {
                CGWarpMouseCursorPosition(saved.cursorLocation)
            }
        }
        savedState = nil
    }
}

private struct LockdownBannerView: View {
    let targetApp: String
    let abortLabel: String

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.08).ignoresSafeArea()
            Text("Lockdown active (\(targetApp)) — press \(abortLabel) to cancel")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.Palette.ink)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .spotlightGlass(Capsule(style: .continuous), emphasized: true)
                .padding(.top, 24)
        }
    }
}
