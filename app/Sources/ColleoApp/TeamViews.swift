import AppKit
import ColleoClient
import ColleoCore
import SwiftUI

private typealias TP = Theme.Palette

// MARK: - Faces

/// A colleague's face: a glass orb in their colour that thinks, talks or looks stuck.
struct ColleagueOrb: View {
    enum Mood { case calm, thinking, talking, stuck }
    var color: String?
    var size: CGFloat = 34
    var mood: Mood = .calm
    var still = false
    /// Where the eyes look, up to 1 in each direction.
    var gaze = CGSize.zero

    static let colors: [(name: String, hex: UInt32)] = [
        ("coral", 0xFF7246), ("blue", 0x5E9BFF), ("green", 0x2FB981), ("violet", 0x9A7BFF),
        ("amber", 0xF2A93B), ("teal", 0x2AB3C0), ("pink", 0xF0709F), ("slate", 0x8390A6),
    ]
    static func tint(_ name: String?) -> Color {
        Color(nsColor: NSColor(hex: colors.first { $0.name == name }?.hex ?? 0x8390A6))
    }

    var body: some View {
        if still || Theme.Motion.reduce || (mood == .calm && size < 40) {
            face(blink: 1, scale: 1)
        } else {
            // A calm face only blinks: two pictures every 4.6 s, not thirty a second.
            TimelineView(FaceClock(blinks: mood != .talking && mood != .thinking)) { t in
                let s = t.date.timeIntervalSinceReferenceDate
                let shut = s.truncatingRemainder(dividingBy: 4.6) < 0.13 && mood != .stuck
                face(blink: shut ? 0.1 : 1, scale: mood == .talking ? 1 + 0.035 * sin(s * 9) * sin(s * 3.1) : 1,
                     look: mood == .thinking ? sin(s * 1.3) : 0)
            }
        }
    }

    private func face(blink: CGFloat, scale: CGFloat, look: Double = 0) -> some View {
        let c = Self.tint(color)
        let eye: CGSize = mood == .stuck ? CGSize(width: size * 0.15, height: size * 0.075) : CGSize(width: size * 0.095, height: size * 0.20)
        return ZStack {
            Circle().fill(c)
            Circle().fill(RadialGradient(colors: [.white.opacity(0.42), .clear], center: UnitPoint(x: 0.5, y: 0.36), startRadius: 0, endRadius: size * 0.52))
            Circle().fill(RadialGradient(colors: [.clear, .black.opacity(0.24)], center: UnitPoint(x: 0.5, y: 0.38), startRadius: size * 0.36, endRadius: size * 0.62))
            Ellipse().fill(LinearGradient(colors: [.white.opacity(0.85), .white.opacity(0)], startPoint: .top, endPoint: .bottom))
                .frame(width: size * 0.56, height: size * 0.32).offset(y: -size * 0.27)
            HStack(spacing: size * 0.13) {
                ForEach(0..<2, id: \.self) { _ in
                    Capsule().fill(Color(nsColor: NSColor(hex: 0x17181D))).frame(width: eye.width, height: eye.height * blink)
                }
            }
            .offset(x: size * 0.11 * gaze.width, y: size * 0.09 * gaze.height)
            .offset(x: size * 0.05 * look, y: mood == .thinking ? -size * 0.07 : mood == .stuck ? size * 0.05 : 0)
            Circle().strokeBorder(.white.opacity(0.4), lineWidth: max(0.5, size * 0.02))
        }
        .frame(width: size, height: size)
        .scaleEffect(scale)
        .accessibilityHidden(true)
    }
}

/// The one strong button on a page.
struct TeamButton: View {
    let title: String
    var quiet = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(quiet ? TP.ink : TP.surface).fixedSize()
                .padding(.horizontal, 18).frame(height: 34)
                .background(Capsule().fill(quiet ? TP.ink.opacity(0.08) : TP.ink))
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
    }
}

/// For what should never happen by a slip: it fills while held and acts when
/// full. With the keyboard or VoiceOver it asks once more instead.
struct HoldButton: View {
    static let seconds = 1.2
    let title: String
    let question: String
    let action: () -> Void
    @ViewState private var held = false
    @ViewState private var tooShort = false
    @ViewState private var asks = false

    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(TP.surface).fixedSize()
                .padding(.horizontal, 18).frame(height: 34)
                .background {
                    ZStack(alignment: .leading) {
                        TP.ink
                        Rectangle().fill(OB.ok).scaleEffect(x: held ? 1 : 0, anchor: .leading)
                            .animation(held ? .linear(duration: Self.seconds) : .easeOut(duration: 0.2), value: held)
                    }
                }
                .clipShape(Capsule()).contentShape(Capsule())
                .scaleEffect(held && !Theme.Motion.reduce ? 0.97 : 1).animation(.easeOut(duration: 0.12), value: held)
                .onLongPressGesture(minimumDuration: Self.seconds, maximumDistance: 40) {
                    held = false
                    tooShort = false
                    action()
                } onPressingChanged: { on in
                    if held, !on { tooShort = true }
                    held = on
                }
                .focusable().onKeyPress(keys: [.return, .space]) { _ in asks = true; return .handled }
                .accessibilityRepresentation { Button(title) { asks = true } }
            if tooShort { Text("Keep holding until it is full").font(.system(size: 13)).foregroundStyle(TP.ink2).transition(.opacity) }
        }
        .confirmationDialog(question, isPresented: $asks) { Button(title, action: action) }
    }
}

/// Every tool with its models, for a colleague who is already in the team.
struct ColleagueModelMenu<L: View>: View {
    @ObservedObject var team: TeamModel
    let who: TeamColleague
    @ViewBuilder let label: () -> L

    var body: some View {
        Menu {
            ForEach(team.engines, id: \.self) { e in
                Menu(TeamPane.engineName(e)) { ModelChoices(team: team, engine: e, picked: who.engine == e ? who.model ?? "" : nil) { team.work(who, with: e, $0) } }
            }
        } label: { label() }
    }
}

/// Who does a step of a plan, and with which model. The colleague's own model
/// unless the user picks another one for this step alone.
struct StepWorkerMenu<L: View>: View {
    @ObservedObject var team: TeamModel
    let who: String
    let engine: String
    let model: String
    /// Somebody works on it now: only the model can change.
    var underWay = false
    let pick: (_ who: String, _ engine: String, _ model: String) -> Void
    @ViewBuilder let label: () -> L

    var body: some View {
        Menu {
            if !underWay {
                Section("Who does it") {
                    ForEach(team.colleagues, id: \.key) { c in
                        Toggle(c.role.map { $0.isEmpty ? c.name : "\(c.name), \($0)" } ?? c.name,
                               isOn: Binding(get: { c.key == who }, set: { _ in pick(c.key, c.key == who ? engine : "", c.key == who ? model : "") }))
                    }
                }
            }
            Section("Model for this step") {
                if let c = team.colleague(who) {
                    Toggle(tr("Same as always") + ": " + team.modelName(c), isOn: Binding(get: { engine.isEmpty }, set: { _ in pick(who, "", "") }))
                }
                ForEach(team.engines, id: \.self) { e in
                    Menu(TeamPane.engineName(e)) { ModelChoices(team: team, engine: e, picked: engine == e ? model : nil) { pick(who, e, $0) } }
                }
            }
        } label: { label() }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Change who does this step, or the model for it")
    }
}

/// One tool's models, its own choice first.
struct ModelChoices: View {
    @ObservedObject var team: TeamModel
    let engine: String
    let picked: String?
    let pick: (String) -> Void

    var body: some View {
        let list = team.models(of: engine)
        line("Chosen by \(TeamPane.engineName(engine))", "")
        if !list.isEmpty { Divider() }
        ForEach(list) { m in line(m.title, m.id) }
        if let picked, !picked.isEmpty, !list.contains(where: { $0.id == picked }) { line(picked, picked) }
    }

    private func line(_ title: String, _ id: String) -> some View {
        Toggle(title, isOn: Binding(get: { picked == id }, set: { _ in pick(id) }))
    }
}

/// Side by side, and on the next line when there is no room.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    private func places(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var at = CGPoint.zero, line: CGFloat = 0, widest: CGFloat = 0, out: [CGPoint] = []
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if at.x > 0, at.x + s.width > width { at = CGPoint(x: 0, y: at.y + line + spacing); line = 0 }
            out.append(at)
            widest = max(widest, at.x + s.width)
            at.x += s.width + spacing
            line = max(line, s.height)
        }
        return (out, CGSize(width: widest, height: at.y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        places(proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, places(bounds.width, subviews).points) {
            v.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }
}

/// Glass behind a whole window.
struct TeamGlass: View {
    var body: some View {
        ZStack {
            NativeGlassBackdrop(material: .popover, blendingMode: .behindWindow)
            Rectangle().fill(TP.materialTint)
        }
        .ignoresSafeArea()
    }
}

extension Array where Element: Hashable {
    func unique() -> [Element] { var seen = Set<Element>(); return filter { seen.insert($0).inserted } }
}

// MARK: - Meeting

struct MeetingView: View {
    @ObservedObject var team: TeamModel
    @ViewState private var typed = ""

    var body: some View {
        Group {
            if let m = team.now?.meeting {
                HStack(spacing: 0) {
                    stage(m)
                    Rectangle().fill(TP.hairline).frame(width: 1).ignoresSafeArea()
                    minutes(m).frame(width: 300)
                }
            } else {
                Text("The meeting is over.").font(.system(size: 15)).foregroundStyle(TP.ink2).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 820, idealWidth: 980, maxWidth: .infinity, minHeight: 500, idealHeight: 600, maxHeight: .infinity)
        .background(TeamGlass())
    }

    private func stage(_ m: TeamMeeting) -> some View {
        VStack(spacing: 0) {
            Spacer()
            HStack(alignment: .bottom, spacing: m.members.count > 4 ? 26 : 48) {
                ForEach(m.members, id: \.self) { id in
                    let live = m.state == "live", talks = live && team.speaking == id, turn = live && m.speaking == id && team.speaking == nil
                    VStack(spacing: 5) {
                        ColleagueOrb(color: team.colleague(id)?.color, size: talks ? 150 : 84, mood: talks ? .talking : turn ? .thinking : .calm)
                        Text(team.name(id)).font(.system(size: 15, weight: .semibold)).foregroundStyle(TP.ink).padding(.top, 8)
                        Text(talks ? "Speaking" : turn ? "Thinking" : "Work paused").font(.system(size: 13)).foregroundStyle(TP.ink2)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .animation(SpotlightMotion.morph, value: team.speaking)
            Text(m.state == "minutes" ? "One moment…" : m.state != "live" ? "Check the notes. Then everyone goes back to work." : team.caption.isEmpty ? "Just talk. Say a name to ask someone directly." : team.caption)
                .font(.system(size: 20)).foregroundStyle(team.caption.isEmpty ? TP.ink2 : TP.ink).multilineTextAlignment(.center)
                .lineLimit(4).minimumScaleFactor(0.7).frame(maxWidth: 480, minHeight: 84).padding(.top, 30)
            Spacer()
            if m.state == "live" {
                HStack(spacing: 12) {
                    Button { team.muted.toggle() } label: {
                        Image(systemName: team.muted ? "mic.slash.fill" : "mic.fill").font(.system(size: 18, weight: .medium))
                            .foregroundStyle(team.muted ? TP.cutaway : TP.ink).frame(width: 48, height: 48)
                            .spotlightGlass(Circle(), emphasized: team.hearing)
                    }
                    .buttonStyle(.plain).accessibilityLabel(team.muted ? "Unmute" : "Mute")
                    TextField("Or type…", text: $typed).textFieldStyle(.plain).font(.system(size: 14)).foregroundStyle(TP.ink)
                        .padding(.horizontal, 17).frame(width: 230, height: 48).spotlightGlass(Capsule())
                        .onSubmit { team.sayInMeeting(typed); typed = "" }
                    TeamButton(title: "End meeting") { team.send(TeamCommand("meeting.end")) }
                }
                .padding(.bottom, 24)
            }
        }
        .padding(.horizontal, 30).frame(maxWidth: .infinity)
    }

    private func minutes(_ m: TeamMeeting) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(m.state == "live" ? "Decided so far" : "What you decided").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(TP.ink)
            if m.state == "minutes" { ProgressView("Writing the notes…").controlSize(.small).font(.system(size: 13.5)).foregroundStyle(TP.ink2) }
            else if m.decisions.isEmpty { Text(m.state == "live" ? "Nothing yet" : "Nothing").font(.system(size: 13.5)).foregroundStyle(TP.ink2) }
            ForEach(Array(m.decisions.enumerated()), id: \.offset) { _, d in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    ColleagueOrb(color: team.colleague(d.who)?.color, size: 18).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }
                    Text(d.text).font(.system(size: 13.5)).foregroundStyle(TP.ink).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine).accessibilityLabel("\(team.name(d.who)): \(d.text)")
            }
            if !m.open.isEmpty {
                Text("Still open").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(TP.ink).padding(.top, 14)
                ForEach(m.open, id: \.self) { Text($0).font(.system(size: 13.5)).foregroundStyle(TP.ink2).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer()
            if m.state == "summary" {
                TeamButton(title: m.decisions.isEmpty ? "Back to work" : "Confirm, back to work") { team.send(TeamCommand("meeting.end", ok: true)) }
                if !m.decisions.isEmpty {
                    Button("Drop these notes") { team.send(TeamCommand("meeting.end")) }
                        .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(TP.ink2)
                }
            }
        }
        .padding(22).frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Island

/// Black, grown out of the notch: how the whole project is going.
struct IslandView: View {
    enum Look: Equatable {
        case resting, open
        case news(TeamNews)
        case ask(TeamProject.Ask)
    }

    @ObservedObject var team: TeamModel
    /// The notch's width; 0 on a screen without one.
    var notch: CGFloat = 0
    var bar: CGFloat = 34
    var forced: Look?
    @ViewState private var hovered = false

    static let room = CGSize(width: 580, height: 330)

    private var look: Look {
        if let forced { return forced }
        if let a = team.pendingAsk { return .ask(a) }
        if hovered { return .open }
        if let n = team.news { return .news(n) }
        return .resting
    }

    private var width: CGFloat { width(look) }
    private func width(_ look: Look) -> CGFloat {
        switch look {
        case .resting: return notch > 0 ? notch + 156 : 176
        case .news: return max(430, notch + 190)
        case .ask: return max(470, notch + 230)
        case .open: return max(500, notch + 230)
        }
    }

    private var round: CGFloat { look == .resting ? (notch > 0 ? 14 : bar / 2) : 26 }
    private static let soft = Color(nsColor: NSColor(hex: 0xA9AFBB))
    private static let hold = Color(nsColor: NSColor(hex: 0xFFB340))

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: notch > 0 ? 0 : min(round, 16), bottomLeadingRadius: round, bottomTrailingRadius: round,
                                           topTrailingRadius: notch > 0 ? 0 : min(round, 16), style: .continuous)
        VStack(spacing: 0) {
            if let p = team.followed {
                VStack(spacing: 0) {
                    strip(p).frame(width: width, height: bar)
                    // At its final width from the first frame: nothing wraps
                    // again while the black grows over it.
                    Group {
                        switch look {
                        case .resting: EmptyView()
                        case .news(let n): text(n.text, team.underWay.count > 1 ? p.title : n.kind == "present" ? "Click to watch" : nil).padding(.bottom, 16)
                        case .ask(let a): question(a).padding(.bottom, 16)
                        case .open:
                            VStack(spacing: 0) {
                                whole(p)
                                rest(p).padding(.bottom, 18)
                            }
                        }
                    }
                    .frame(width: look == .resting ? nil : width(look))
                    .transition(Self.unfold)
                }
                .frame(width: width)
                .background(shape.fill(.black))
                .clipShape(shape)
                .contentShape(shape)
                .onHover { hovered = $0 }
                .onTapGesture { if case .news(let n) = look { team.opened(n) } else { team.show(p.id) } }
                .animation(SpotlightMotion.morph, value: look)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, notch > 0 ? 0 : 3)
        .frame(width: Self.room.width, height: Self.room.height)
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project progress")
    }

    /// Comes in once there is room for it, and is gone before the room is.
    private static let unfold: AnyTransition = Theme.Motion.reduce ? .opacity : .asymmetric(
        insertion: .opacity.combined(with: .offset(y: -8)).animation(.easeOut(duration: 0.2).delay(0.09)),
        removal: .opacity.animation(.easeOut(duration: 0.09)))

    private func strip(_ p: TeamProject) -> some View {
        HStack {
            HStack(spacing: -5) {
                switch look {
                case .news(let n) where team.colleague(n.who) != nil: ColleagueOrb(color: team.colleague(n.who)?.color, size: 19)
                case .ask(let a): ColleagueOrb(color: team.colleague(a.who)?.color, size: 19, mood: .stuck)
                default:
                    ForEach(p.members.prefix(3)) { d in
                        ColleagueOrb(color: team.colleague(d.id)?.color, size: 19, mood: team.mood(d.id))
                            .background(Circle().fill(.black).padding(-1.5))
                    }
                }
            }
            Spacer(minLength: 0)
            if case .ask = look {
                Text("Needs you").foregroundStyle(Self.hold).fixedSize().transition(.opacity)
            } else {
                HStack(spacing: 7) {
                    Text(p.state == "paused" ? "Paused" : "\(Int((p.progress * 100).rounded()))%").monospacedDigit().fixedSize()
                    // The same ring in every look, so it moves with the edge
                    // instead of going away and coming back.
                    if p.state != "paused" {
                        Circle().stroke(.white.opacity(0.24), lineWidth: 2.6)
                            .overlay(Circle().trim(from: 0, to: p.progress).stroke(.white, style: StrokeStyle(lineWidth: 2.6, lineCap: .round)).rotationEffect(.degrees(-90)))
                            .frame(width: 14, height: 14)
                            .animation(SpotlightMotion.content, value: p.progress)
                    }
                }
                .transition(.opacity)
            }
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 14)
    }

    private func text(_ main: String, _ more: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(main).font(.system(size: 14, weight: .medium)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if let more { Text(more).font(.system(size: 12.5)).foregroundStyle(Self.soft) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 5)
    }

    private func question(_ a: TeamProject.Ask) -> some View {
        HStack(spacing: 10) {
            text(a.prompt, team.underWay.count > 1 && team.followed != nil ? "\(team.name(a.who)) waits for your answer in \(team.followed!.title)" : "\(team.name(a.who)) waits for your answer").padding(.trailing, -20)
            Button { team.putAside.insert(a.id) } label: {
                Text("Later").font(.system(size: 13, weight: .medium)).foregroundStyle(Self.soft).padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("It stays on the dashboard")
            pill("Answer") { team.answer(a) }
        }
        .padding(.trailing, 18)
    }

    private func pill(_ t: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(.system(size: 13, weight: .semibold)).foregroundStyle(.black).padding(.horizontal, 16).frame(height: 32)
                .background(Capsule().fill(.white)).contentShape(Capsule())
        }
        .buttonStyle(.plain).fixedSize()
    }

    private func whole(_ p: TeamProject) -> some View {
        let done = p.steps.filter { $0.status == "done" }.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(p.title).font(.system(size: 16.5, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 10)
                Text("\(done) of \(p.steps.count) steps").font(.system(size: 12.5)).foregroundStyle(Self.soft)
            }
            HStack(spacing: 5) {
                ForEach(p.steps) { s in
                    let part = s.status == "done" ? 1 : s.details.isEmpty ? (s.status == "working" ? 0.3 : 0)
                        : Double(s.details.filter(\.done).count) / Double(s.details.count)
                    GeometryReader { g in
                        Capsule().fill(.white.opacity(0.2))
                        Capsule().fill(s.status == "done" ? .white : ColleagueOrb.tint(team.colleague(s.who)?.color))
                            .frame(width: part > 0 ? max(6, g.size.width * part) : 0)
                    }
                    .frame(height: 6)
                }
            }
            HStack {
                Text(p.members.first { $0.state == "working" }.map { "\(team.name($0.id)): \(DashboardView.doing($0))" } ?? DashboardView.line(p))
                    .font(.system(size: 13)).foregroundStyle(Self.soft).lineLimit(2)
                Spacer(minLength: 12)
                pill("Dashboard") { team.show(p.id) }
            }
        }
        .padding(.horizontal, 20).padding(.top, 8)
    }

    /// The other projects under way: one line each.
    @ViewBuilder private func rest(_ p: TeamProject) -> some View {
        let others = team.underWay.filter { $0.id != p.id }.prefix(3)
        if !others.isEmpty {
            VStack(spacing: 2) {
                ForEach(Array(others)) { o in
                    Button { team.show(o.id) } label: {
                        HStack(spacing: 9) {
                            HStack(spacing: -4) { ForEach(o.members.prefix(3)) { ColleagueOrb(color: team.colleague($0.id)?.color, size: 16, still: true) } }
                            Text(o.title).font(.system(size: 13)).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(o.asks.isEmpty ? o.state == "paused" ? "Paused" : "\(Int((o.progress * 100).rounded()))%" : "Needs you")
                                .font(.system(size: 12.5).monospacedDigit()).foregroundStyle(o.asks.isEmpty ? Self.soft : Self.hold)
                        }
                        .frame(height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20).padding(.top, 10)
        }
    }
}

// MARK: - Message bubbles

/// What colleagues say to the user, one bubble each, with a quick answer.
struct BubblesView: View {
    @ObservedObject var team: TeamModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(team.bubbles) { b in
                BubbleView(team: team, bubble: b)
                    .transition(Theme.Motion.reduce ? .opacity : .asymmetric(insertion: .move(edge: .leading).combined(with: .opacity), removal: .opacity))
            }
        }
        .padding(26)
        .animation(SpotlightMotion.morph, value: team.bubbles)
    }
}

private struct BubbleView: View {
    @ObservedObject var team: TeamModel
    let bubble: TeamModel.Bubble
    @ViewState private var hovered = false
    @ViewState private var answering = false
    @ViewState private var words = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 9) {
            ColleagueOrb(color: team.colleague(bubble.who)?.color, size: 38, mood: .talking)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(team.name(bubble.who)).font(.system(size: 13, weight: .semibold)).foregroundStyle(TP.ink)
                    if (team.now?.projects.count ?? 0) > 1, let p = team.now?.projects.first(where: { $0.id == bubble.project }) {
                        Text(p.title).font(.system(size: 12)).foregroundStyle(TP.ink2).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button { team.dismiss(bubble.id) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(TP.ink2).frame(width: 20, height: 20).contentShape(Rectangle()) }
                        .buttonStyle(.plain).opacity(hovered || answering ? 1 : 0).accessibilityLabel("Close")
                }
                Text(bubble.text).font(.system(size: 14.5)).foregroundStyle(TP.ink).lineLimit(6).fixedSize(horizontal: false, vertical: true)
                if answering {
                    TextField("Answer \(team.name(bubble.who))…", text: $words).textFieldStyle(.plain).font(.system(size: 14)).foregroundStyle(TP.ink)
                        .padding(.horizontal, 12).frame(height: 32).background(Capsule().fill(TP.ink.opacity(0.07)))
                        .focused($focused).onSubmit { team.reply(bubble, words) }.onExitCommand { answering = false; hold() }
                } else {
                    HStack(spacing: 14) {
                        Button("Answer") { answering = true; focused = true; hold() }
                        Button("Open the chat") { team.showChat(bubble.project); team.dismiss(bubble.id) }.foregroundStyle(TP.ink2)
                    }
                    .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(TP.ink)
                }
            }
            .padding(.horizontal, 15).padding(.vertical, 12).frame(width: 300, alignment: .leading)
            .spotlightGlass(UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 6, bottomTrailingRadius: 20, topTrailingRadius: 20, style: .continuous), emphasized: true)
        }
        .onHover { hovered = $0; hold() }
        .accessibilityElement(children: .contain).accessibilityLabel("Message from \(team.name(bubble.who))")
    }

    private func hold() { if hovered || answering { team.held.insert(bubble.id) } else { team.held.remove(bubble.id) } }
}

// MARK: - Walkie-talkie

struct WalkieView: View {
    @ObservedObject var team: TeamModel
    @ObservedObject var overlayModel: BuddyModel

    var body: some View {
        if let w = team.walkie {
            HStack(spacing: 13) {
                if let who = w.who {
                    ColleagueOrb(color: team.colleague(who)?.color, size: 32, mood: w.mine ? .calm : .talking)
                } else {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 17)).foregroundStyle(TP.ink2).frame(width: 32)
                }
                Text(w.text).font(.system(size: 16)).foregroundStyle(TP.ink).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if w.mine && w.who == nil {
                    HStack(spacing: 3) {
                        ForEach(0..<5, id: \.self) { i in
                            Capsule().fill(TP.ink).frame(width: 3, height: 5 + 22 * overlayModel.micLevel * [0.5, 0.9, 0.7, 1, 0.6][i])
                        }
                    }
                    .frame(height: 28).animation(.linear(duration: 0.08), value: overlayModel.micLevel)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(width: SpotlightMetrics.totalWidth).frame(minHeight: SpotlightMetrics.height)
            .spotlightGlass(RoundedRectangle(cornerRadius: SpotlightMetrics.height / 2, style: .continuous), emphasized: true)
            .padding(36)
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - The project note

/// The handwritten note for a team project: every step, who does it, what is left.
struct ProjectNoteView: View {
    @ObservedObject var team: TeamModel
    let project: TeamProject

    static let rows = 7
    private static let ink = Color(red: 0.20, green: 0.16, blue: 0.05)
    private static let soft = Color(red: 0.38, green: 0.31, blue: 0.11)
    private static let red = Color(red: 0.64, green: 0.13, blue: 0.09)

    static func window(_ steps: [TeamProject.Step]) -> (shown: ArraySlice<TeamProject.Step>, before: Int, after: Int) {
        guard steps.count > rows else { return (steps[...], 0, 0) }
        let at = steps.firstIndex { $0.status != "done" } ?? steps.count
        let from = min(max(0, at - 1), steps.count - rows)
        return (steps[from..<(from + rows)], from, steps.count - from - rows)
    }

    var body: some View {
        let w = Self.window(project.steps), done = project.steps.filter { $0.status == "done" }.count
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(project.title).font(Handwriting.font(18)).lineLimit(2)
                Spacer(minLength: 6)
                Text(project.state == "paused" ? "Paused" : project.state == "ready" ? "All done" : "\(done) of \(project.steps.count)")
                    .font(Handwriting.font(14)).foregroundStyle(Self.soft).fixedSize()
            }
            if w.before > 0 { small("\(w.before) done before") }
            ForEach(w.shown) { row($0) }
            if w.after > 0 { small("\(w.after) more") }
            ForEach(project.asks.prefix(2)) { a in
                Text("\(team.name(a.who)) asks: \(a.prompt)").font(Handwriting.font(14)).foregroundStyle(Self.red).lineLimit(3)
            }
            ForEach(team.underWay.filter { $0.id != project.id }.prefix(3)) { o in
                HStack(alignment: .firstTextBaseline) {
                    Text(o.title).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(o.asks.isEmpty ? "\(Int((o.progress * 100).rounded()))%" : "needs you").foregroundStyle(o.asks.isEmpty ? Self.soft : Self.red).fixedSize()
                }
                .font(Handwriting.font(14)).foregroundStyle(Self.soft)
            }
            if project.state == "ready" { Text("Your turn: look, then merge").font(Handwriting.font(14)).foregroundStyle(Self.red) }
        }
        .foregroundStyle(Self.ink)
        .padding(.horizontal, 15).padding(.top, 17).padding(.bottom, 14)
        .frame(width: 276, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            UnevenRoundedRectangle(topLeadingRadius: 2, bottomLeadingRadius: 2, bottomTrailingRadius: 16, topTrailingRadius: 2)
                .fill(LinearGradient(colors: PlanNoteView.paper, startPoint: .top, endPoint: .bottom))
                .shadow(color: .black.opacity(0.24), radius: 9, x: 1, y: 6)
        )
        .overlay(alignment: .top) { Rectangle().fill(.black.opacity(0.045)).frame(height: 10) }
        .rotationEffect(.degrees(0.8))
        .padding(EdgeInsets(top: 8, leading: 16, bottom: 22, trailing: 14))
        .accessibilityElement(children: .combine)
    }

    private func small(_ t: String) -> some View {
        Text(t).font(Handwriting.font(13)).foregroundStyle(Self.soft).padding(.leading, 25)
    }

    private func row(_ s: TeamProject.Step) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ColleagueOrb(color: team.colleague(s.who)?.color, size: 17, still: true).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }
                Text(s.title).strikethrough(s.status == "done", color: Self.soft).underline(s.status == "working", color: Self.ink.opacity(0.5))
                    .font(Handwriting.font(15.5)).foregroundStyle(s.status == "done" ? Self.soft : Self.ink).lineLimit(2)
            }
            if s.status == "working" {
                ForEach(Array(s.details.prefix(6).enumerated()), id: \.offset) { _, d in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(d.done ? "✓" : "–").frame(width: 10)
                        Text(d.text).strikethrough(d.done).lineLimit(2)
                    }
                    .font(Handwriting.font(14)).foregroundStyle(Self.soft).padding(.leading, 25)
                }
            }
        }
    }
}

// MARK: - Settings: colleagues

struct TeamPane: View {
    @ObservedObject var team: TeamModel
    @ViewState private var picked: String?
    @ViewState private var name = ""
    @ViewState private var role = ""
    @ViewState private var asksToRemove = false

    static func engineName(_ e: String) -> String { ["claude": "Claude Code", "agy": "AGY", "codex": "Codex"][e] ?? e }
    static func company(_ e: String?) -> String { ["claude": "Anthropic", "agy": "Google", "codex": "OpenAI"][e ?? ""] ?? "its maker" }

    private var current: TeamColleague? { team.colleague(picked) ?? team.colleagues.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                ForEach(team.colleagues) { c in
                    Button { picked = c.id } label: {
                        VStack(spacing: 5) {
                            ColleagueOrb(color: c.color, size: 38)
                            Text(c.name).font(.system(size: 12, weight: c.id == current?.id ? .semibold : .regular)).foregroundStyle(OB.ink).lineLimit(1)
                        }
                        .frame(width: 66, height: 70)
                        .background(RoundedRectangle(cornerRadius: 12).fill(c.id == current?.id ? OB.cardOn : .clear)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(c.id == current?.id ? .isSelected : [])
                }
                if team.colleagues.count < 8, let engine = team.now?.engines.first {
                    Button {
                        let free = ["Mia", "Theo", "Ines", "Noah", "Lena", "Kai", "Ada", "Sam"].first { n in !team.colleagues.contains { $0.name == n } } ?? "New"
                        picked = nil
                        team.send(TeamCommand("colleague.save", colleague: TeamColleague(name: free, role: "", engine: engine)))
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: "plus").font(.system(size: 15, weight: .medium)).frame(width: 38, height: 38).background(Circle().stroke(OB.line, lineWidth: 1.5))
                            Text("Add").font(.system(size: 12))
                        }
                        .foregroundStyle(OB.ink2).frame(width: 66, height: 70).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Add a colleague")
                }
            }
            if let c = current { person(c).id(c.id) } else {
                Text(team.now == nil ? "Connecting…" : team.now?.engines.isEmpty == true
                    ? "Set up one of the tools below to begin." : "No colleagues yet. Add one to hand over real project work.")
                    .font(.system(size: 13)).foregroundStyle(OB.ink2)
            }
            if let why = team.problem { Text(why).font(.system(size: 12.5)).foregroundStyle(Theme.Palette.cutaway) }
            ToolSetupList(state: team.state)
            SettingsCard { VStack(spacing: 0) {
                HStack {
                    Text("Show the project in the island").font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
                    Spacer()
                    Toggle("", isOn: $team.showIsland).labelsHidden().toggleStyle(.switch).tint(OB.action)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                SettingsDivider()
                row("Dashboard animations") {
                    HStack(spacing: 4) {
                        ForEach(MotionFeel.allCases, id: \.self) { f in
                            let on = team.feel == f
                            Button { team.feel = f } label: {
                                Text(f.title).font(.system(size: 12, weight: on ? .semibold : .medium)).foregroundStyle(on ? OB.actionText : OB.ink)
                                    .padding(.horizontal, 11).frame(height: 26).background(Capsule().fill(on ? OB.action : .clear)).contentShape(Capsule())
                            }
                            .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
                SettingsDivider()
                row("Sound when a project is finished or needs you") {
                    Toggle("", isOn: $team.teamSounds).labelsHidden().toggleStyle(.switch).tint(OB.action)
                }
            } }
        }
    }

    private func save(_ c: TeamColleague, _ change: (inout TeamColleague) -> Void) {
        var n = TeamColleague(id: c.id, name: c.name)
        change(&n)
        team.send(TeamCommand("colleague.save", colleague: n))
    }

    private func person(_ c: TeamColleague) -> some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 0) {
                row("Name") {
                    TextField("Name", text: $name).multilineTextAlignment(.trailing).textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(OB.ink).frame(width: 260)
                        .onSubmit { save(c) { $0.name = name } }
                }
                SettingsDivider()
                row("Good at") {
                    TextField("For example design and front end", text: $role).multilineTextAlignment(.trailing).textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(OB.ink).frame(width: 260)
                        .onSubmit { save(c) { $0.role = role } }
                }
                SettingsDivider()
                row("Colour") {
                    HStack(spacing: 6) {
                        ForEach(ColleagueOrb.colors, id: \.name) { x in
                            Button { save(c) { $0.color = x.name } } label: {
                                Circle().fill(ColleagueOrb.tint(x.name)).frame(width: 18, height: 18)
                                    .overlay(Circle().inset(by: -2.5).stroke(OB.ink, lineWidth: c.color == x.name ? 1.5 : 0))
                            }
                            .buttonStyle(.plain).accessibilityLabel(x.name).accessibilityAddTraits(c.color == x.name ? .isSelected : [])
                        }
                    }
                }
                SettingsDivider()
                VStack(alignment: .leading, spacing: 4) {
                    row("Works with") {
                        ModelPicker(state: team.state, sources: team.sources, source: c.engine ?? "", model: c.model ?? "") { team.work(c, with: $0, $1) }
                    }
                    Text("\(c.name) reads the project folder and sends what the work needs to \(Self.company(c.engine)), through your own account.")
                        .font(.caption).foregroundStyle(OB.ink2).padding(.horizontal, 14).padding(.bottom, 10)
                }
                SettingsDivider()
                row("When that plan is used up") { SparePicker(team: team, who: c) }
                SettingsDivider()
                row("Voice") {
                    Menu(SystemSpeech.voices.first { $0.id == c.voice }?.name ?? "Chosen by Colleo") {
                        Button("Chosen by Colleo") { save(c) { $0.voice = "" } }
                        ForEach(SystemSpeech.voices, id: \.id) { v in Button(v.name) { save(c) { $0.voice = v.id } } }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    Button("Listen") { team.voice.say("Hi, I am \(c.name).", who: c.key, voice: c.voice, seat: team.colleagues.firstIndex(of: c) ?? 0) }
                        .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(OB.ink)
                }
                SettingsDivider()
                row("May take the whole screen") {
                    Menu(["allow": "Always", "never": "Never"][c.screen ?? ""] ?? "Asks every time") {
                        Button("Asks every time") { save(c) { $0.screen = "ask" } }
                        Button("Always") { save(c) { $0.screen = "allow" } }
                        Button("Never") { save(c) { $0.screen = "never" } }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                }
                SettingsDivider()
                Button(asksToRemove ? "Really remove \(c.name)?" : "Remove \(c.name)") {
                    if asksToRemove { picked = nil; team.send(TeamCommand("colleague.remove", id: c.id)) }
                    asksToRemove.toggle()
                }
                .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(asksToRemove ? Theme.Palette.cutaway : OB.ink2).padding(14)
            }
        }
        .onAppear { name = c.name; role = c.role ?? "" }
    }

    private func row<C: View>(_ title: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
            Spacer(minLength: 8)
            control()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

// MARK: - Settings: what is remembered

struct MemoryPane: View {
    @ObservedObject var team: TeamModel
    @ObservedObject var state: AppState
    @ViewState private var opened: Set<String> = []
    @ViewState private var editing: Int?
    @ViewState private var draft = ""
    @ViewState private var asksToClear = false

    static let branches: [(key: String, title: String)] = [
        ("person", "About you"), ("style", "How you like things"), ("tools", "Your apps and tools"),
        ("work", "Your work"), ("projects", "Projects"), ("people", "People"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Remember me").font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
                        Text("Only from your own words, kept on this Mac. Colleo sees the names and opens a part when a task needs it.")
                            .font(.caption).foregroundStyle(OB.ink2)
                    }
                    Spacer()
                    Toggle("", isOn: $state.companion.memoryEnabled).labelsHidden().toggleStyle(.switch).tint(OB.action)
                }
                .padding(14)
            }
            if team.facts.isEmpty {
                Text("Nothing yet. Say something like “From now on, answer in German” while you give Colleo a task.")
                    .font(.system(size: 13)).foregroundStyle(OB.ink2)
            } else {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Self.branches.filter { b in team.facts.contains { $0.branch == b.key } }, id: \.key) { b in branch(b.key, b.title) }
                    }
                    .padding(.vertical, 6)
                }
                Button(asksToClear ? "Really forget everything?" : "Forget everything") {
                    if asksToClear { team.send(TeamCommand("memory.clear")) }
                    asksToClear.toggle()
                }
                .buttonStyle(.plain).font(.system(size: 13)).foregroundStyle(asksToClear ? Theme.Palette.cutaway : OB.ink2)
            }
        }
        .onAppear { if state.status == .connected { team.send(TeamCommand("memory.list")) } }
    }

    @ViewBuilder private func branch(_ key: String, _ title: String) -> some View {
        let facts = team.facts.filter { $0.branch == key }, shown = opened.contains(key)
        Button { if shown { opened.remove(key) } else { opened.insert(key) } } label: {
            HStack(spacing: 9) {
                Image(systemName: "arrowtriangle.right.fill").font(.system(size: 8)).foregroundStyle(OB.ink2).rotationEffect(.degrees(shown ? 90 : 0))
                Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(OB.ink)
                Spacer()
                Text("\(facts.count)").font(.system(size: 12.5).monospacedDigit()).foregroundStyle(OB.ink2)
            }
            .padding(.horizontal, 14).frame(height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if shown {
            ForEach(facts) { f in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.name).font(.system(size: 12)).foregroundStyle(OB.ink2)
                        if editing == f.id {
                            TextField("", text: $draft).textFieldStyle(.plain).font(.system(size: 13.5)).foregroundStyle(OB.ink)
                                .onSubmit { team.send(TeamCommand("memory.save", id: f.path, text: draft)); editing = nil }
                        } else {
                            Text(f.value).font(.system(size: 13.5)).foregroundStyle(OB.ink).fixedSize(horizontal: false, vertical: true)
                        }
                        if !f.evidence.isEmpty { Text("You said: “\(f.evidence)”").font(.caption).foregroundStyle(OB.ink2) }
                    }
                    Spacer(minLength: 8)
                    Button(editing == f.id ? "Save" : "Edit") {
                        if editing == f.id { team.send(TeamCommand("memory.save", id: f.path, text: draft)); editing = nil } else { editing = f.id; draft = f.value }
                    }
                    Button("Forget") { team.send(TeamCommand("memory.forget", id: String(f.id))) }
                }
                .buttonStyle(.plain).font(.system(size: 12.5, weight: .medium)).foregroundStyle(OB.ink)
                .padding(.leading, 31).padding(.trailing, 14).padding(.vertical, 6)
            }
        }
    }
}

/// When a face is drawn again: for a talking or thinking one all the time, for
/// any other only when its eyes shut and open.
struct FaceClock: TimelineSchedule {
    let blinks: Bool

    func entries(from start: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        guard blinks else {
            var t = start
            return AnyIterator { defer { t += 1.0 / 30 }; return t }
        }
        var round = (start.timeIntervalSinceReferenceDate / 4.6).rounded(.down), step = 0
        return AnyIterator {
            defer { step += 1; if step == 3 { step = 1; round += 1 } }
            if step == 0 { return start }
            if step == 1 { round += round * 4.6 <= start.timeIntervalSinceReferenceDate ? 1 : 0 }
            // A little inside each part, so rounding never lands on the edge.
            return Date(timeIntervalSinceReferenceDate: round * 4.6 + (step == 1 ? 0.01 : 0.135))
        }
    }
}
