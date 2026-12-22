import Foundation

/// One `react` line: watch small boxes of the screen and act the moment a
/// check holds, with no model call. Same grammar as `reflex.py`, which says
/// what each check and action means.
public struct ReflexSpec: Equatable, Sendable {
    public struct RGB: Equatable, Sendable {
        public var r: Int, g: Int, b: Int
        public init(_ r: Int, _ g: Int, _ b: Int) { self.r = r; self.g = g; self.b = b }
    }
    public struct Box: Equatable, Sendable {
        public var x: Int, y: Int, w: Int, h: Int
        public init(_ x: Int, _ y: Int, _ w: Int, _ h: Int) { self.x = x; self.y = y; self.w = w; self.h = h }
    }
    public enum Side: String, Sendable { case right, left, top, bottom }
    public enum Check: Equatable, Sendable {
        case object, clear
        case color(RGB)
        case arrives(ms: Int, from: Side)
        case line(RGB, below: Bool, at: Int)
        case gap(RGB, below: Bool, in: RGB)
        case still(ms: Int)
    }
    public enum Action: Equatable, Sendable {
        case stop
        case press(String)
        case hold(String, ms: Int)
        case click(x: Int, y: Int)
        case clickIt
        case steer(body: RGB, goal: RGB, step: Int)
    }
    public struct Rule: Equatable, Sendable {
        public var check: Check
        public var box: Box
        public var action: Action
        public var every: Int
    }

    public var seconds: Int
    public var rules: [Rule]

    /// The smallest box around everything the rules watch.
    public var area: Box {
        let x = rules.map(\.box.x).min() ?? 0, y = rules.map(\.box.y).min() ?? 0
        return Box(x, y, (rules.map { $0.box.x + $0.box.w }.max() ?? 0) - x, (rules.map { $0.box.y + $0.box.h }.max() ?? 0) - y)
    }

    /// Every point that must be on the screenshot.
    var places: [(Int, Int)] {
        rules.flatMap { r -> [(Int, Int)] in
            var p = [(r.box.x, r.box.y), (r.box.x + r.box.w - 1, r.box.y + r.box.h - 1)]
            if case .click(let x, let y) = r.action { p.append((x, y)) }
            return p
        }
    }

    // MARK: Parsing

    struct Bad: Error { let why: String }
    static let keys: Set<String> = Set(["up", "down", "left", "right", "space"] + "abcdefghijklmnopqrstuvwxyz0123456789".map(String.init))

    private struct Words {
        let w: [String]
        var i = 0
        init(_ s: Substring) {
            w = s.lowercased().replacingOccurrences(of: ",", with: " ").split(whereSeparator: \.isWhitespace).map(String.init)
        }
        var peek: String { i < w.count ? w[i] : "" }
        mutating func next(_ what: String) throws -> String {
            guard i < w.count else { throw Bad(why: "react is missing \(what)") }
            i += 1
            return w[i - 1]
        }
        mutating func take(_ word: String) -> Bool {
            guard peek == word else { return false }
            i += 1
            return true
        }
        mutating func number(_ what: String, _ lo: Int, _ hi: Int) throws -> Int {
            var t = try next(what)
            if t.hasSuffix("ms") { t.removeLast(2) }
            guard t.range(of: #"^-?[0-9]+$"#, options: .regularExpression) != nil, let n = Int(t), n >= lo, n <= hi else {
                throw Bad(why: "react needs \(what) from \(lo) to \(hi), not \(t)")
            }
            return n
        }
        mutating func color() throws -> RGB {
            let t = try next("a colour")
            guard let c = ReflexSpec.color(t) else { throw Bad(why: "react colours are #RRGGBB, not \(t)") }
            return c
        }
        mutating func box() throws -> Box {
            let x = try number("X", 0, 100_000), y = try number("Y", 0, 100_000)
            let w = try number("W", 4, 100_000), h = try number("H", 4, 100_000)
            guard w * h <= 4_000_000 else { throw Bad(why: "a react box is too large") }
            return Box(x, y, w, h)
        }
        mutating func key() throws -> String {
            var k = try next("a key")
            if k.hasPrefix("arrow") { k.removeFirst(5) }
            k = k.trimmingCharacters(in: CharacterSet(charactersIn: "_-"))
            guard ReflexSpec.keys.contains(k) else { throw Bad(why: "react only presses arrows, space, letters and digits, not \(k)") }
            return k
        }
        mutating func check() throws -> (Check, Box) {
            let word = try next("a check")
            switch word {
            case "object": return (.object, try box())
            case "clear": return (.clear, try box())
            case "color", "colour":
                let c = try color()
                return (.color(c), try box())
            case "still":
                let ms = try number("MS", 200, 10_000)
                return (.still(ms: ms), try box())
            case "arrives":
                let ms = try number("MS", 10, 2000), b = try box()
                var side = Side.right
                if take("from") {
                    guard let s = Side(rawValue: try next("a side")) else { throw Bad(why: "react arrives from right, left, top, bottom") }
                    side = s
                }
                return (.arrives(ms: ms, from: side), b)
            default:
                guard let c = ReflexSpec.color(word) else { throw Bad(why: "react does not know the check '\(word)'") }
                let rel = try next("below or above")
                guard rel == "below" || rel == "above" else { throw Bad(why: "react compares a colour with below or above") }
                if take("gap") {
                    let p = try color()
                    return (.gap(c, below: rel == "below", in: p), try box())
                }
                let at = try number("a screen line", 0, 100_000)
                return (.line(c, below: rel == "below", at: at), try box())
            }
        }
        mutating func action() throws -> Action {
            _ = take("then")
            let word = try next("an action")
            switch word {
            case "press": return .press(try key())
            case "hold":
                let k = try key()
                return .hold(k, ms: try number("MS", 20, 3000))
            case "click":
                if take("it") { return .clickIt }
                let x = try number("X", 0, 100_000)
                return .click(x: x, y: try number("Y", 0, 100_000))
            case "steer":
                let body = try color()
                guard take("to") else { throw Bad(why: "react steers one colour to another: steer #BODY to #GOAL step N") }
                let goal = try color()
                guard take("step") else { throw Bad(why: "react steer needs step N (the cell size in px)") }
                return .steer(body: body, goal: goal, step: try number("the cell size", 4, 200))
            default: throw Bad(why: "react does not know the action '\(word)'")
            }
        }
    }

    static func color(_ t: String) -> RGB? {
        guard t.count == 7, t.hasPrefix("#"), t.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let v = Int(t.dropFirst(), radix: 16) else { return nil }
        return RGB(v >> 16, v >> 8 & 255, v & 255)
    }

    static func parse(_ rest: String) -> Result<ReflexSpec, Bad> {
        Result {
            let s = rest.trimmingCharacters(in: .whitespaces)
            let cut = s.firstIndex(of: " ") ?? s.endIndex
            var head = s[..<cut].lowercased()
            if head.hasSuffix("s") { head.removeLast() }
            guard !head.isEmpty, head.allSatisfy({ $0.isASCII && $0.isNumber }), let seconds = Int(head), (1...60).contains(seconds) else {
                throw Bad(why: "react starts with how long it runs, 1s to 60s")
            }
            var rules: [Rule] = []
            for part in s[cut...].split(separator: ";") where !part.allSatisfy(\.isWhitespace) {
                var t = Words(part)
                let stop = t.take("stop")
                guard t.take("when") else { throw Bad(why: "each react rule starts with when, or stop when") }
                let (check, box) = try t.check()
                var rule = Rule(check: check, box: box, action: .stop, every: 120)
                if !stop {
                    rule.action = try t.action()
                    if t.take("every") { rule.every = try t.number("MS", 16, 10_000) }
                }
                guard t.peek.isEmpty else { throw Bad(why: "react did not expect '\(t.peek)'") }
                rules.append(rule)
            }
            guard (1...8).contains(rules.count) else { throw Bad(why: "react takes 1 to 8 rules") }
            guard rules.contains(where: { $0.action != .stop }) else { throw Bad(why: "react needs a rule that does something") }
            return ReflexSpec(seconds: seconds, rules: rules)
        }.mapError { $0 as? Bad ?? Bad(why: "bad react line") }
    }
}

/// BGRA pixels of the watched area. Coordinates are screenshot pixels:
/// (x0, y0) is the place of the first pixel on the screenshot.
public struct ReflexImage {
    public let base: UnsafePointer<UInt8>
    public let rowBytes: Int
    public let width: Int, height: Int
    public let x0: Int, y0: Int

    public init(base: UnsafePointer<UInt8>, rowBytes: Int, width: Int, height: Int, x0: Int, y0: Int) {
        self.base = base
        self.rowBytes = rowBytes
        self.width = width
        self.height = height
        self.x0 = x0
        self.y0 = y0
    }

    /// The part of `b` that is in the image, in image coordinates.
    func clip(_ b: ReflexSpec.Box) -> (x: Range<Int>, y: Range<Int>)? {
        let x1 = max(0, b.x - x0), x2 = min(width, b.x - x0 + b.w)
        let y1 = max(0, b.y - y0), y2 = min(height, b.y - y0 + b.h)
        return x1 < x2 && y1 < y2 ? (x1..<x2, y1..<y2) : nil
    }

    @inline(__always) func near(_ p: UnsafePointer<UInt8>, _ c: ReflexSpec.RGB, _ tolerance: Int) -> Bool {
        abs(Int(p[2]) - c.r) <= tolerance && abs(Int(p[1]) - c.g) <= tolerance && abs(Int(p[0]) - c.b) <= tolerance
    }

    /// The box's most common colour.
    func background(_ x: Range<Int>, _ y: Range<Int>) -> ReflexSpec.RGB {
        var bins = [Int32](repeating: 0, count: 4096)
        let step = max(1, Int((Double(x.count * y.count) / 5_000).squareRoot()))
        var best = 0
        for j in stride(from: y.lowerBound, to: y.upperBound, by: step) {
            var p = base + j * rowBytes + x.lowerBound * 4
            for _ in stride(from: x.lowerBound, to: x.upperBound, by: step) {
                let k = Int(p[2] >> 4) << 8 | Int(p[1] >> 4) << 4 | Int(p[0] >> 4)
                bins[k] += 1
                if bins[k] > bins[best] { best = k }
                p += 4 * step
            }
        }
        // The mean of the winning bin, so a colour near a bin's edge is not off by half a bin.
        var r = 0, g = 0, b = 0, n = 0
        for j in stride(from: y.lowerBound, to: y.upperBound, by: step) {
            var p = base + j * rowBytes + x.lowerBound * 4
            for _ in stride(from: x.lowerBound, to: x.upperBound, by: step) {
                if Int(p[2] >> 4) << 8 | Int(p[1] >> 4) << 4 | Int(p[0] >> 4) == best {
                    r += Int(p[2]); g += Int(p[1]); b += Int(p[0]); n += 1
                }
                p += 4 * step
            }
        }
        return n == 0 ? .init(0, 0, 0) : .init(r / n, g / n, b / n)
    }

    /// Pixels that match: how many, their middle and their extent.
    struct Blob {
        var count = 0
        var cx = 0.0, cy = 0.0
        var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
    }

    func blob(_ x: Range<Int>, _ y: Range<Int>, _ color: ReflexSpec.RGB, inverted: Bool, tolerance: Int) -> Blob {
        var out = Blob()
        var sx = 0, sy = 0
        // Every column, but in a large box not every row: a look stays quick
        // whatever the box, and a front moving sideways keeps its exact place.
        let step = max(1, x.count * y.count / 30_000)
        for j in stride(from: y.lowerBound, to: y.upperBound, by: step) {
            var p = base + j * rowBytes + x.lowerBound * 4
            for i in x {
                if near(p, color, tolerance) != inverted {
                    out.count += 1
                    sx += i
                    sy += j
                    if i < out.minX { out.minX = i }
                    if i > out.maxX { out.maxX = i }
                    if j < out.minY { out.minY = j }
                    out.maxY = j
                }
                p += 4
            }
        }
        if out.count > 0 {
            out.cx = Double(sx) / Double(out.count)
            out.cy = Double(sy) / Double(out.count)
            out.count *= step
        }
        return out
    }
}

public enum ReflexAct: Equatable, Sendable {
    case press(String)
    case hold(String, ms: Int)
    case click(x: Int, y: Int)
    case stop
}

/// Decides, frame by frame, what a `react` line does. Pure: no screen, no
/// input, the caller says what time it is.
public struct ReflexPlayer {
    public let spec: ReflexSpec
    private var state: [RuleState]

    private struct RuleState {
        var fired = -Double.infinity
        // still
        var reference: [UInt8] = []
        var changed: Double?
        // arrives: where the leading edge was
        var edges: [(t: Double, d: Double)] = []
        // steer
        var bodyCells: Set<Int> = []
        var head: Int?
        var heading: Int?
        var asked: Int?
        var askedAt = 0.0
    }

    static let foreign = 36
    static let same = 40

    public init(_ spec: ReflexSpec) {
        self.spec = spec
        state = Array(repeating: RuleState(), count: spec.rules.count)
    }

    /// `at`: when the pixels were on screen, seconds. `now`: when an action
    /// taken now reaches the game.
    public mutating func step(_ image: ReflexImage, at: Double, now: Double) -> [(rule: Int, act: ReflexAct)] {
        var acts: [(Int, ReflexAct)] = []
        for i in spec.rules.indices {
            let rule = spec.rules[i]
            guard let act = decide(i, rule, image, at: at, now: now) else { continue }
            if act == .stop { return [(i, .stop)] }
            guard now - state[i].fired >= Double(rule.every) / 1000 else { continue }
            state[i].fired = now
            acts.append((i, act))
        }
        return acts
    }

    private mutating func decide(_ i: Int, _ rule: ReflexSpec.Rule, _ image: ReflexImage, at: Double, now: Double) -> ReflexAct? {
        guard let (x, y) = image.clip(rule.box) else { return nil }
        var hit = false
        var middle: (Double, Double)?
        switch rule.check {
        case .object, .clear:
            let blob = image.blob(x, y, image.background(x, y), inverted: true, tolerance: Self.foreign)
            let there = blob.count >= max(6, x.count * y.count / 250)
            hit = there == (rule.check == .object)
            middle = there ? (blob.cx, blob.cy) : nil
        case .color(let c):
            let blob = image.blob(x, y, c, inverted: false, tolerance: Self.same)
            hit = blob.count >= max(4, x.count * y.count / 2000)
            middle = hit ? (blob.cx, blob.cy) : nil
        case .arrives(let ms, let side):
            let blob = image.blob(x, y, image.background(x, y), inverted: true, tolerance: Self.foreign)
            guard blob.count >= max(6, x.count * y.count / 500) else {
                state[i].edges = []
                return nil
            }
            middle = (blob.cx, blob.cy)
            // How far the front of the nearest thing is from the player's side.
            let d: Int = switch side {
            case .right: blob.minX - x.lowerBound
            case .left: x.upperBound - 1 - blob.maxX
            case .bottom: blob.minY - y.lowerBound
            case .top: y.upperBound - 1 - blob.maxY
            }
            hit = arrives(i, Double(d), at: at, now: now, within: Double(ms) / 1000)
        case .line(let c, let below, let line):
            let blob = image.blob(x, y, c, inverted: false, tolerance: Self.same)
            guard blob.count >= 4 else { return nil }
            let cy = blob.cy + Double(image.y0)
            hit = below ? cy > Double(line) : cy < Double(line)
            middle = (blob.cx, blob.cy)
        case .gap(let c, let below, let wall):
            let blob = image.blob(x, y, c, inverted: false, tolerance: Self.same)
            guard blob.count >= 4 else { return nil }
            // No wall in sight: keep to the middle of the box.
            let target = Self.gap(image, x, y, wall, after: blob.minX) ?? Double(y.lowerBound + y.upperBound) / 2
            hit = below ? blob.cy > target : blob.cy < target
            middle = (blob.cx, blob.cy)
        case .still(let ms):
            hit = still(i, image, x, y, at: at, for: Double(ms) / 1000)
        }
        guard hit else { return nil }
        switch rule.action {
        case .stop: return .stop
        case .press(let k): return .press(k)
        case .hold(let k, let ms): return .hold(k, ms: ms)
        case .click(let px, let py): return .click(x: px, y: py)
        case .clickIt:
            guard let m = middle else { return nil }
            return .click(x: Int(m.0.rounded()) + image.x0, y: Int(m.1.rounded()) + image.y0)
        case .steer(let body, let goal, let step):
            return steer(i, image, x, y, body, goal, step, at: at).map(ReflexAct.press)
        }
    }

    /// The front moves towards 0; a jump back means the next thing.
    private mutating func arrives(_ i: Int, _ d: Double, at: Double, now: Double, within: Double) -> Bool {
        var e = state[i].edges
        if let last = e.last, d > last.d + 3 { e = [] }
        if e.last.map({ at > $0.t }) ?? true { e.append((at, d)) }
        e.removeAll { at - $0.t > 0.2 }
        state[i].edges = e
        guard d > 0, let first = e.first, let last = e.last, last.t - first.t >= 0.012, first.d - last.d >= 2 else { return false }
        let speed = (first.d - last.d) / (last.t - first.t)
        return last.d / speed - max(0, now - last.t) <= within
    }

    private mutating func still(_ i: Int, _ image: ReflexImage, _ x: Range<Int>, _ y: Range<Int>, at: Double, for wait: Double) -> Bool {
        let step = max(1, Int((Double(x.count * y.count) / 10_000).squareRoot()))
        var sample: [UInt8] = []
        sample.reserveCapacity(12_000)
        for j in stride(from: y.lowerBound, to: y.upperBound, by: step) {
            let row = image.base + j * image.rowBytes
            for k in stride(from: x.lowerBound, to: x.upperBound, by: step) {
                let p = row + k * 4
                sample.append(UInt8((Int(p[0]) + 2 * Int(p[1]) + Int(p[2])) / 4))
            }
        }
        let old = state[i].reference
        var moved = old.count != sample.count
        if !moved {
            var n = 0
            for k in sample.indices where abs(Int(sample[k]) - Int(old[k])) > 24 { n += 1 }
            moved = n > max(1, sample.count / 2000)
        }
        if moved {
            state[i].reference = sample
            state[i].changed = at
        }
        return at - (state[i].changed ?? at) >= wait
    }

    /// The middle of the opening in the nearest wall whose far edge is not
    /// behind `after` yet.
    static func gap(_ image: ReflexImage, _ x: Range<Int>, _ y: Range<Int>, _ wall: ReflexSpec.RGB, after: Int) -> Double? {
        func isWall(_ i: Int, _ j: Int) -> Bool { image.near(image.base + j * image.rowBytes + i * 4, wall, same) }
        let rows = Array(stride(from: y.lowerBound, to: y.upperBound, by: max(2, y.count / 60)))
        func column(_ i: Int) -> Bool {
            var n = 0
            for j in rows where isWall(i, j) { n += 1 }
            return n * 8 >= rows.count  // at least an eighth of the box is wall there
        }
        var start: Int?
        var i = max(x.lowerBound, after)
        while i < x.upperBound {
            if column(i) { start = i; break }
            i += 1
        }
        guard let first = start else { return nil }
        var last = first
        while last + 1 < x.upperBound, column(last + 1) { last += 1 }
        let mid = (first + last) / 2
        var best: (from: Int, to: Int)?
        var open: Int?
        for j in y {
            if isWall(mid, j) {
                if let o = open, best.map({ j - o > $0.to - $0.from }) ?? true { best = (o, j) }
                open = nil
            } else if open == nil {
                open = j
            }
        }
        if let o = open, best.map({ y.upperBound - o > $0.to - $0.from }) ?? true { best = (o, y.upperBound) }
        return best.map { Double($0.from + $0.to) / 2 }
    }

    // MARK: Steering on a grid

    static let keys = ["up", "right", "down", "left"]

    private mutating func steer(_ i: Int, _ image: ReflexImage, _ x: Range<Int>, _ y: Range<Int>, _ body: ReflexSpec.RGB,
                                _ goal: ReflexSpec.RGB, _ step: Int, at: Double) -> String? {
        let cols = x.count / step, rows = y.count / step
        guard cols >= 2, rows >= 2 else { return nil }
        let back = image.background(x, y)
        var blocked = [Bool](repeating: false, count: cols * rows)
        var cells = Set<Int>()
        var goals: [Int] = []
        let inset = max(0, step / 5)
        for r in 0..<rows {
            for c in 0..<cols {
                var b = 0, g = 0, bg = 0, n = 0
                for j in stride(from: y.lowerBound + r * step + inset, to: y.lowerBound + (r + 1) * step - inset, by: max(1, step / 6)) {
                    for k in stride(from: x.lowerBound + c * step + inset, to: x.lowerBound + (c + 1) * step - inset, by: max(1, step / 6)) {
                        let p = image.base + j * image.rowBytes + k * 4
                        n += 1
                        if image.near(p, goal, Self.same) { g += 1 } else if image.near(p, body, Self.same) { b += 1 } else if image.near(p, back, Self.foreign) { bg += 1 }
                    }
                }
                let cell = r * cols + c
                if g * 3 >= n { goals.append(cell) } else if b * 2 >= n { cells.insert(cell); blocked[cell] = true } else if bg * 2 < n { blocked[cell] = true }
            }
        }
        guard !cells.isEmpty else { return nil }
        let new = cells.subtracting(state[i].bodyCells)
        var head = state[i].head.flatMap { cells.contains($0) ? $0 : nil }
        if !state[i].bodyCells.isEmpty, !new.isEmpty {
            // The head is the new cell next to the old head (or the only new one).
            let next = head.flatMap { h in new.first { Self.beside($0, h, cols) != nil } } ?? new.min()!
            if let h = head, let way = Self.beside(next, h, cols) { state[i].heading = way }
            head = next
            state[i].asked = nil
        }
        state[i].bodyCells = cells
        func distance(_ a: Int, _ b: Int) -> Int { abs(a / cols - b / cols) + abs(a % cols - b % cols) }
        // Not moving yet: the end nearest the goal is as good a guess as any.
        let from = head ?? cells.min { a, b in
            (goals.first.map { distance(a, $0) } ?? 0, a) < (goals.first.map { distance(b, $0) } ?? 0, b)
        }!
        state[i].head = from
        guard let way = Self.route(from: from, to: Set(goals), blocked: blocked, cols: cols, rows: rows, heading: state[i].heading,
                                   length: cells.count) else { return nil }
        // Already going there, or already asked for on this cell.
        if way == state[i].heading { return nil }
        if way == state[i].asked, at - state[i].askedAt < 0.25 { return nil }
        state[i].asked = way
        state[i].askedAt = at
        return Self.keys[way]
    }

    /// Which way `a` lies from `b` when they touch (0 up, 1 right, 2 down, 3 left).
    static func beside(_ a: Int, _ b: Int, _ cols: Int) -> Int? {
        switch (a / cols - b / cols, a % cols - b % cols) {
        case (-1, 0): 0
        case (0, 1): 1
        case (1, 0): 2
        case (0, -1): 3
        default: nil
        }
    }

    private static func neighbours(_ cell: Int, _ cols: Int, _ rows: Int) -> [(way: Int, cell: Int)] {
        let r = cell / cols, c = cell % cols
        return [(0, r - 1, c), (1, r, c + 1), (2, r + 1, c), (3, r, c - 1)].compactMap { w, r, c in
            r >= 0 && r < rows && c >= 0 && c < cols ? (w, r * cols + c) : nil
        }
    }

    /// The first step of the shortest way to a goal that does not lead into a
    /// pocket smaller than the body; else the step with the most room.
    static func route(from: Int, to goals: Set<Int>, blocked: [Bool], cols: Int, rows: Int, heading: Int?, length: Int) -> Int? {
        func flood(_ start: Int, stopAtGoal: Bool) -> (goal: Int?, room: Int) {
            var seen = blocked
            seen[from] = true
            seen[start] = true
            var queue = [(start, 1)], k = 0, found: Int?
            while k < queue.count {
                let (cell, d) = queue[k]
                k += 1
                if found == nil, goals.contains(cell) { found = d }
                for n in neighbours(cell, cols, rows) where !seen[n.cell] {
                    seen[n.cell] = true
                    queue.append((n.cell, d + 1))
                }
            }
            return (found, queue.count)
        }
        let options = neighbours(from, cols, rows).filter { !blocked[$0.cell] && $0.way != heading.map { ($0 + 2) % 4 } }
            .map { o -> (way: Int, goal: Int?, room: Int) in
                let f = flood(o.cell, stopAtGoal: false)
                return (o.way, f.goal, f.room)
            }
        let safe = options.filter { $0.goal != nil && $0.room >= length }
        // On a tie keep going straight: fewer keys.
        if let best = safe.min(by: { ($0.goal!, $0.way == heading ? 0 : 1) < ($1.goal!, $1.way == heading ? 0 : 1) }) { return best.way }
        return options.max { ($0.room, $0.way == heading ? 1 : 0) < ($1.room, $1.way == heading ? 1 : 0) }?.way
    }
}
