import AppKit
import Combine
import ColleoCore
import QuartzCore
import SwiftUI

/// State of the companion and everything around it (label pill, bubble,
/// confirmation pill, ink). Positions are Quartz global points. Advanced at
/// 60 Hz by `OverlayController`; views read `pose` and the published fields.
public final class BuddyModel: ObservableObject {
    public struct Pose: Equatable {
        public var tip: CGPoint = .zero
        public var tilt: Double = 0
        public var scale: Double = 1
        public var breath: Double = 0  // 0...1
        public var trail: [TrailDot] = []
        public var shake: CGFloat = 0
        public var time: Double = 0
    }

    public struct TrailDot: Equatable, Identifiable {
        public var id: Int
        public var point: CGPoint
        public var size: CGFloat
        public var alpha: Double
    }

    public struct Bubble: Equatable {
        public enum Style: Equatable { case transcript, say }
        public var text: String
        public var style: Style
        public var start: Double
        /// Characters visible at `time` (type-on 22 ms per char, capped 0.9 s).
        public func visible(at time: Double) -> Int {
            guard style == .say else { return text.count }
            let per = min(0.022, 0.9 / Double(max(1, text.count)))
            return min(text.count, max(0, Int((time - start) / per)))
        }
        public func expired(at time: Double) -> Bool {
            guard style == .say else { return false }
            let typed = min(0.9, 0.022 * Double(text.count))
            let words = Double(text.split(separator: " ").count)
            return time > start + typed + 3 + 0.04 * words + Theme.Duration.slow
        }
        public func opacity(at time: Double) -> Double {
            guard style == .say else { return 1 }
            let typed = min(0.9, 0.022 * Double(text.count))
            let words = Double(text.split(separator: " ").count)
            let fadeStart = start + typed + 3 + 0.04 * words
            return time < fadeStart ? 1 : max(0, 1 - (time - fadeStart) / Theme.Duration.slow)
        }
    }

    public struct Confirm: Equatable {
        public var id: String
        public var summary: String
        public var total: Double
        public var start: Double
        public var pausedFor: Double = 0
        public var hoverStart: Double?
        public func remaining(at time: Double) -> Double {
            let paused = pausedFor + (hoverStart.map { time - $0 } ?? 0)
            return max(0, total - (time - start - paused))
        }
    }

    public struct DecisionOption: Equatable, Identifiable {
        public var id: Int  // 1...4
        public var label: String
        public init(id: Int, label: String) {
            self.id = id
            self.label = label
        }
    }

    public struct Decision: Equatable {
        public var id: String
        public var prompt: String
        public var options: [DecisionOption]
        public var total: Double
        public var start: Double
        public var pausedFor: Double = 0
        public var hoverStart: Double?
        public func remaining(at time: Double) -> Double {
            let paused = pausedFor + (hoverStart.map { time - $0 } ?? 0)
            return max(0, total - (time - start - paused))
        }
    }

    public struct Clarify: Equatable {
        public var id: String
        public var prompt: String
        public var total: Double
        public var start: Double
        public var pausedFor: Double = 0
        public var hoverStart: Double?
        public func remaining(at time: Double) -> Double {
            let paused = pausedFor + (hoverStart.map { time - $0 } ?? 0)
            return max(0, total - (time - start - paused))
        }
    }

    /// A drawing on the overlay. Shapes: circle, rect (inspect), highlight,
    /// arrow (from `rect.origin` to `end`), label (a bubble next to `rect`),
    /// text. Fades out over its last `fade` seconds.
    public struct Ink: Identifiable, Equatable {
        public var id = UUID()
        public var shape: String
        public var rect: CGRect  // global points
        public var color: Color
        public var until: Double
        public var text: String?
        /// Arrow head, global points.
        public var end: CGPoint?
        /// Draw only inside these rects (the target app's windows, global
        /// points); nil draws anywhere.
        public var clip: [CGRect]?
        public var fade: Double = 0.8

        public func opacity(at t: Double) -> Double {
            guard fade > 0 else { return t < until ? 1 : 0 }
            return max(0, min(1, (until - t) / fade))
        }
    }

    /// How long Guide ink and points stay up (seconds), fading at the end.
    public static let guideInkSeconds = 6.0

    @Published public var state: BuddyState = .idle
    @Published public var labelText: String = ""
    @Published public private(set) var pose = Pose()
    @Published public var bubble: Bubble?
    @Published public var confirm: Confirm?
    @Published public var decision: Decision?
    @Published public var clarify: Clarify?
    /// Visual press flashes shown briefly when keyboard input selects a menu button.
    @Published public var activeOptionFlash: Int? = nil
    @Published public var cancelFlash: Bool = false
    @Published public var confirmFlash: Bool = false
    /// The choice Return would take now (a decision's option; for a
    /// confirmation 1 = approve, 0 = deny). nil: the prompt has no keyboard yet.
    @Published public private(set) var highlighted: Int?
    /// When the prompt got the keyboard.
    var keysSince: Double?
    @Published public var micLevel: Double = 0
    @Published public var ink: [Ink] = []
    @Published public var visible = true
    /// When true, the main app's unified Spotlight window is currently showing
    /// the prompt, so the overlay does not render a duplicate copy.
    @Published public var commandBoxShowing = false
    @Published public private(set) var burstStart: Double?
    @Published public private(set) var ripple: (point: CGPoint, time: Double)? {
        didSet {}
    }

    public var followPointer = true
    /// Global frame of the visible pill (for click routing), set by the view.
    public var pillRect: CGRect?
    public var onStop: (() -> Void)?
    public var onConfirm: ((String, Bool) -> Void)?
    public var onDecision: ((String, Int?, String?) -> Void)?
    public var onClarify: ((String, String?) -> Void)?

    var flight: Flight?
    var landing: [(Double, () -> Void)] = []
    var velocity = CGPoint.zero
    var lastAdvance: Double = 0
    var lastStateChange: Double = 0
    var errorStart: Double?
    var stateReset: Double?
    /// What the brain last said it is doing. It says it once, so a notice shown
    /// during a job goes back to this and not to idle: the way to stop stays.
    var told: (state: BuddyState, text: String) = (.idle, "")
    var rawLevel: Double = 0

    public init() {
        let p = Displays.pointer
        pose.tip = CGPoint(x: p.x + Theme.Buddy.restOffset.width, y: p.y + Theme.Buddy.restOffset.height)
    }

    public static var now: Double { CACurrentMediaTime() }

    // MARK: - Commands from the session

    public func setLabel(_ label: String, detail: String? = nil) {
        let s = BuddyState(label: label)
        let text = s == .working ? String((detail ?? label).prefix(28)) : (s == .idle ? "" : label)
        told = (s, text)
        // Don't let an immediate post-task idle label wipe a freshly surfaced error
        // before the user has had a chance to read it.
        if s == .idle, state == .error, let started = errorStart, Self.now - started < 4.0 {
            return
        }
        set(state: s, text: text)
        // The brain says this for a stop too. A real pause follows with its own
        // word (the run state), which keeps it; a stop is over after a moment.
        if s == .paused { stateReset = Self.now + 4 }
    }

    public func set(state s: BuddyState, text: String? = nil) {
        let changed = s != state
        state = s
        labelText = text ?? s.word
        if changed {
            lastStateChange = Self.now
            Announcer.shared.announce("Colleo is \(labelText.isEmpty ? "idle" : labelText)")
        }
        errorStart = s == .error ? Self.now : nil
        if s == .done { burstStart = Self.now }
        stateReset = (s == .error || s == .done) ? Self.now + 4 : nil
        if s != .waiting, let c = confirm {
            // Never drop a pending confirmation silently: the brain is blocked
            // on the reply. Leaving the waiting state answers no.
            confirm = nil
            dropKeys()
            cancelPreview()  // the previewed line will not run
            onConfirm?(c.id, false)
        }
        if s != .waiting, let d = decision {
            decision = nil
            dropKeys()
            onDecision?(d.id, nil, nil)
        }
        if s != .waiting, let q = clarify {
            clarify = nil
            onClarify?(q.id, nil)
        }
    }

    /// The microphone is open. A prompt waiting for the user stays: talking is
    /// not an answer to it.
    public func hear() {
        guard promptID == nil, clarify == nil else { return }
        set(state: .listening)
    }

    /// A few plain words on the pill: 40 characters at most, never cut mid-word.
    /// A notice was up long enough: back to the job that still runs, else idle.
    func afterNotice() {
        switch told.state {
        case .thinking, .working: set(state: told.state, text: told.text)
        default: set(state: .idle, text: "")
        }
    }

    /// Stopped, or no longer connected: no job to go back to after a notice.
    public func jobEnded() { told = (.idle, "") }

    public func showError(_ text: String) { set(state: .error, text: CompanionNotice.fit(text)) }

    public func say(_ text: String) { bubble = Bubble(text: text, style: .say, start: Self.now) }
    public func transcript(_ text: String) { bubble = Bubble(text: text, style: .transcript, start: Self.now) }

    /// Who answered the confirmation pill; logged with every approval.
    public enum ConfirmSource: String, Sendable {
        case click, key
        case accessibility = "accessibility action"
        case program  // Colleo itself: a time-out, a state change, a demo
    }

    /// No approval counts in the first `approveSettle` seconds of a pill: an
    /// input already on its way (a Return from the agent's typed line, a
    /// click near where the pill appears) cannot press it.
    public static let approveSettle = 0.5
    var clock: () -> Double = { BuddyModel.now }
    /// Why the input being handled now cannot be the user's (it was posted
    /// by Colleo, or the executor is acting), or nil.
    var injectedReason: () -> String? = { BuddyModel.liveInjectedReason() }
    /// Local log lines (approvals and ignored approvals, with their source).
    public var onLog: ((String) -> Void)?

    static func liveInjectedReason() -> String? {
        if let e = (NSApp as NSApplication?)?.currentEvent, InjectedInput.isOurs(e.cgEvent) {
            return "the event was posted by Colleo"
        }
        return InjectedInput.shared.posting ? "Colleo was posting input" : nil
    }

    /// Why this approval does not count, or nil.
    static func approvalRefusal(sinceShown: Double, injected: String?) -> String? {
        if sinceShown < approveSettle { return "it came less than \(approveSettle) s after the pill appeared" }
        return injected
    }

    // MARK: Answering from the keyboard

    public enum PromptKey: Equatable, Sendable {
        case accept, deny, previous, next
        case choice(Int)

        /// macOS virtual key codes. Any modifier but shift or caps lock: not for the prompt.
        public init?(keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags) {
            guard modifiers.isDisjoint(with: [.command, .control, .option]) else { return nil }
            switch keyCode {
            case 36, 76: self = .accept
            case 53: self = .deny
            case 123, 126: self = .previous
            case 124, 125: self = .next
            case 48: self = modifiers.contains(.shift) ? .previous : .next
            default:
                guard let n = characters.flatMap({ Int($0) }), (1...4).contains(n) else { return nil }
                self = .choice(n)
            }
        }
    }

    /// The prompt on screen a key can answer.
    public var promptID: String? { confirm?.id ?? decision?.id ?? review }

    /// A proposed plan is on screen (its id and version): Return starts it, Esc cancels it.
    @Published public var review: String? {
        didSet { if review != oldValue, confirm == nil, decision == nil { dropKeys() } }
    }
    public var answerReview: (Bool) -> Void = { _ in }
    private var reviewing: Bool { confirm == nil && decision == nil && review != nil }

    /// The prompt has the keyboard now: show what Return would do.
    public func takeKeys() {
        guard promptID != nil, keysSince == nil else { return }
        keysSince = clock()
        highlighted = 1
    }

    public var keysTaken: Bool { keysSince != nil }

    public func dropKeys() {
        keysSince = nil
        highlighted = nil
    }

    /// One key while the prompt has the keyboard. True: it was for the
    /// prompt. Saying no counts at once; choosing counts only
    /// `approveSettle` after the prompt got the keyboard, so a key meant for
    /// the app the user was typing in never approves anything.
    @discardableResult
    public func promptKey(_ key: PromptKey, isRepeat: Bool = false) -> Bool {
        guard promptID != nil, let since = keysSince else { return false }
        if reviewing, key == .deny || key == .accept {
            if key == .accept {
                guard !isRepeat, clock() - since >= Self.approveSettle, injectedReason() == nil else { return true }
            }
            let start = key == .accept && highlighted == 1
            review = nil
            answerReview(start)
            return true
        }
        if key == .deny {
            if decision != nil { flashAndAnswerDecision(nil, source: .key) } else { flashAndAnswerConfirm(false, source: .key) }
            return true
        }
        guard !isRepeat, clock() - since >= Self.approveSettle, injectedReason() == nil else { return true }
        let ids = decision.map { $0.options.map(\.id) } ?? [0, 1]
        switch key {
        case .previous, .next:
            let at = highlighted.flatMap { ids.firstIndex(of: $0) } ?? 0
            highlighted = ids[(at + (key == .next ? 1 : ids.count - 1)) % ids.count]
            let label = decision?.options.first { $0.id == highlighted }?.label ?? (highlighted == 1 ? (reviewing ? "Start" : "Approve") : (reviewing ? "Cancel" : "Deny"))
            Announcer.shared.announce(label, high: true)
        case .choice(let n):
            guard decision?.options.contains(where: { $0.id == n }) == true else { return true }
            highlighted = n
            flashAndAnswerDecision(n, source: .key)
        case .accept:
            guard let pick = highlighted else { return true }
            if decision != nil { flashAndAnswerDecision(pick, source: .key) } else { flashAndAnswerConfirm(pick == 1, source: .key) }
        case .deny: break
        }
        return true
    }

    public func requestConfirm(id: String, summary: String, countdown: Double) {
        dropKeys()
        confirm = Confirm(id: id, summary: summary, total: max(1, countdown), start: clock())
        set(state: .waiting, text: "Waiting for you")
        Announcer.shared.announce("Colleo asks to \(summary.lowercased()). Allow it within \(Int(countdown)) seconds?", high: true)
    }

    /// The question is over, answered elsewhere: its card goes, nothing is sent.
    public func settle(_ id: String) {
        guard confirm?.id == id || decision?.id == id || clarify?.id == id else { return }
        if confirm?.id == id { confirm = nil }
        if decision?.id == id { decision = nil }
        if clarify?.id == id { clarify = nil }
        dropKeys()
        set(state: .working, text: "Working")
    }

    /// A "no" always counts. A "yes" counts only from the user: never in the
    /// first `approveSettle` seconds, never from input Colleo posted.
    public func answerConfirm(_ approved: Bool, source: ConfirmSource = .program) {
        guard let c = confirm else { return }
        if approved {
            if let why = Self.approvalRefusal(sinceShown: clock() - c.start, injected: injectedReason()) {
                onLog?("confirmation \(c.id): approval by \(source.rawValue) ignored: \(why)")
                return
            }
            onLog?("confirmation \(c.id) approved (\(source.rawValue))")
        }
        confirm = nil
        dropKeys()
        if !approved { cancelPreview() }  // declined or timed out: the previewed line will not run
        onConfirm?(c.id, approved)
        set(state: approved ? .working : .idle)
    }

    public func requestClarify(id: String, prompt: String, countdown: Double = 120) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        clarify = Clarify(id: id, prompt: trimmed, total: max(1, countdown), start: clock())
        set(state: .waiting, text: "Waiting for you")
        Announcer.shared.announce("Colleo asks: \(trimmed)", high: true)
    }

    /// Answering (`text != nil`) sends the user's clarification to the running task;
    /// skipping (`nil`) resumes with no answer so the agent chooses safely.
    public func answerClarify(_ text: String?, source: ConfirmSource = .key) {
        guard let q = clarify else { return }
        let cleaned = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let reply = (cleaned?.isEmpty == false) ? cleaned : nil
        clarify = nil
        if let reply {
            onLog?("clarify \(q.id) answered (\(source.rawValue), \(reply.count) chars)")
        } else {
            onLog?("clarify \(q.id) skipped (\(source.rawValue))")
        }
        onClarify?(q.id, reply)
        set(state: reply != nil ? .working : .idle)
    }

    public func hoverClarify(_ inside: Bool) {
        guard var q = clarify else { return }
        let t = Self.now
        if inside, q.hoverStart == nil { q.hoverStart = t }
        if !inside, let h = q.hoverStart { q.pausedFor += t - h; q.hoverStart = nil }
        clarify = q
    }

    public func hoverConfirm(_ inside: Bool) {
        guard var c = confirm else { return }
        let t = Self.now
        if inside, c.hoverStart == nil { c.hoverStart = t }
        if !inside, let h = c.hoverStart { c.pausedFor += t - h; c.hoverStart = nil }
        confirm = c
    }

    public func requestDecision(id: String, prompt: String, options: [String], countdown: Double) {
        let clamped = Array(options.prefix(4))
        guard clamped.count >= 2 else { return }
        dropKeys()
        let items = clamped.enumerated().map { DecisionOption(id: $0.offset + 1, label: $0.element) }
        decision = Decision(id: id, prompt: prompt, options: items, total: max(1, countdown), start: clock())
        set(state: .waiting, text: "Waiting for you")
        Announcer.shared.announce("Colleo asks: \(prompt)", high: true)
    }

    /// Cancelling (`choice == nil`) always counts. Choosing an option enforces
    /// the same settle window and injected-input guard as `answerConfirm`.
    public func answerDecision(_ choice: Int?, source: ConfirmSource = .program) {
        guard let d = decision else { return }
        var pickedLabel: String? = nil
        if let choice {
            guard let option = d.options.first(where: { $0.id == choice }) else { return }
            if let why = Self.approvalRefusal(sinceShown: clock() - d.start, injected: injectedReason()) {
                onLog?("decision \(d.id): choice \(choice) by \(source.rawValue) ignored: \(why)")
                return
            }
            pickedLabel = option.label
            onLog?("decision \(d.id) chose \(choice) (\(source.rawValue))")
        }
        decision = nil
        dropKeys()
        onDecision?(d.id, choice, pickedLabel)
        set(state: choice != nil ? .working : .idle)
    }

    public func hoverDecision(_ inside: Bool) {
        guard var d = decision else { return }
        let t = Self.now
        if inside, d.hoverStart == nil { d.hoverStart = t }
        if !inside, let h = d.hoverStart { d.pausedFor += t - h; d.hoverStart = nil }
        decision = d
    }

    /// Briefly flashes the chosen button in the UI so keyboard-triggered
    /// decisions register visually before executing (same safety guards).
    public func flashAndAnswerDecision(_ choice: Int?, source: ConfirmSource = .key, delay: Double = 0.13) {
        guard let d = decision else { return }
        if let choice {
            guard d.options.contains(where: { $0.id == choice }) else { return }
            if let why = Self.approvalRefusal(sinceShown: clock() - d.start, injected: injectedReason()) {
                onLog?("decision \(d.id): choice \(choice) by \(source.rawValue) ignored: \(why)")
                return
            }
            activeOptionFlash = choice
        } else {
            cancelFlash = true
        }
        if Theme.Motion.reduce || delay <= 0 {
            activeOptionFlash = nil
            cancelFlash = false
            answerDecision(choice, source: source)
            return
        }
        let targetID = d.id
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.activeOptionFlash = nil
            self.cancelFlash = false
            guard self.decision?.id == targetID else { return }
            self.answerDecision(choice, source: source)
        }
    }

    /// Briefly flashes Cancel (`×`) or Confirm (`✓`) in the UI before executing.
    /// Rejects early or injected approvals immediately without flashing.
    public func flashAndAnswerConfirm(_ approved: Bool, source: ConfirmSource = .key, delay: Double = 0.13) {
        guard let c = confirm else { return }
        if approved {
            if let why = Self.approvalRefusal(sinceShown: clock() - c.start, injected: injectedReason()) {
                onLog?("confirmation \(c.id): approval by \(source.rawValue) ignored: \(why)")
                return
            }
            confirmFlash = true
        } else {
            cancelFlash = true
        }
        if Theme.Motion.reduce || delay <= 0 {
            confirmFlash = false
            cancelFlash = false
            answerConfirm(approved, source: source)
            return
        }
        let targetID = c.id
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.confirmFlash = false
            self.cancelFlash = false
            guard self.confirm?.id == targetID else { return }
            self.answerConfirm(approved, source: source)
        }
    }

    public func setMicLevel(_ level: Double) { rawLevel = min(1, max(0, level)) }

    public func draw(_ i: Ink) {
        ink.append(i)
        if ink.count > 24 { ink.removeFirst(ink.count - 24) }
    }

    /// `clear`, and Esc: every drawing goes at once.
    public func clearInk() {
        if !ink.isEmpty { ink.removeAll() }
        holdUntil = nil
        tracePath = nil
    }

    /// While set and in the future, the companion stays where it landed
    /// instead of following the pointer (a Guide point).
    public private(set) var holdUntil: Double?

    /// Guide: fly to a target and stay there for `hold` seconds. The user's
    /// real pointer never moves: only the overlay does.
    public func point(to target: CGPoint, hold: Double = BuddyModel.guideInkSeconds) {
        fly(to: target)
        holdUntil = Self.now + hold + (flight?.duration ?? 0)
    }

    /// The current flight (or where it parked) is a gate preview: nothing was
    /// clicked, so it lands with no ripple and `cancelPreview` takes it back.
    public private(set) var previewing = false
    /// Whether the current flight ends with a click ripple.
    var flightRipples = true

    /// The gate is deciding a line that acts at `target`: fly there now, as
    /// feedback only. No ripple on landing; the line itself, if it comes,
    /// flies again with the normal `fly(to:)`.
    public func preview(to target: CGPoint) {
        fly(to: target)
        flightRipples = false
        previewing = true
    }

    /// The previewed line will not run (blocked, declined, timed out, stopped,
    /// or dropped by the brain): end the flight and go back to the pointer,
    /// instead of staying parked on a target nothing acts on. No ripple.
    public func cancelPreview(pointer: CGPoint = Displays.pointer) {
        guard previewing else { return }
        previewing = false
        holdUntil = nil
        let home = CGPoint(x: pointer.x + Theme.Buddy.restOffset.width, y: pointer.y + Theme.Buddy.restOffset.height)
        var p = pose
        p.trail = []
        p.tilt = 0
        p.scale = 1
        if Theme.Motion.reduce {
            p.tip = home
            flight = nil
        } else {
            flight = Flight.plan(from: p.tip, to: home, at: Self.now)
        }
        pose = p
        flightRipples = false
    }

    /// Fly the tip to a global point; `then` runs 50 ms after landing (the click).
    public func fly(to target: CGPoint, then: (() -> Void)? = nil) {
        let t = Self.now
        holdUntil = nil
        previewing = false
        flightRipples = true
        if Theme.Motion.reduce {
            pose.tip = target
            flight = nil
            if let then { landing.append((t + 0.15, then)) }
            return
        }
        flight = Flight.plan(from: pose.tip, to: target, at: t)
        if let then, let f = flight { landing.append((f.startTime + f.duration + 0.05, then)) }
    }

    /// Ink: fly to the start of `points`, then move along them for `duration`
    /// seconds, like a hand holding the pen. Returns when the ink starts
    /// (seconds from now). Reduce Motion: no flight, no trace, 0.
    @discardableResult
    public func trace(_ points: [CGPoint], duration: Double) -> Double {
        guard let first = points.first, !Theme.Motion.reduce else { return 0 }
        fly(to: first)
        let t = Self.now
        let begin = (flight.map { $0.startTime + $0.duration } ?? t) + 0.05
        tracePath = (points, begin, duration)
        holdUntil = begin + duration + 1.5
        return begin - t
    }

    var tracePath: (points: [CGPoint], start: Double, duration: Double)?

    /// Async variant for the executor: returns once the Drop has landed.
    public func flyAndLand(to target: CGPoint) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { self.fly(to: target) { c.resume() } }
        }
    }

    public func clickRipple(at p: CGPoint) { ripple = (p, Self.now) }

    // MARK: - Frame step

    public func advance(pointer: CGPoint, now t: Double = BuddyModel.now) {
        let dt = lastAdvance == 0 ? 1.0 / 60 : min(0.05, t - lastAdvance)
        lastAdvance = t
        var p = pose
        p.time = t
        // mic level: 40 ms attack, 180 ms release
        let tau = rawLevel > micLevel ? 0.04 : 0.18
        let lv = micLevel + (rawLevel - micLevel) * (1 - exp(-dt / tau))
        if abs(lv - micLevel) > 0.002 { micLevel = lv }

        if let tr = tracePath, t >= tr.start, flight.map({ $0.finished(at: t) }) ?? true {
            flight = nil  // landed on the pen's start
            let done = t >= tr.start + tr.duration
            p.tip = (done ? tr.points.last : Polyline.point(tr.points, at: (t - tr.start) / max(tr.duration, 0.01))) ?? p.tip
            p.trail = []
            p.tilt = 0
            p.scale = 1
            if done { tracePath = nil }
        } else if let f = flight {
            let pz = f.pose(at: t)
            p.tip = pz.point
            p.tilt = pz.tilt
            p.scale = pz.scale
            p.trail = f.trail(at: t).enumerated().map { TrailDot(id: $0.offset, point: $0.element.0, size: $0.element.1, alpha: $0.element.2) }
            if f.finished(at: t) {
                flight = nil
                p.trail = []
                p.tilt = 0
                p.scale = 1
                if flightRipples { clickRipple(at: f.end) }
            }
        } else if followPointer && state != .working && state != .waiting && !(holdUntil.map { t < $0 } ?? false) {
            // Critically-damped-ish spring toward pointer + rest offset.
            let target = CGPoint(x: pointer.x + Theme.Buddy.restOffset.width, y: pointer.y + Theme.Buddy.restOffset.height)
            let k = 120.0, damp = 2 * sqrt(k) * 0.72
            let ax = k * (target.x - p.tip.x) - damp * velocity.x
            let ay = k * (target.y - p.tip.y) - damp * velocity.y
            velocity = CGPoint(x: velocity.x + ax * dt, y: velocity.y + ay * dt)
            p.tip = CGPoint(x: p.tip.x + velocity.x * dt, y: p.tip.y + velocity.y * dt)
            p.trail = []
        }
        // landing callbacks
        if !landing.isEmpty {
            let due = landing.filter { $0.0 <= t }
            landing.removeAll { $0.0 <= t }
            due.forEach { $0.1() }
        }
        // idle breathing 2 s after the last state change
        if !Theme.Motion.reduce, flight == nil, t - lastStateChange > 2 {
            p.breath = (1 - cos(2 * .pi * (t - lastStateChange - 2) / Theme.Buddy.breathPeriod)) / 2
        } else {
            p.breath = 0
        }
        // error shake: 3 cycles, 6 pt, 0.4 s
        if let e = errorStart, t - e < 0.4, !Theme.Motion.reduce {
            p.shake = 6 * sin((t - e) / 0.4 * 3 * 2 * .pi) * (1 - (t - e) / 0.4)
        } else {
            p.shake = 0
        }
        if let r = stateReset, t > r { stateReset = nil; afterNotice() }
        if let b = bubble, b.expired(at: t) { bubble = nil }
        if let c = confirm, c.remaining(at: t) <= 0 { answerConfirm(false) }  // time-out means no
        if let d = decision, d.remaining(at: t) <= 0 { answerDecision(nil) }  // time-out cancels
        if let q = clarify, q.remaining(at: t) <= 0 { answerClarify(nil, source: .program) }  // time-out skips
        if ink.contains(where: { $0.until < t }) { ink.removeAll { $0.until < t } }
        if let h = holdUntil, t >= h { holdUntil = nil; velocity = .zero }
        if let r = ripple, t - r.time > 0.6 { ripple = nil }
        if let b = burstStart, t - b > 0.7 { burstStart = nil }
        pose = p
    }
}

/// VoiceOver announcements, throttled to one per 1.5 s (high priority skips the throttle).
public final class Announcer {
    public static let shared = Announcer()
    var last: Double = 0
    public func announce(_ text: String, high: Bool = false) {
        let t = CACurrentMediaTime()
        guard high || t - last > 1.5 else { return }
        last = t
        let priority: NSAccessibilityPriorityLevel = high ? .high : .medium
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: priority.rawValue])
    }
}
