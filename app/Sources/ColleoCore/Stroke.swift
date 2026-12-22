import Foundation

/// One `drag` line that follows a whole path: a pen stroke or an item moved
/// along a way. Same grammar and geometry as `strokes.py`; the brain expands
/// shapes (circle, arc, bezier) to points before a line gets here.
public struct StrokeSpec: Equatable, Sendable {
    public enum Ease: String, Sendable { case none, `in`, out, both }
    public struct Point: Equatable, Sendable {
        public var x: Int, y: Int
        public init(_ x: Int, _ y: Int) { self.x = x; self.y = y }
    }

    public var points: [Point]
    public var smooth: Bool?
    public var close = false
    public var speed = StrokeSpec.speeds["normal"]!
    public var ease: Ease?
    public var wobble = 0.0
    /// 0...100, spread evenly along the stroke; empty: no pen, a plain mouse.
    public var pressure: [Int] = []
    public var pauseMs = 0
    public var button: MouseButton = .left

    public init(points: [Point]) { self.points = points }

    public static let maxPoints = 64
    public static let speeds: [String: Double] = ["slow": 350, "normal": 900, "fast": 2400]
    static let minDuration = 0.12
    static let maxDuration = 8.0
    static let tickMs = 8

    /// Where the button goes down and up.
    public var start: Point { points[0] }
    public var end: Point { close ? points[0] : points[points.count - 1] }

    /// `drag X1 Y1 X2 Y2`, the plain command; a note after it, "(button ...)",
    /// is skipped as it always was.
    static func isPlain(_ tokens: [String]) -> Bool {
        tokens.count >= 4 && tokens.prefix(4).allSatisfy(CommandParser.isNumber) && (tokens.count == 4 || tokens[4].hasPrefix("("))
    }

    enum Parsed { case spec(StrokeSpec), bad(String) }

    static func parse(_ tokens: [String]) -> Parsed {
        let count = tokens.prefix(while: CommandParser.isNumber).count
        guard count >= 4, count % 2 == 0, let n = CommandParser.nums(tokens, count) else {
            return .bad("drag needs X1 Y1 X2 Y2, then more X Y pairs")
        }
        guard count <= 2 * maxPoints else { return .bad("drag takes at most \(maxPoints) points") }
        var s = StrokeSpec(points: stride(from: 0, to: count, by: 2).map { Point(n[$0], n[$0 + 1]) })
        guard s.points.contains(where: { $0 != s.points[0] }) else { return .bad("drag needs two different points") }
        for token in tokens.dropFirst(count) {
            let word = token.lowercased()
            switch word {
            case "smooth": s.smooth = true; continue
            case "straight": s.smooth = false; continue
            case "close", "closed": s.close = true; continue
            default: break
            }
            let pair = word.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2 else { return .bad("unknown drag option '\(token)'") }
            let value = pair[1]
            let number = CommandParser.isNumber(value) ? Double(value) : nil
            switch pair[0] {
            case "speed":
                guard let v = speeds[value] ?? number, (50...6000).contains(v) else { return .bad("speed is slow, normal, fast or 50-6000") }
                s.speed = v
            case "ease":
                guard let e = Ease(rawValue: value) else { return .bad("ease is none, in, out or both") }
                s.ease = e
            case "wobble":
                guard let v = number, (0...8).contains(v) else { return .bad("wobble is 0-8") }
                s.wobble = v
            case "pressure":
                let parts = value.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
                guard (1...8).contains(parts.count), parts.allSatisfy({ $0.map { (0...100).contains($0) } ?? false }) else {
                    return .bad("pressure is 0-100, or 2-8 such values joined by -")
                }
                s.pressure = parts.compactMap { $0 }
            case "pause":
                guard let v = Int(value), (0...3000).contains(v) else { return .bad("pause is 0-3000 ms") }
                s.pauseMs = v
            case "button":
                guard let b = MouseButton(rawValue: value) else { return .bad("button is left, right or middle") }
                s.button = b
            default:
                return .bad("unknown drag option '\(token)'")
            }
        }
        return .spec(s)
    }

    // MARK: - Geometry

    public struct Sample: Equatable, Sendable {
        public var x: Double, y: Double
        public var pressure: Double?
    }

    typealias P = (x: Double, y: Double)

    static func distance(_ a: P, _ b: P) -> Double { hypot(a.x - b.x, a.y - b.y) }

    /// A centripetal Catmull-Rom curve through every point.
    static func curve(_ input: [P], closed: Bool, perSegment: Int = 16) -> [P] {
        var p: [P] = []
        for q in input where p.last.map({ $0 != q }) ?? true { p.append(q) }
        if closed, p.count > 1, p[0] == p[p.count - 1] { p.removeLast() }
        guard p.count >= 3 else { return closed ? p + p.prefix(1) : p }
        let n = p.count
        let q: [P] = closed ? [p[n - 1]] + p + [p[0], p[1]]
            : [(2 * p[0].x - p[1].x, 2 * p[0].y - p[1].y)] + p + [(2 * p[n - 1].x - p[n - 2].x, 2 * p[n - 1].y - p[n - 2].y)]
        func knot(_ a: P, _ b: P) -> Double { let d = distance(a, b).squareRoot(); return d > 0 ? d : 1e-6 }
        func mix(_ u: P, _ v: P, _ tu: Double, _ tv: Double, _ t: Double) -> P {
            let k = (t - tu) / (tv - tu)
            return (u.x + (v.x - u.x) * k, u.y + (v.y - u.y) * k)
        }
        var out = [q[1]]
        for i in 1..<(q.count - 2) {
            let (a, b, c, d) = (q[i - 1], q[i], q[i + 1], q[i + 2])
            let t1 = knot(a, b), t2 = t1 + knot(b, c), t3 = t2 + knot(c, d)
            for s in 1...perSegment {
                let t = t1 + (t2 - t1) * Double(s) / Double(perSegment)
                let a1 = mix(a, b, 0, t1, t), a2 = mix(b, c, t1, t2, t), a3 = mix(c, d, t2, t3, t)
                out.append(mix(mix(a1, a2, 0, t2, t), mix(a2, a3, t1, t3, t), t1, t2, t))
            }
        }
        return out
    }

    static func eased(_ kind: Ease, _ t: Double) -> Double {
        switch kind {
        case .none: return t
        case .in: return t * t
        case .out: return 1 - (1 - t) * (1 - t)
        case .both: return t * t * (3 - 2 * t)
        }
    }

    func pressure(at s: Double) -> Double? {
        guard !pressure.isEmpty else { return nil }
        let at = max(0, min(1, s)) * Double(pressure.count - 1)
        let i = min(Int(at), max(0, pressure.count - 2))
        let a = Double(pressure[i]), b = Double(pressure[min(i + 1, pressure.count - 1)])
        return (a + (b - a) * (at - Double(i))) / 100
    }

    /// Where the pointer is every `tickMs` along the stroke, the start
    /// included. `global`: this stroke's points on the screen.
    func samples(_ global: [P]) -> [Sample] {
        let isSmooth = smooth ?? (points.count > 2)
        let path = isSmooth ? Self.curve(global, closed: close) : global + (close ? [global[0]] : [])
        var dist = [0.0]
        for i in 1..<path.count { dist.append(dist[i - 1] + Self.distance(path[i - 1], path[i])) }
        let total = dist[dist.count - 1]
        let seconds = min(Self.maxDuration, max(Self.minDuration, total / speed))
        let ramp = ease ?? (points.count == 2 ? .both : .none)
        let phase = (global[0].x * 0.7 + global[0].y * 1.3).truncatingRemainder(dividingBy: 2 * .pi)
        let steps = max(2, Int((seconds * 1000 / Double(Self.tickMs)).rounded(.toNearestOrEven)))
        var out: [Sample] = []
        var seg = 0
        for i in 0...steps {
            let s = Self.eased(ramp, Double(i) / Double(steps))
            let d = s * total
            while seg < path.count - 2, dist[seg + 1] < d {
                seg += 1
                if !isSmooth {  // corners are kept exactly, whatever the speed
                    out.append(Sample(x: path[seg].x, y: path[seg].y, pressure: pressure(at: total > 0 ? dist[seg] / total : 1)))
                }
            }
            let length = dist[seg + 1] - dist[seg], span = length > 0 ? length : 1
            let k = (d - dist[seg]) / span
            let a = path[seg], b = path[seg + 1]
            var x = a.x + (b.x - a.x) * k, y = a.y + (b.y - a.y) * k
            if wobble > 0 {
                let fade = min(1, d / 20, (total - d) / 20)  // both ends stay where asked
                let off = wobble * fade * (0.6 * sin(d / 23 + phase) + 0.4 * sin(d / 9.1 + 2 * phase))
                x -= (b.y - a.y) / span * off
                y += (b.x - a.x) / span * off
            }
            out.append(Sample(x: x, y: y, pressure: pressure(at: s)))
        }
        return out
    }

    /// The input events of the stroke.
    func events(_ global: [P], flags: UInt64) -> [OSEvent] {
        let path = samples(global)
        let first = path[0], last = path[path.count - 1]
        var evs = [OSEvent(.mouseMove, x: first.x, y: first.y, flags: flags),
                   OSEvent(.mouseDown, x: first.x, y: first.y, button: button, flags: flags, pressure: first.pressure),
                   OSEvent(.sleep, ms: 40)]
        for p in path.dropFirst() {
            evs.append(OSEvent(.mouseDrag, x: p.x, y: p.y, button: button, flags: flags, pressure: p.pressure))
            evs.append(OSEvent(.sleep, ms: Self.tickMs))
        }
        // In short pieces, so a stop never waits for the whole pause.
        for left in stride(from: pauseMs, to: 0, by: -50) { evs.append(OSEvent(.sleep, ms: min(50, left))) }
        evs.append(OSEvent(.mouseUp, x: last.x, y: last.y, button: button, flags: flags))
        return evs
    }
}
