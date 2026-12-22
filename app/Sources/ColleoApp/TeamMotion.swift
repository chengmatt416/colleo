import AppKit
import ColleoClient
import ColleoCore
import QuartzCore
import SwiftUI

private typealias TP = Theme.Palette

/// How much the dashboard moves; the user's choice in Settings.
enum MotionFeel: String, CaseIterable {
    case calm, lively, showy
    var title: String { rawValue.capitalized }
    var damping: Double { [.calm: 1, .lively: 0.8, .showy: 0.62][self]! }
    var response: Double { [.calm: 0.4, .lively: 0.44, .showy: 0.56][self]! }
    /// How high a colleague jumps, in points.
    var hop: Double { [.calm: 10, .lively: 40, .showy: 84][self]! }
    /// How much a face stretches with its speed.
    var stretch: Double { [.calm: 0, .lively: 0.00016, .showy: 0.00032][self]! }
    /// Seconds between one thing setting off and the next.
    var gap: Double { [.calm: 0.012, .lively: 0.03, .showy: 0.055][self]! }
}

/// What happened between two states of the team, worth a jump or a sound.
enum TeamHappening: Equatable {
    case moved(project: String, who: String)
    case asks(project: String, who: String)
    case finished(project: String)

    static func between(_ old: TeamUpdated?, _ new: TeamUpdated?) -> [TeamHappening] {
        guard let old, let new else { return [] }
        return new.underWay.flatMap { p -> [TeamHappening] in
            guard let was = old.underWay.first(where: { $0.id == p.id }) else { return [] }
            if p.state == "ready" { return was.state == "ready" ? [] : [.finished(project: p.id)] }
            let before = Dictionary(PlanTrack.stands(was).map { ($0.who, $0.step) }, uniquingKeysWith: { a, _ in a }), known = Set(was.asks.map(\.id))
            return p.asks.filter { !known.contains($0.id) }.map { .asks(project: p.id, who: $0.who) }
                + PlanTrack.stands(p).filter { s in before[s.who].map { $0 != s.step } ?? false }.map { .moved(project: p.id, who: $0.who) }
        }
    }
}

enum TeamSound {
    /// A soft sound of macOS for the two moments that matter; off unless switched on.
    static func name(for all: [TeamHappening]) -> String? {
        if all.contains(where: { if case .finished = $0 { true } else { false } }) { return "Glass" }
        return all.contains { if case .asks = $0 { true } else { false } } ? "Pop" : nil
    }
    static func play(_ name: String) {
        guard let s = NSSound(named: name) else { return }
        s.volume = 0.35
        s.play()
    }
}

/// Moves shared things between the dashboard's screens. Each screen lays out its
/// own views; a view with `travels(id)` is drawn where that thing was before and
/// springs to its place. A new place keeps the speed, so any move can be
/// interrupted. Nothing runs while nothing moves.
final class TeamMotion: NSObject, ObservableObject {
    static let space = "dashboard page"

    /// x, y, size, opacity.
    typealias Values = SIMD4<Double>
    struct Slot: Equatable {
        var values: Values
        var order = 0
        var from: String?
        var delay = 0.0
    }
    struct Body {
        var at: Values
        var speed = Values.zero
        var goal: Values
        var waiting: (time: Double, goal: Values)?
        var page: String
        var hops: [(start: Double, height: Double)] = []
        var moving: Bool { waiting != nil || !hops.isEmpty || Self.far(goal - at, 0.2, 0.002) || Self.far(speed, 3, 0.02) }
        private static func far(_ v: Values, _ points: Double, _ part: Double) -> Bool { max(abs(v.x), abs(v.y), abs(v.z)) > points || abs(v.w) > part }
    }
    struct Flight: Identifiable { let id: String; let text: String; let quiet: Bool; let to: String; let end: Double }
    /// How a view is drawn right now, compared with its own place.
    struct Look: Equatable, Sendable {
        var x, y, size, opacity: Double
        var lift = 0.0, angle = 0.0, stretch = 0.0, squash = 0.0
    }

    var feel = MotionFeel.showy
    var still: () -> Bool = { Theme.Motion.reduce }
    var runsByItself = true  // tests step the clock themselves
    static var pace = 1.0  // sample screens only: slow motion
    static var frame: ((Double) -> Void)?  // sample screens only: the time between two frames
    private(set) var bodies: [String: Body] = [:]
    private(set) var flights: [Flight] = []
    private(set) var now = 0.0
    private(set) var page = ""
    private var before = ""
    private var entered = -1.0
    private var slots: [String: [String: Slot]] = [:]
    private var marks: [String: CGRect] = [:]
    private var fills: [String: (at: Double, goal: Double)] = [:]
    private var cheers: [String: Double] = [:]
    private var gazes: [String: CGSize] = [:]
    private var pointer: CGPoint?
    private var resizing = 0.0
    private(set) var held: String?
    /// Where the page's corner is in the window: scrolling moves it.
    var origin = CGPoint.zero
    private var link: CADisplayLink? { didSet { Self.moving += (link == nil ? 0 : 1) - (oldValue == nil ? 0 : 1) } }
    /// Dashboards in which something moves right now.
    private(set) static var moving = 0
    private var last: CFTimeInterval?
    static let hopTime = 0.5, landTime = 0.22

    // MARK: Places

    /// Another screen shows; `scrolled`: how far the old one was scrolled down.
    func enter(_ new: String, scrolled: Double = 0) {
        guard new != page else { return }
        before = page
        page = new
        entered = now
        held = nil
        for id in bodies.keys { bodies[id]!.at.y -= scrolled; bodies[id]!.goal.y -= scrolled }
        slots = slots.filter { $0.key == new }
        for (id, s) in slots[new] ?? [:] { go(id, s) }
        wake()
    }

    /// A view on `page` has its place.
    func place(_ id: String, _ slot: Slot, on page: String) {
        slots[page, default: [:]][id] = slot
        if page == self.page { go(id, slot); wake() }
    }

    private func go(_ id: String, _ s: Slot) {
        let old = bodies[id]
        if old == nil || (old!.page != page && old!.page != before) {
            var b = Body(at: s.values, goal: s.values, page: page)
            if !still(), let f = s.from.flatMap({ bodies[$0] }) {  // out of a colleague's hands
                b.at = Values(f.at.x, f.at.y, s.values.z * 0.12, 0)
                b.speed.y = -feel.hop * 9
            } else if !still(), s.from != nil, now - entered < 0.25 {  // nobody there to hand it over: it slides in
                b.at = s.values + Values(40, 0, 0, -1)
                b.goal = b.at
                b.waiting = (now + Double(s.order) * feel.gap + s.delay, s.values)
            }
            bodies[id] = b
            return
        }
        var b = old!
        b.page = page
        let wait = now - entered < 0.25 ? Double(s.order) * feel.gap + s.delay : 0
        if still() || CACurrentMediaTime() < resizing {
            b.at = s.values; b.goal = s.values; b.speed = .zero; b.waiting = nil
        } else if b.waiting != nil { b.waiting!.goal = s.values } else if wait > 0 { b.waiting = (now + wait, s.values) } else { b.goal = s.values }
        bodies[id] = b
    }

    /// While the window changes its size everything stays in place.
    func resized() { resizing = CACurrentMediaTime() + 0.2 }

    func mark(_ id: String, _ r: CGRect) { marks[id] = r }

    // MARK: Moments

    func hop(_ id: String, delay: Double = 0, scale: Double = 1) {
        guard !still(), bodies[id] != nil else { return }
        bodies[id]!.hops.append((now + delay, feel.hop * scale))
        wake()
    }

    /// The chosen answer flies to the one who asked.
    func fly(_ text: String, quiet: Bool, from: String, to: String) {
        guard !still(), let r = marks[from], bodies[to] != nil else { return }
        let id = "flight:\(from)", at = Values(r.midX, r.midY, 1, 1)
        bodies[id] = Body(at: at, goal: at, page: page)
        flights.removeAll { $0.id == id }
        flights.append(Flight(id: id, text: text, quiet: quiet, to: to, end: now + 0.42))
        hop(to, delay: 0.3, scale: 0.6)
        wake()
    }

    func celebrate(_ project: String, _ people: [String]) {
        guard !still() else { return }
        cheers[project] = 0
        for (i, id) in people.enumerated() {
            hop("orb:\(project):\(id)", delay: 0.25 + Double(i) * 0.1)
            hop("orb:\(project):\(id)", delay: 1 + Double(i) * 0.1, scale: 0.55)
        }
        wake()
    }

    func react(_ all: [TeamHappening], _ team: TeamUpdated?) {
        for h in all {
            switch h {
            case .moved(let p, let who): hop("orb:\(p):\(who)", scale: 1.3)
            case .asks(let p, let who): hop("orb:\(p):\(who)", scale: 0.5)
            case .finished(let p): celebrate(p, team?.underWay.first { $0.id == p }?.members.map(\.id) ?? [])
            }
        }
    }

    /// How many steps of a finished path are green.
    func green(_ p: TeamProject) -> Double { ["ready", "merged"].contains(p.state) ? cheers[p.id] ?? Double(p.steps.count) : 0 }
    func fill(_ id: String) -> Double { fills[id]?.at ?? 0 }
    func fill(_ id: String, to goal: Double) {
        if fills[id] == nil || still() { fills[id] = (goal, goal) } else { fills[id]!.goal = goal }
        wake()
    }

    // MARK: The pointer

    func point(_ p: CGPoint?) { pointer = p; wake() }
    func gaze(_ id: String) -> CGSize { gazes[id] ?? .zero }

    func grab(_ id: String) { if bodies[id] != nil { held = id; bodies[id]!.waiting = nil } }
    func drag(_ id: String, to p: CGPoint) {
        guard held == id, bodies[id] != nil else { return }
        bodies[id]!.at.x = p.x; bodies[id]!.at.y = p.y; bodies[id]!.speed = .zero
        wake()
    }
    func release(_ id: String, _ speed: CGSize) {
        guard held == id else { return }
        held = nil
        if !still() { bodies[id]?.speed.x = speed.width; bodies[id]?.speed.y = speed.height } else if let g = bodies[id]?.goal { bodies[id]?.at = g }
        wake()
    }
    /// The one of `ids` whose place is nearest.
    func nearest(_ p: CGPoint, _ ids: [String]) -> String? {
        ids.compactMap { id in slots[page]?[id].map { (id, hypot($0.values.x - p.x, $0.values.y - p.y)) } }.min { $0.1 < $1.1 }?.0
    }

    // MARK: Drawing

    func look(_ id: String) -> Look? {
        guard let b = bodies[id], !still(), CACurrentMediaTime() >= resizing else { return nil }
        var l = Look(x: b.at.x, y: b.at.y, size: b.at.z, opacity: min(1, max(0, b.at.w)))
        let face = id.hasPrefix("orb:")  // only faces are soft
        for h in b.hops {
            let t = now - h.start
            if t > 0, t < Self.hopTime { l.lift += sin(.pi * t / Self.hopTime) * h.height } else if t >= Self.hopTime, feel.stretch > 0, face { l.squash = max(0, sin(.pi * (t - Self.hopTime) / Self.landTime)) * 0.16 }
        }
        let v = hypot(b.speed.x, b.speed.y), k = min(v * feel.stretch, 0.28)
        if face, k > 0.01 { l.stretch = k; l.angle = atan2(b.speed.y, b.speed.x) }
        return l
    }

    func at(_ id: String) -> CGPoint? { bodies[id].map { CGPoint(x: $0.at.x, y: $0.at.y) } }

    // MARK: The clock

    private var busy: Bool {
        bodies.values.contains(where: \.moving) || !flights.isEmpty || fills.values.contains { abs($0.goal - $0.at) > 0.002 } || !cheers.isEmpty || looking
    }
    private var looking = false

    func wake() {
        guard runsByItself, link == nil else { return }
        guard let l = NSScreen.main?.displayLink(target: self, selector: #selector(tick)) else { return settle() }
        last = nil
        link = l
        l.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ l: CADisplayLink) {
        let dt = last.map { l.targetTimestamp - $0 } ?? 1.0 / 60
        last = l.targetTimestamp
        Self.frame?(dt)
        advance(min(max(dt, 0), 0.05) * Self.pace)
        if !busy { l.invalidate(); link = nil; settle() }
    }

    private func settle() {
        for id in bodies.keys where id != held { bodies[id]!.at = bodies[id]!.waiting?.goal ?? bodies[id]!.goal; bodies[id]!.speed = .zero; bodies[id]!.waiting = nil }
        objectWillChange.send()
    }

    func advance(_ dt: Double) {
        let n = max(1, Int((dt / 0.004).rounded(.up))), h = dt / Double(n)
        let w = 2 * Double.pi / feel.response, c = 2 * Double.pi / 0.24
        let pull = Values(w * w, w * w, w * w, c * c)
        // Faces bounce as much as the user likes; what one reads settles sooner.
        func brake(_ damping: Double) -> Values { let d = 2 * damping * w; return Values(d, d, d, 2 * c) }
        let soft = brake(feel.damping), firm = brake(max(feel.damping, 0.8))
        for f in flights { if let t = bodies[f.to] { bodies[f.id]?.goal = Values(t.at.x, t.at.y, 0.3, now > f.end - 0.12 ? 0 : 1) } }
        for id in bodies.keys where id != held {
            var b = bodies[id]!
            guard b.moving else { continue }
            let brake = id.hasPrefix("orb:") ? soft : firm
            for i in 0..<n {
                if let x = b.waiting, now + Double(i) * h >= x.time { b.goal = x.goal; b.waiting = nil }
                b.speed += (pull * (b.goal - b.at) - brake * b.speed) * h
                b.at += b.speed * h
            }
            b.hops.removeAll { now + dt > $0.start + Self.hopTime + Self.landTime }
            bodies[id] = b
        }
        now += dt
        for f in flights where now > f.end { bodies[f.id] = nil }
        flights.removeAll { now > $0.end }
        for id in fills.keys { let f = fills[id]!; fills[id]!.at = abs(f.goal - f.at) < 0.002 ? f.goal : f.at + (f.goal - f.at) * (1 - exp(-7 * dt)) }
        for (p, v) in cheers { cheers[p] = v > 40 ? nil : v + dt * 5 }
        look(around: dt)
        objectWillChange.send()
    }

    /// Eyes go where their owner goes, else to a pointer that is near.
    private func look(around dt: Double) {
        looking = false
        for (id, b) in bodies where id.hasPrefix("orb:") && b.page == page {
            var to = CGSize.zero
            let v = hypot(b.speed.x, b.speed.y)
            if v > 60 { to = CGSize(width: b.speed.x / v, height: b.speed.y / v) } else if let p = pointer, !still() {
                let dx = p.x - b.at.x, dy = p.y - b.at.y, far = max(hypot(dx, dy), 1), near = max(0, 1 - far / 480)
                to = CGSize(width: dx / far * min(1, near * 1.6), height: dy / far * min(1, near * 1.6))
            }
            let g = gazes[id] ?? .zero, k = min(1, dt * 12)
            if hypot(to.width - g.width, to.height - g.height) > 0.02 { looking = true }
            gazes[id] = CGSize(width: g.width + (to.width - g.width) * k, height: g.height + (to.height - g.height) * k)
        }
    }
}

/// The dashboard's page in its window. While things move under a resting
/// pointer macOS would set the pointer's picture again on every frame, which
/// takes longer than drawing all the rest; it waits until they rest.
final class QuietPointerHost: NSHostingView<AnyView> {
    override func cursorUpdate(with event: NSEvent) { if TeamMotion.moving == 0 { super.cursorUpdate(with: event) } }
}

// MARK: - In views

extension EnvironmentValues {
    @Entry var teamMotion: TeamMotion?
    @Entry var teamPage = ""
}

extension View {
    /// This view is on one screen only: it slides in once the shared things are on their way.
    func arrives(_ id: String, order: Int = 0) -> some View { travels(id, .topLeading, size: 1, order: order, delay: 0.16, from: "") }

    /// This view shows a thing that other screens show too. `size` compares it
    /// between screens: its width, or a number such as its font size.
    func travels(_ id: String, _ anchor: UnitPoint = .center, size: CGFloat? = nil, order: Int = 0, delay: Double = 0, from: String? = nil) -> some View {
        modifier(Travels(id: id, anchor: anchor, size: size, order: order, delay: delay, from: from))
    }
}

private struct Travels: ViewModifier {
    let id: String, anchor: UnitPoint, size: CGFloat?, order: Int, delay: Double, from: String?
    @Environment(\.teamMotion) private var motion
    @Environment(\.teamPage) private var page
    @ViewBuilder func body(content: Content) -> some View {
        // Another thing is another view, so that its place is told even when it is the same one.
        if let motion { content.modifier(Travelling(motion: motion, page: page, t: self)).id(id) } else { content }
    }
}

private struct Travelling: ViewModifier {
    @ObservedObject var motion: TeamMotion
    let page: String, t: Travels

    func body(content: Content) -> some View {
        let look = motion.look(t.id), anchor = t.anchor, own = t.size.map(Double.init), space = TeamMotion.space
        let hidden = look == nil && t.from != nil && !motion.still() && motion.bodies[t.id] == nil
        content
            .visualEffect { c, g in
                let r = g.frame(in: .named(space)), l = look
                let s = l.map { $0.size / max(own ?? r.width, 0.01) } ?? 1
                return c
                    .scaleEffect(s, anchor: anchor)
                    .rotationEffect(.radians(-(l?.angle ?? 0)))
                    .scaleEffect(x: 1 + (l?.stretch ?? 0), y: 1 - (l?.stretch ?? 0) * 0.7)
                    .rotationEffect(.radians(l?.angle ?? 0))
                    .scaleEffect(x: 1 + (l?.squash ?? 0), y: 1 - (l?.squash ?? 0), anchor: .bottom)
                    .offset(x: l.map { $0.x - (r.minX + anchor.x * r.width) } ?? 0, y: l.map { $0.y - (r.minY + anchor.y * r.height) - $0.lift } ?? 0)
                    .opacity(hidden ? 0 : l?.opacity ?? 1)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { r in
                motion.place(t.id, .init(values: .init(r.minX + anchor.x * r.width, r.minY + anchor.y * r.height, own ?? r.width, 1), order: t.order, from: t.from, delay: t.delay), on: page)
            }
    }
}

/// A colleague who moves between places and looks around.
struct RoamingOrb: View {
    let id: String
    var color: String?
    var size: CGFloat
    var mood: ColleagueOrb.Mood = .calm
    var order = 0
    @Environment(\.teamMotion) private var motion
    var body: some View {
        if let motion { Eyes(motion: motion, orb: self).travels(id, order: order) } else { ColleagueOrb(color: color, size: size, mood: mood) }
    }
    private struct Eyes: View {
        @ObservedObject var motion: TeamMotion
        let orb: RoamingOrb
        var body: some View { ColleagueOrb(color: orb.color, size: orb.size, mood: orb.mood, gaze: motion.gaze(orb.id)) }
    }
}

/// A step's mark on the path; the tick draws itself.
struct StepDot: View {
    let id: String
    let done: Bool
    let here: Bool
    var size: CGFloat = 16
    var order = 0
    var body: some View {
        ZStack {
            Circle().fill(TP.surface)
            Circle().fill(TP.ink).opacity(done || here ? 1 : 0)
            Circle().strokeBorder(TP.ink.opacity(0.28), lineWidth: size * 0.15).opacity(done || here ? 0 : 1)
            Path { p in p.move(to: CGPoint(x: 0.27, y: 0.53)); p.addLine(to: CGPoint(x: 0.44, y: 0.69)); p.addLine(to: CGPoint(x: 0.74, y: 0.35)) }
                .scale(size, anchor: .topLeading).trim(from: 0, to: done ? 1 : 0)
                .stroke(TP.surface, style: StrokeStyle(lineWidth: size * 0.14, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
        .animation(Theme.Motion.reduce ? nil : .easeOut(duration: 0.32), value: done)
        .animation(.easeOut(duration: 0.2), value: here)
        .travels(id, order: order).accessibilityHidden(true)
    }
}

/// The line through a project's steps, wherever they are right now.
struct PathLine: View {
    let project: TeamProject
    @Environment(\.teamMotion) private var motion
    var body: some View { if let motion { Line(motion: motion, project: project) } }

    private struct Line: View {
        @ObservedObject var motion: TeamMotion
        let project: TeamProject
        var body: some View {
            let steps = project.steps, green = motion.green(project)
            GeometryReader { g in
                let o = g.frame(in: .named(TeamMotion.space)).origin
                let dots = (steps.map { "dot:\(project.id):\($0.id)" } + ["end:\(project.id)"]).map { id in motion.at(id).map { CGPoint(x: $0.x - o.x, y: $0.y - o.y) } }
                line(dots) { _ in 1 }.stroke(TP.ink.opacity(0.13), style: Self.style)
                line(dots) { motion.fill("\(project.id):\(steps[$0].id)") }.stroke(TP.ink, style: Self.style)
                if green > 0 { line(dots) { min(1, max(0, green - Double($0))) }.stroke(OB.ok, style: Self.style) }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
            .onAppear { fill() }.onChange(of: steps) { _, _ in fill() }
        }
        private static let style = StrokeStyle(lineWidth: 4, lineCap: .round)
        private func fill() { for s in project.steps { motion.fill("\(project.id):\(s.id)", to: s.status == "done" ? 1 : 0) } }
        private func line(_ dots: [CGPoint?], _ part: (Int) -> Double) -> Path {
            Path { p in
                for i in project.steps.indices {
                    guard let a = dots[i], let b = dots[i + 1] else { continue }
                    let k = part(i)
                    if k > 0.01 { p.move(to: a); p.addLine(to: CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k)) }
                }
            }
        }
    }
}

/// Answers on their way.
struct FlightsView: View {
    @ObservedObject var motion: TeamMotion
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(motion.flights) { f in
                if let l = motion.look(f.id) {
                    TeamButton(title: f.text, quiet: f.quiet) {}.scaleEffect(l.size).opacity(l.opacity).position(x: l.x, y: l.y)
                }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed && !Theme.Motion.reduce ? 0.96 : 1).opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
