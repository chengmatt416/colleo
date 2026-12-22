import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ColleoCore

/// Where OS events go.
public enum PostTarget: Hashable, Sendable {
    /// The HID event stream (drive mode): moves the real pointer.
    case system
    /// One process (background mode): the real pointer does not move.
    case process(pid_t)
}

public protocol EventPoster: AnyObject {
    func post(_ e: OSEvent, to target: PostTarget) throws
}

public enum PostError: Error, CustomStringConvertible, Equatable {
    case createFailed(String)
    case noPostAccess
    public var description: String {
        switch self {
        case .createFailed(let k): return "could not create \(k) event"
        case .noPostAccess: return "no permission to post events (Accessibility)"
        }
    }
}

/// Records events instead of posting them (dry-run and tests).
public final class RecordingPoster: EventPoster {
    public private(set) var log: [(OSEvent, PostTarget)] = []
    public init() {}
    public func post(_ e: OSEvent, to target: PostTarget) throws { log.append((e, target)) }
    public func clear() { log.removeAll() }
}

/// Builds CGEvents tagged with `Colleo.eventTag` (or another mark) and posts them.
public final class CGEventPoster: EventPoster {
    let source: CGEventSource?
    let mark: Int64
    /// Last position we sent to each target, used for button events without coordinates.
    var lastPoint: [PostTarget: CGPoint] = [:]

    public init(mark: Int64 = Colleo.eventTag) {
        self.mark = mark
        source = CGEventSource(stateID: .privateState)
        source?.userData = mark
        // Let our events through right after real user input.
        source?.localEventsSuppressionInterval = 0
    }

    public static var canPost: Bool { CGPreflightPostEventAccess() }

    /// kCGMouseEventWindowUnderMousePointer(ThatCanHandleThisEvent).
    static let windowUnderPointer = CGEventField(rawValue: 91)!
    static let windowThatCanHandle = CGEventField(rawValue: 92)!

    /// The target app's on-screen window under `p`, else its frontmost normal window.
    public static func windowID(pid: pid_t, at p: CGPoint) -> CGWindowID? { window(pid: pid, at: p)?.id }

    struct Window { let id: CGWindowID; let frame: CGRect }

    static func window(pid: pid_t, at p: CGPoint) -> Window? {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        var fallback: Window?
        for w in info {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid, let layer = w[kCGWindowLayer as String] as? Int, (0..<20).contains(layer),  // floating palettes and panels too
                let id = w[kCGWindowNumber as String] as? CGWindowID,
                let b = w[kCGWindowBounds as String] as? [String: CGFloat]
            else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if r.contains(p) { return Window(id: id, frame: r) }
            if fallback == nil, layer == 0 { fallback = Window(id: id, frame: r) }
        }
        return fallback
    }

    /// Where in its window an event happened. AppKit reads a click's place
    /// from this, not from the global point, when it did not come through the
    /// window server. Not in the SDK: without it the event goes as before.
    private static let setWindowLocation: (@convention(c) (CGEvent, CGPoint) -> Void)? =
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation")
            .map { unsafeBitCast($0, to: (@convention(c) (CGEvent, CGPoint) -> Void).self) }

    /// A mouse event for one window of a process. It skips the window
    /// server's hit test, so it must name the window itself: a plain CGEvent
    /// arrives with window 0 (seen on macOS 27) and no view ever gets it.
    static func windowEvent(_ type: CGEventType, at p: CGPoint, in w: Window, button: CGMouseButton) -> CGEvent? {
        guard let setWindowLocation, let kind = NSEvent.EventType(rawValue: UInt(type.rawValue)),
              let ev = NSEvent.mouseEvent(with: kind, location: NSPoint(x: p.x - w.frame.minX, y: w.frame.maxY - p.y), modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(w.id), context: nil,
                                          eventNumber: 0, clickCount: 1, pressure: 1)?.cgEvent else { return nil }
        ev.location = p
        setWindowLocation(ev, CGPoint(x: p.x - w.frame.minX, y: p.y - w.frame.minY))
        ev.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button.rawValue))
        return ev
    }

    func tag(_ ev: CGEvent, flags: UInt64) {
        ev.setIntegerValueField(.eventSourceUserData, value: mark)
        ev.flags = CGEventFlags(rawValue: flags)
    }

    func deliver(_ ev: CGEvent, _ target: PostTarget) {
        switch target {
        case .system: ev.post(tap: .cghidEventTap)
        case .process(let pid): ev.postToPid(pid)
        }
    }

    func mouseTypes(_ b: MouseButton) -> (down: CGEventType, up: CGEventType, drag: CGEventType, cg: CGMouseButton) {
        switch b {
        case .left: return (.leftMouseDown, .leftMouseUp, .leftMouseDragged, .left)
        case .right: return (.rightMouseDown, .rightMouseUp, .rightMouseDragged, .right)
        case .middle: return (.otherMouseDown, .otherMouseUp, .otherMouseDragged, .center)
        }
    }

    func currentPoint(_ target: PostTarget) -> CGPoint {
        if let p = lastPoint[target] { return p }
        return CGEvent(source: nil)?.location ?? .zero
    }

    private var downStrokes: [String: KeyStroke] = [:]
    /// The window a button went down in, per process: a drag belongs to it,
    /// and looking windows up for every point would slow a stroke down.
    private var downWindow: [pid_t: Window] = [:]
    /// When the last sleep was due to end: the time posting takes counts
    /// against the next sleep, so a stroke keeps its speed.
    private var due: UInt64 = 0
    private var penNear = false
    static let penDevice: Int64 = 0x0F

    private func sleep(ms: Int) {
        guard ms > 0 else { return }
        let now = DispatchTime.now().uptimeNanoseconds, span = UInt64(ms) * 1_000_000
        let from = now > due && now - due < 20_000_000 ? due : now
        due = from + span
        if due > now { usleep(useconds_t((due - now) / 1000)) }
    }

    /// A pen comes near before its first point and leaves after its last, as
    /// a tablet driver reports it: apps pick pressure up from that.
    private func pen(near: Bool, _ target: PostTarget) {
        guard near != penNear, let ev = CGEvent(source: source) else { return }
        penNear = near
        ev.type = .tabletProximity
        ev.setIntegerValueField(.tabletProximityEventEnterProximity, value: near ? 1 : 0)
        ev.setIntegerValueField(.tabletProximityEventDeviceID, value: Self.penDevice)
        ev.setIntegerValueField(.tabletProximityEventPointerType, value: 1)  // a pen tip
        ev.setIntegerValueField(.tabletProximityEventCapabilityMask, value: 0x0407)  // device id, x, y, pressure
        tag(ev, flags: 0)
        deliver(ev, target)
    }

    public func post(_ e: OSEvent, to target: PostTarget) throws {
        let point = (e.x != nil && e.y != nil) ? CGPoint(x: e.x!, y: e.y!) : currentPoint(target)
        switch e.kind {
        case .sleep:
            sleep(ms: e.ms)
        case .mouseMove, .mouseDown, .mouseUp, .mouseDrag:
            let t = mouseTypes(e.button)
            let type: CGEventType
            switch e.kind {
            case .mouseMove: type = .mouseMoved
            case .mouseDown: type = t.down
            case .mouseUp: type = t.up
            default: type = t.drag
            }
            var window: Window?
            if case .process(let pid) = target {
                let dragging = e.kind == .mouseDrag || e.kind == .mouseUp
                window = (dragging ? downWindow[pid] : nil) ?? Self.window(pid: pid, at: point)
                if e.kind == .mouseDown { downWindow[pid] = window }
                if e.kind == .mouseUp { downWindow[pid] = nil }
            }
            guard let ev = window.flatMap({ Self.windowEvent(type, at: point, in: $0, button: t.cg) })
                ?? CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: t.cg) else {
                throw PostError.createFailed(e.kind.rawValue)
            }
            if e.kind == .mouseDown || e.kind == .mouseUp {
                ev.setIntegerValueField(.mouseEventClickState, value: Int64(e.clickState))
            }
            if let p = e.pressure {
                pen(near: true, target)
                ev.setDoubleValueField(.mouseEventPressure, value: p)
                ev.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletPoint.rawValue))
                ev.setDoubleValueField(.tabletEventPointPressure, value: p)
                ev.setIntegerValueField(.tabletEventDeviceID, value: Self.penDevice)
            }
            if let wid = window?.id {
                // Events posted to a process skip the window server's hit test;
                // without a window number AppKit cannot route the click.
                ev.setIntegerValueField(Self.windowUnderPointer, value: Int64(wid))
                ev.setIntegerValueField(Self.windowThatCanHandle, value: Int64(wid))
            }
            tag(ev, flags: e.flags)
            deliver(ev, target)
            lastPoint[target] = point
            if e.kind == .mouseUp { pen(near: false, target) }
        case .keyDown, .keyUp:
            // Character keys follow the user's layout (AZERTY code 0 is "q").
            guard let key = e.key, let stroke = downStrokes[key] ?? KeyboardLayout.shared.resolveStroke(key),
                let ev = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(stroke.code), keyDown: e.kind == .keyDown)
            else { throw PostError.createFailed(e.kind.rawValue) }
            tag(ev, flags: e.flags | stroke.flags)
            deliver(ev, target)
            downStrokes[key] = e.kind == .keyDown ? stroke : nil
        case .unicode:
            let units = Array((e.text ?? "").utf16)
            for down in [true, false] {
                guard let ev = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else {
                    throw PostError.createFailed("unicode")
                }
                units.withUnsafeBufferPointer { ev.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress) }
                tag(ev, flags: e.flags)
                deliver(ev, target)
            }
        case .scroll:
            guard let ev = CGEvent(scrollWheelEvent2Source: source, units: e.pixels ? .pixel : .line, wheelCount: 2, wheel1: Int32(e.dy), wheel2: Int32(e.dx), wheel3: 0) else {
                throw PostError.createFailed("scroll")
            }
            ev.location = point
            tag(ev, flags: e.flags)
            deliver(ev, target)
        }
    }
}
