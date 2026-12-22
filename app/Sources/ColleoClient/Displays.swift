import AppKit
import CoreGraphics
import ColleoCore
import os

public enum Displays {
    /// Displays the user set aside (Settings > Screens): agents never act on,
    /// look at or put a window on them. Read on the capture and input queues too.
    public static var reserved: Set<CGDirectDisplayID> {
        get { aside.withLock { $0.reserved } }
        set {
            let changed = aside.withLock { s in
                defer { s.reserved = newValue }
                return s.reserved != newValue
            }
            if changed { NotificationCenter.default.post(name: reservedChanged, object: nil) }
        }
    }
    /// Where agents work when the user is on a display set aside.
    public static var shared: CGDirectDisplayID? {
        get { aside.withLock { $0.shared } }
        set { aside.withLock { $0.shared = newValue } }
    }
    static let reservedChanged = Notification.Name("ai.colleo.reservedDisplays")
    private struct Aside { var reserved: Set<CGDirectDisplayID> = [], shared: CGDirectDisplayID? }
    private static let aside = OSAllocatedUnfairLock(initialState: Aside())

    static let reservedRefusal = "user_screen: the user keeps that screen for themselves. Work in a window on another screen, or ask them to move this one."

    static func isReserved(_ p: CGPoint) -> Bool {
        !reserved.isEmpty && containing(p).map { reserved.contains($0.id) } ?? false
    }

    /// The app's frontmost window is on a display set aside.
    static func isReserved(pid: pid_t) -> Bool {
        guard !reserved.isEmpty, let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let w = PiPFeed.pick(info, pid: pid) else { return false }
        return isReserved(CGPoint(x: w.frame.midX, y: w.frame.midY))
    }

    /// Windows of an app an agent just started leave the displays set aside.
    static func clear(pid: pid_t, tries: Int = 8) {
        guard !reserved.isEmpty, tries > 0, let to = shared.flatMap({ screen(for: $0) }) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard isReserved(pid: pid) else { return clear(pid: pid, tries: tries - 1) }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.5)
            var list: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &list) == .success, let windows = list as? [AXUIElement] else { return }
            let mainH = CGDisplayBounds(CGMainDisplayID()).height
            for (i, w) in windows.enumerated() {
                var p = CGPoint(x: to.visibleFrame.minX + 40 + CGFloat(i) * 24, y: mainH - to.visibleFrame.maxY + 40 + CGFloat(i) * 24)
                if let v = AXValueCreate(.cgPoint, &p) { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, v) }
            }
        }
    }

    /// Active displays in Quartz global points, main display first.
    public static func all() -> [DisplayGeometry] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        let main = CGMainDisplayID()
        return ids.sorted { a, _ in a == main }.map(geometry(for:))
    }

    public static func geometry(for id: CGDirectDisplayID) -> DisplayGeometry {
        let b = CGDisplayBounds(id)
        var scale = 1.0
        if let mode = CGDisplayCopyDisplayMode(id), mode.width > 0 {
            scale = Double(mode.pixelWidth) / Double(mode.width)
        }
        return DisplayGeometry(id: id, x: b.origin.x, y: b.origin.y, widthPt: b.width, heightPt: b.height, scale: scale)
    }

    public static var main: DisplayGeometry { geometry(for: CGMainDisplayID()) }

    public static func containing(_ p: CGPoint) -> DisplayGeometry? { all().first { $0.contains(p.x, p.y) } }

    /// Mapping for a frame of the given display, with the default long-edge cap.
    public static func mapping(for d: DisplayGeometry, maxEdge: Int = 1280) -> Mapping {
        let (w, h) = Mapping.frameSize(widthPt: d.widthPt, heightPt: d.heightPt, scale: d.scale, maxEdge: maxEdge)
        return Mapping(shotW: w, shotH: h, display: d)
    }

    public static func info(_ d: DisplayGeometry) -> DisplayInfo {
        DisplayInfo(id: d.id, widthPt: d.widthPt, heightPt: d.heightPt, scale: d.scale, originX: d.x, originY: d.y)
    }

    /// The NSScreen for a display id.
    public static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }

    /// Quartz global (top-left origin) -> AppKit global (bottom-left of the main screen).
    public static func toAppKit(_ p: CGPoint) -> CGPoint {
        let mainH = CGDisplayBounds(CGMainDisplayID()).height
        return CGPoint(x: p.x, y: mainH - p.y)
    }

    public static var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }
}
