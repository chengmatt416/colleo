import Carbon
import CoreGraphics
import Foundation
import ColleoCore

/// The user's own mouse and keyboard, from their phone. What it posts is
/// marked apart from what the agent posts, so the Mac takes it for the user:
/// an agent that has the pointer pauses, and Colleo's own windows answer.
///
/// Places are fractions of the picture the phone shows. Main thread only.
public final class RemoteHands {
    public static let mark: Int64 = 0x05C7_D1FD
    static let buttons: [Int: MouseButton] = [0: .left, 1: .right, 2: .middle]

    let poster: EventPoster
    /// The part of the screen the phone's picture shows.
    let area: () -> DisplayGeometry?
    /// Typed text arrives as finished characters; an input method for Chinese
    /// or Japanese would take them for its own keys. True while it must rest.
    let plain: (Bool) -> Void
    private var keys: [String] = []
    private var held: [MouseButton] = []
    private var point: CGPoint?

    public init(poster: EventPoster = CGEventPoster(mark: RemoteHands.mark), plain: @escaping (Bool) -> Void = LatinInput().use,
                area: @escaping () -> DisplayGeometry?) {
        self.poster = poster
        self.plain = plain
        self.area = area
    }

    /// The login window takes no input from here, and shows nothing.
    static var screenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    private var flags: UInt64 { Keys.flags(for: keys.filter(Keys.isModifier)) }

    private func post(_ e: OSEvent) { try? poster.post(e, to: .system) }

    private func place(_ x: JSONValue, _ y: JSONValue) -> CGPoint? {
        guard let a = area(), let x = x.double, let y = y.double, x.isFinite, y.isFinite else { return nil }
        // The last point of a screen, not the first one of the next.
        return CGPoint(x: a.x + min(max(x, 0), 1) * max(0, a.widthPt - 1), y: a.y + min(max(y, 0), 1) * max(0, a.heightPt - 1))
    }

    private func move(to p: CGPoint) {
        point = p
        post(OSEvent(held.isEmpty ? .mouseMove : .mouseDrag, x: p.x, y: p.y, button: held.first ?? .left, flags: flags))
    }

    /// `["m", x, y]` move, `["d" | "u", button, x, y, clicks]`, `["s", x, y, dx, dy]` scroll in points,
    /// `["k", key, 1 | 0]`, `["t", text]`. Anything else is left out.
    public func play(_ events: [[JSONValue]]) {
        for e in events {
            switch (e.first?.string, e.count) {
            case ("m", 3):
                if let p = place(e[1], e[2]) { move(to: p) }
            case ("d", 5):
                guard let b = e[1].int.flatMap({ Self.buttons[$0] }), !held.contains(b), let p = place(e[2], e[3]) else { continue }
                if point != p { move(to: p) }
                held.append(b)
                post(OSEvent(.mouseDown, x: p.x, y: p.y, button: b, clickState: min(3, max(1, e[4].int ?? 1)), flags: flags))
            case ("u", 5):
                guard let b = e[1].int.flatMap({ Self.buttons[$0] }), held.contains(b), let p = place(e[2], e[3]) else { continue }
                if point != p { move(to: p) }
                held.removeAll { $0 == b }
                post(OSEvent(.mouseUp, x: p.x, y: p.y, button: b, clickState: min(3, max(1, e[4].int ?? 1)), flags: flags))
            case ("s", 5):
                guard let p = place(e[1], e[2]), let dx = e[3].double, let dy = e[4].double, abs(dx) < 5000, abs(dy) < 5000 else { continue }
                if point != p { move(to: p) }
                post(OSEvent(.scroll, x: p.x, y: p.y, flags: flags, dx: Int(dx.rounded()), dy: Int(dy.rounded()), pixels: true))
            case ("k", 3):
                guard let key = e[1].string.flatMap(Keys.normalize) else { continue }
                press(key, down: e[2].int == 1)
            case ("t", 2):
                if let t = e[1].string { type(String(t.prefix(4000))) }
            default: continue
            }
        }
    }

    private func press(_ key: String, down: Bool) {
        if key.count == 1 { plain(false) }  // a real key: the user's input method is wanted
        if down {
            if !keys.contains(key) { keys.append(key) }  // again while held: a repeat
            post(OSEvent(.keyDown, key: key, flags: flags))
        } else if let i = keys.firstIndex(of: key) {
            keys.remove(at: i)
            post(OSEvent(.keyUp, key: key, flags: flags))
        }
    }

    private func type(_ text: String) {
        plain(true)
        for (i, line) in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").enumerated() {
            if i > 0 { for k in [OSEvent.Kind.keyDown, .keyUp] { post(OSEvent(k, key: "return")) } }
            var chunk = ""
            for c in line {
                if chunk.utf16.count + c.utf16.count > 20 { post(OSEvent(.unicode, text: chunk)); chunk = "" }
                chunk.append(c)
            }
            if !chunk.isEmpty { post(OSEvent(.unicode, text: chunk)) }
        }
    }

    /// Nothing stays pressed when the phone is gone.
    public func release() {
        for b in held { post(OSEvent(.mouseUp, x: point.map { Double($0.x) }, y: point.map { Double($0.y) }, button: b)) }
        held = []
        for k in keys.reversed() {
            keys.removeLast()
            post(OSEvent(.keyUp, key: k, flags: flags))
        }
        plain(false)
    }
}

/// Puts the plain keyboard in place of an input method, and the input method back.
public final class LatinInput {
    private var was: TISInputSource?
    public init() {}

    public func use(_ on: Bool) {
        if !on {
            if let was { TISSelectInputSource(was) }
            was = nil
            return
        }
        guard was == nil, let now = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let kind = TISGetInputSourceProperty(now, kTISPropertyInputSourceType),
              Unmanaged<CFString>.fromOpaque(kind).takeUnretainedValue() as String != kTISTypeKeyboardLayout as String,
              let latin = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              TISSelectInputSource(latin) == noErr else { return }
        was = now
        usleep(60_000)  // the app in front hears of it a moment later
    }
}
