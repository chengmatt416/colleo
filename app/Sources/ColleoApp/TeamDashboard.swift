import AppKit
import ColleoClient
import ColleoCore
import SwiftUI
import UniformTypeIdentifiers

private typealias TP = Theme.Palette

/// The team's window. Home shows every project as a line the colleagues stand
/// on; a project has its plan, its board and its stage. One bar at the bottom
/// takes what the user writes. The chat has a window of its own.
struct DashboardView: View {
    @ObservedObject var team: TeamModel
    var openSettings: () -> Void = {}
    /// On a screen set aside for the dashboard the chat stands next to it.
    var withChat = false

    @StateObject private var motion = TeamMotion()
    @Namespace private var marks

    /// The shown screen, by name.
    private var page: String { form ? "form" : team.home ? "home" : "\(team.tab.rawValue):\(team.project?.id ?? "")" }

    private var form: Bool { team.creating || (team.project == nil && !team.home) }
    private var dark: Bool { !form && !team.home && team.tab == .showcase }

    var body: some View {
        Group {
            if team.colleagues.isEmpty { TeamStart(team: team) } else {
                HStack(spacing: 0) {
                    main
                    if withChat, team.project != nil {
                        TeamChat(team: team, inPage: true).frame(width: 400)
                            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(TP.surface))
                            .padding(.vertical, 24).padding(.trailing, 24)
                    }
                }
            }
        }
        .frame(minWidth: 980, idealWidth: 1240, maxWidth: .infinity, minHeight: 600, idealHeight: 780, maxHeight: .infinity)
        .background {
            ZStack {
                TeamGlass()
                if dark {
                    RadialGradient(colors: [Color(nsColor: NSColor(hex: 0x23262F)), Color(nsColor: NSColor(hex: 0x101116))], center: UnitPoint(x: 0.4, y: 0.4), startRadius: 0, endRadius: 760)
                        .ignoresSafeArea().transition(.opacity)
                }
            }
        }
        .modifier(AlwaysDark(on: dark))
        .environment(\.locale, Locale(identifier: "en_GB"))  // the page is in English, so its times are too
        .animation(Theme.Motion.reduce ? nil : .easeOut(duration: 0.35), value: dark)
        .onAppear { motion.feel = team.feel; motion.enter(page) }
        .onChange(of: team.feel) { _, f in motion.feel = f }
        .onChange(of: team.now) { old, new in motion.react(TeamHappening.between(old, new), new) }
    }

    private var main: some View {
        ZStack(alignment: .bottom) {
            ScrollViewReader { reader in ScrollView {
                ZStack(alignment: .top) {
                    Color.clear.frame(height: 0).id("top")
                    if form { ProjectForm(team: team, project: team.editing ? team.project : nil).id(team.editing ? team.project?.id : "new").frame(maxWidth: 1000, alignment: .leading).transition(.opacity) }
                    else if team.home { HomeView(team: team).environment(\.teamPage, "home").transition(.opacity) }
                    else if let p = team.project {
                        switch team.tab {
                        case .progress: PlanPath(team: team, project: p).id(p.id).frame(maxWidth: 1000).environment(\.teamPage, "Plan:\(p.id)").transition(.opacity)
                        case .board: BoardView(team: team).id(p.id).environment(\.teamPage, "Board:\(p.id)").transition(.opacity)
                        case .showcase: ShowcaseView(team: team, pages: team.state.stage).id(p.id).environment(\.teamPage, "Stage:\(p.id)").transition(.opacity)
                        }
                    }
                }
                .frame(maxWidth: .infinity).padding(.horizontal, 64).padding(.top, 74).padding(.bottom, form ? 40 : 120)
                .overlay(alignment: .topLeading) { FlightsView(motion: motion) }
                .coordinateSpace(.named(TeamMotion.space))
                .animation(.easeOut(duration: 0.24), value: page)
                .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named("dashboard")).origin } action: { motion.origin = $0 }
            }
            .defaultScrollAnchor(.top)
            // Pictures on the Board and the Stage are as high as their width allows: a scroll bar that takes room could come and go forever.
            .scrollIndicators(!form && !team.home && team.tab != .progress ? .never : .automatic)
            .onChange(of: page) { _, new in
                motion.enter(new, scrolled: -motion.origin.y)
                reader.scrollTo("top", anchor: .top)
            } }
            if !form { TeamBar(team: team).frame(maxWidth: 640).padding(.horizontal, 24).padding(.bottom, 22) }
        }
        .environment(\.teamMotion, motion)
        .coordinateSpace(.named("dashboard"))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in motion.resized() }  // the window, not its scroll bar
        .onContinuousHover(coordinateSpace: .named("dashboard")) { h in
            if case .active(let p) = h { motion.point(CGPoint(x: p.x - motion.origin.x, y: p.y - motion.origin.y)) } else { motion.point(nil) }
        }
        .overlay(alignment: .top) { ZStack { chrome.transition(Theme.Motion.reduce ? .opacity : .move(edge: .top).combined(with: .opacity)) }.animation(SpotlightMotion.morph, value: team.home && !team.creating) }
        .ignoresSafeArea(edges: .top)
    }

    // MARK: The top row: back, the three parts, the chat

    @ViewBuilder private var chrome: some View {
        if !team.home || team.creating {
            ZStack {
                if !form { parts }
                HStack(spacing: 10) {
                    Button { team.home = true; team.creating = false; team.editing = false } label: {
                        Label("All projects", systemImage: "chevron.left").font(.system(size: 13.5, weight: .medium)).foregroundStyle(TP.ink2).frame(height: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    if !form, let p = team.project {
                        if p.open {
                            Button(team.now?.meeting == nil ? "Start a meeting" : "Open the meeting") {
                                if team.now?.meeting == nil { team.send(TeamCommand("meeting.start")) } else { team.open("meeting") }
                            }
                            .buttonStyle(.plain).font(.system(size: 13.5, weight: .medium)).foregroundStyle(TP.ink2).padding(.horizontal, 6)
                        }
                        if !withChat {
                            Button { team.showChat() } label: {
                                HStack(spacing: 7) {
                                    Text("Chat")
                                    if team.newPosts > 0 { Text("\(team.newPosts)").font(.system(size: 11.5, weight: .bold).monospacedDigit()).foregroundStyle(TP.surface).padding(.horizontal, 6).frame(minWidth: 19, minHeight: 19).background(Capsule().fill(TP.ink)) }
                                }
                                .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(TP.ink).padding(.horizontal, 16).frame(height: 34)
                                .background(Capsule().fill(TP.ink.opacity(0.08))).contentShape(Capsule())
                            }
                            .buttonStyle(.plain).accessibilityLabel(team.newPosts > 0 ? "Chat, \(team.newPosts) new" : "Chat")
                        }
                    }
                }
            }
            .padding(.leading, 96).padding(.trailing, 14).frame(height: 54)
        }
    }

    private var parts: some View {
        HStack(spacing: 2) {
            ForEach(TeamModel.Tab.allCases, id: \.self) { t in
                let on = team.tab == t, new = t == .board && !on ? team.newPins : 0
                Button { team.tab = t } label: {
                    HStack(spacing: 6) {
                        Text(t.rawValue).font(.system(size: 13.5, weight: on ? .semibold : .medium))
                        if new > 0 { Text("\(new)").font(.system(size: 11.5, weight: .bold).monospacedDigit()) }
                    }
                    .foregroundStyle(on ? TP.surface : TP.ink2).padding(.horizontal, 18).frame(height: 30)
                    .background { if on { Capsule().fill(TP.ink).matchedGeometryEffect(id: "tab", in: marks) } }.contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityLabel(new > 0 ? "\(t.rawValue), \(new) new" : t.rawValue).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .animation(Theme.Motion.reduce ? nil : .spring(response: 0.36, dampingFraction: team.feel == .calm ? 1 : 0.76), value: team.tab)
        .padding(3).background(Capsule().fill(TP.ink.opacity(0.06)))
    }

    // MARK: Words

    static func line(_ p: TeamProject) -> String {
        PlanPath.line(p) ?? (p.state == "ready" ? "Every step is done. Look at the changes, then merge them." : "\(p.steps.filter { $0.status == "done" }.count) of \(p.steps.count) steps done.")
    }

    static func doing(_ d: TeamProject.Desk) -> String {
        switch d.state {
        case "meeting": return "In a meeting"
        case "paused": return "Paused"
        case "stuck": return d.doing.isEmpty ? "Stuck" : d.doing
        case "working": return d.doing.isEmpty ? "Working" : d.doing
        default: return "Free"
        }
    }

    /// Everything about all projects in one line.
    static func headline(underWay: Int, asks: Int, ready: Int) -> String {
        func count(_ n: Int) -> String {
            let words = ["No", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine"]
            return n < words.count ? words[n] : "\(n)"
        }
        if underWay == 0 { return "Nothing under way" }
        // "two need you" is English grammar. Other languages get plain counts, which are right for every number.
        if Words.shared.code != "en" {
            return "Projects under way: \(underWay)" + (asks > 0 ? " · Waiting for you: \(asks)" : ready > 0 ? " · Ready to look at: \(ready)" : "")
        }
        let all = "\(count(underWay)) project\(underWay == 1 ? "" : "s")"
        if asks > 0 { return underWay == 1 ? "One project, and it needs you" : "\(all), \(count(asks).lowercased()) need\(asks == 1 ? "s" : "") you" }
        if ready > 0 { return underWay == 1 ? "One project, ready for you" : "\(all), \(count(ready).lowercased()) ready for you" }
        return "\(all) going well"
    }
}

/// The stage is a dark room in light mode too.
private struct AlwaysDark: ViewModifier {
    let on: Bool
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View { content.environment(\.colorScheme, on ? .dark : scheme) }
}

// MARK: - The bar

/// One field for everything the user tells the team. The button says what
/// will happen with the text.
struct TeamBar: View {
    @ObservedObject var team: TeamModel

    /// A project nobody works on takes new work; one under way takes messages.
    static func plans(_ p: TeamProject?) -> Bool { p.map { !$0.open || $0.steps.isEmpty } ?? false }
    static func names(_ text: String, _ people: [String]) -> Bool {
        (people + ["everyone"]).contains { text.localizedCaseInsensitiveContains("@\($0)") }
    }

    var body: some View {
        let id = team.project?.id
        let say = TeamComposer.Act(title: "Send") { team.send(TeamCommand("say", text: $0, project: id)) }
        let work = TeamComposer.Act(title: "Make a plan") { team.send(TeamCommand("project.work", text: $0, project: id)) }
        let ask = TeamComposer.Act(title: "Start") { if !team.state.ask($0) { team.problem = "Colleo is not connected yet. Try again in a moment." } }
        let pin = TeamComposer.Act(title: "Put on the board") { t in
            let link = !t.contains(where: \.isWhitespace) && t.lowercased().hasPrefix("http")
            team.send(TeamCommand("board.add", text: link ? "" : t, project: id, link: link ? t : nil))
        }
        let named = Self.names(team.draft, team.members.map(\.name))
        Group {
            if team.home {
                field("What should be done? Name a colleague or leave it to Colleo", team.colleagues, ask)
            } else if team.tab == .board, !named {
                field("Write a note, paste a link, or @ someone", team.members, pin, attach: pick)
            } else if Self.plans(team.project), !named {
                field("What should they do?", team.members, work, attach: pick)
            } else if team.tab == .showcase, let who = team.colleague(team.onStage), !named {
                field("Say something to \(who.name)", team.members, .init(title: "Send") { team.send(TeamCommand("say", text: "@\(who.name) \($0)", project: id)) })
            } else {
                field("Tell the team, @ for someone", team.members, say, other: named ? nil : .init(title: "Add to the plan", run: work.run), attach: pick)
            }
        }
    }

    private func field(_ hint: String, _ names: [TeamColleague], _ main: TeamComposer.Act, other: TeamComposer.Act? = nil, attach: (() -> Void)? = nil) -> some View {
        TeamComposer(team: team, text: $team.draft, hint: hint, bar: true, names: names, main: main, other: other, attach: attach, talk: team.project?.open == true)
    }

    private func pick() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.png, .jpeg, .gif, .webP, .heic, .mpeg4Movie, .quickTimeMovie, .pdf]
        p.prompt = "Put on the board"
        p.begin { r in
            guard r == .OK, let u = p.url else { return }
            team.send(TeamCommand("board.add", text: "", project: team.project?.id, file: u.path))
            team.tab = .board
        }
    }
}

// MARK: - Home

struct HomeView: View {
    @ObservedObject var team: TeamModel

    var body: some View {
        let on = team.underWay
        let order = (team.now?.projects ?? []).map(\.id)
        let running = on.sorted { (order.firstIndex(of: $0.id) ?? 0) < (order.firstIndex(of: $1.id) ?? 0) }
        let rest = (team.now?.projects ?? []).filter { p in !on.contains { $0.id == p.id } }
        VStack(alignment: .leading, spacing: 44) {
            HStack(alignment: .center) {
                Text(DashboardView.headline(underWay: on.count, asks: on.filter { !$0.asks.isEmpty }.count, ready: on.filter { $0.state == "ready" }.count))
                    .font(.system(size: 32, weight: .bold)).tracking(-0.5).foregroundStyle(TP.ink).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 20)
                TeamButton(title: "New project") { team.editing = false; team.creating = true }
            }
            ForEach(running) { p in lane(p) }
            if !rest.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rest) { p in quiet(p) }
                }
            }
        }
    }

    private func title(_ t: String, _ id: String) -> some View {
        Button { team.show(id) } label: {
            HStack(spacing: 7) {
                Text(t).font(.system(size: 20, weight: .bold)).tracking(-0.3).foregroundStyle(TP.ink).lineLimit(1).travels("title:\(id)", .topLeading, size: 20)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(TP.ink2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Open \(t)")
    }

    private func lane(_ p: TeamProject) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                title(p.title, p.id)
                Spacer(minLength: 16)
                Text(p.state == "paused" ? "Paused" : "\(p.steps.filter { $0.status == "done" }.count) of \(p.steps.count) steps").font(.system(size: 14, weight: .medium).monospacedDigit()).contentTransition(.numericText()).animation(Theme.Motion.reduce ? nil : .easeOut(duration: 0.3), value: p.steps).foregroundStyle(TP.ink2)
            }
            PlanTrack(team: team, project: p)
            if p.state == "ready" {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(OB.ok)
                    Text("Every step is done. Your folder is unchanged until you merge.").font(.system(size: 14)).foregroundStyle(TP.ink2)
                    Spacer()
                    TeamButton(title: "Look at it") { team.show(p.id) }
                }
            }
            ForEach(p.asks.prefix(2)) { AskRow(team: team, ask: $0).travels("ask:\($0.id)", .topLeading, size: 1) }
        }
        .accessibilityElement(children: .contain)
    }

    private func quiet(_ p: TeamUpdated.Listed) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: -5) { ForEach(p.members.prefix(4), id: \.self) { ColleagueOrb(color: team.colleague($0)?.color, size: 24, still: true) } }
            Text(p.title).font(.system(size: 15, weight: .medium)).foregroundStyle(TP.ink).lineLimit(1)
            Text(p.state == "new" ? "Waits for its first task" : p.state == "merged" ? "Merged" : "Stopped").font(.system(size: 14)).foregroundStyle(TP.ink2)
            Spacer()
            TeamButton(title: p.state == "new" ? "Give it work" : "Open", quiet: true) { team.show(p.id) }
        }
        .frame(minHeight: 48)
    }
}

/// A question with its answers, right where it comes up.
struct AskRow: View {
    @ObservedObject var team: TeamModel
    let ask: TeamProject.Ask

    /// Short answers are buttons here; long ones open the large menu.
    static func fits(_ options: [String]) -> Bool { (2...3).contains(options.count) && options.reduce(0) { $0 + $1.count } <= 44 }

    var body: some View {
        HStack(spacing: 14) {
            ColleagueOrb(color: team.colleague(ask.who)?.color, size: 36, mood: .stuck)
            Text("\(team.name(ask.who)) asks: \(ask.prompt)").font(.system(size: 15, weight: .medium)).foregroundStyle(TP.ink).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) { AskAnswers(team: team, ask: ask) }.fixedSize()
        }
        .padding(.leading, 13).padding(.trailing, 14).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(TP.surface))
    }
}

struct AskAnswers: View {
    @ObservedObject var team: TeamModel
    let ask: TeamProject.Ask
    @Environment(\.teamMotion) private var motion
    var body: some View {
        if AskRow.fits(ask.options) {
            ForEach(Array(ask.options.enumerated()), id: \.offset) { i, o in
                TeamButton(title: o, quiet: i > 0) {
                    if let p = team.underWay.first(where: { $0.asks.contains(ask) }) { motion?.fly(o, quiet: i > 0, from: "answer:\(ask.id):\(i)", to: "orb:\(p.id):\(ask.who)") }
                    team.send(TeamCommand("decide", id: ask.id, text: o))
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TeamMotion.space)) } action: { motion?.mark("answer:\(ask.id):\(i)", $0) }
            }
        } else {
            TeamButton(title: "Answer") { team.answer(ask) }
        }
    }
}

/// The plan as a line from left to right, with each colleague on their step.
struct PlanTrack: View {
    @ObservedObject var team: TeamModel
    let project: TeamProject

    struct Stand: Equatable { var step: Int; var who: String; var stuck: Bool; var says: String }

    /// Where everyone stands: on the step they work on, or wait at.
    static func stands(_ p: TeamProject) -> [Stand] {
        var taken = Set<Int>()
        return p.colleagues.compactMap { d in
            guard d.state != "idle" else { return nil }
            guard let i = p.steps.firstIndex(where: { $0.id == d.step }) ?? p.steps.firstIndex(where: { $0.who == d.id && $0.status == "working" })
                ?? p.steps.firstIndex(where: { $0.who == d.id && $0.status != "done" }), taken.insert(i).inserted else { return nil }
            let asks = p.asks.contains { $0.who == d.id }
            return Stand(step: i, who: d.id, stuck: asks || d.state == "stuck", says: asks ? "I need a decision" : DashboardView.doing(d))
        }
    }

    var body: some View {
        let stands = Self.stands(project), n = max(project.steps.count, 1)
        let done = project.steps.filter { $0.status == "done" }.count
        GeometryReader { g in
            let gap = g.size.width / CGFloat(n)
            ZStack(alignment: .topLeading) {
                PathLine(project: project)
                Color.clear.frame(width: 1, height: 1).travels("end:\(project.id)", size: 1, order: n).offset(x: g.size.width - 2, y: 64.5)
                ForEach(Array(project.steps.enumerated()), id: \.element.id) { i, s in
                    let here = stands.contains { $0.step == i }, x = gap * CGFloat(i)
                    StepDot(id: "dot:\(project.id):\(s.id)", done: s.status == "done", here: here, order: i).offset(x: x, y: 57)
                    if gap >= 104 || here {
                        Text(s.title).font(.system(size: 14, weight: s.status == "done" ? .regular : .semibold)).foregroundStyle(s.status == "done" ? TP.ink2 : TP.ink)
                            .lineLimit(2).frame(width: max(gap - 14, 150), alignment: .leading).fixedSize(horizontal: false, vertical: true)
                            .travels("step:\(project.id):\(s.id)", .topLeading, size: 14, order: i).offset(x: x, y: 80)
                    }
                }
                ForEach(stands, id: \.who) { d in
                    let x = gap * CGFloat(d.step) - 1
                    RoamingOrb(id: "orb:\(project.id):\(d.who)", color: team.colleague(d.who)?.color, size: 46, mood: team.mood(d.who), order: d.step).offset(x: x, y: 9).zIndex(1)
                    if gap >= 170 {
                        Text(d.says).font(.system(size: 13, weight: .medium)).foregroundStyle(d.stuck ? TP.cutaway : TP.ink).lineLimit(2)
                            .padding(.horizontal, 12).padding(.vertical, 6).background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(TP.surface))
                            .frame(maxWidth: gap - 62, alignment: .leading)
                            .travels("says:\(project.id):\(d.who)", .topLeading, size: 1, order: d.step, delay: 0.04).offset(x: x + 51, y: 9)
                    }
                }
                if project.state == "ready" {  // everyone comes together at the end
                    ForEach(Array(project.members.enumerated()), id: \.element.id) { k, d in
                        RoamingOrb(id: "orb:\(project.id):\(d.id)", color: team.colleague(d.id)?.color, size: 46).offset(x: g.size.width - 48 - CGFloat(k) * 52, y: 9).zIndex(1)
                    }
                }
            }
        }
        .frame(height: 116)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(done) of \(project.steps.count) steps done")
        .accessibilityValue(stands.map { "\(team.name($0.who)): \(project.steps[$0.step].title), \($0.says)" }.joined(separator: ". "))
    }
}

// MARK: - A project's plan

/// The whole plan as a path from top to bottom.
struct PlanPath: View {
    @ObservedObject var team: TeamModel
    let project: TeamProject
    @ViewState private var opened: Set<String> = []

    var body: some View {
        let p = project
        let stands = Dictionary(PlanTrack.stands(p).map { ($0.step, $0) }, uniquingKeysWith: { a, _ in a })
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(p.title).font(.system(size: 30, weight: .bold)).tracking(-0.4).foregroundStyle(TP.ink).textSelection(.enabled).accessibilityAddTraits(.isHeader).travels("title:\(p.id)", .topLeading, size: 30)
                Button { team.editing = true; team.creating = true } label: {
                    Image(systemName: "pencil").font(.system(size: 15, weight: .medium)).foregroundStyle(TP.ink2).frame(width: 32, height: 32).contentShape(Circle())
                }
                .buttonStyle(.plain).help("Change the name or who works on it").accessibilityLabel("Change the name or who works on it")
                Spacer(minLength: 8)
                if p.state == "ready" {
                    ForEach(p.members.reversed()) { d in RoamingOrb(id: "orb:\(p.id):\(d.id)", color: team.colleague(d.id)?.color, size: 48) }
                }
                if ["running", "paused"].contains(p.state) {
                    HStack(spacing: 18) {
                        Button(p.state == "paused" ? "Resume" : "Pause") { team.send(TeamCommand(p.state == "paused" ? "resume" : "pause")) }
                        Button("Stop") { team.send(TeamCommand("stop")) }
                    }
                    .buttonStyle(.plain).font(.system(size: 13.5, weight: .medium)).foregroundStyle(TP.ink2)
                }
            }
            if let line = Self.line(p) { Text(line).font(.system(size: 15)).foregroundStyle(TP.ink2).padding(.top, 6) }
            crew(p).padding(.top, 14)
            if p.state == "ready" { ready(p).padding(.top, 22) }
            if let doing = p.checking, !doing.isEmpty { CheckingLine(doing: doing).padding(.top, 20) }
            if let found = p.report, !found.isEmpty, p.checking?.isEmpty != false { FindingsList(found: found, ready: p.state == "ready").padding(.top, 20) }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(p.steps.enumerated()), id: \.element.id) { i, s in
                    row(s, i, stand: stands[i], last: i == p.steps.count - 1)
                }
            }
            .background { PathLine(project: p) }
            .padding(.top, 26)
            let loose = p.asks.filter { a in !stands.values.contains { $0.who == a.who } }
            if !loose.isEmpty { VStack(alignment: .leading, spacing: 10) { ForEach(loose) { AskRow(team: team, ask: $0).travels("ask:\($0.id)", .topLeading, size: 1) } }.padding(.top, 16) }
            ForEach(p.openProblems) { x in
                HStack(alignment: .top, spacing: 12) {
                    ColleagueOrb(color: team.colleague(x.who)?.color, size: 28, mood: .stuck)
                    (Text("Problem: ").foregroundStyle(TP.cutaway).fontWeight(.semibold) + Text(x.text)).font(.system(size: 14)).foregroundStyle(TP.ink).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Solved") { team.send(TeamCommand("problem.close", id: x.id, project: p.id)) }.buttonStyle(.plain).font(.system(size: 13.5, weight: .medium)).foregroundStyle(TP.ink2)
                }
                .arrives("problem:\(x.id)", order: p.steps.count).padding(.top, 18)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Who works with what, and the place to change it at any moment.
    private func crew(_ p: TeamProject) -> some View {
        FlowRow(spacing: 8) {
            ForEach(team.members, id: \.key) { c in
                ColleagueModelMenu(team: team, who: c) {
                    HStack(spacing: 8) {
                        ColleagueOrb(color: c.color, size: 20, still: true)
                        Text(c.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(TP.ink)
                        Text(verbatim: team.modelName(c)).font(.system(size: 13)).foregroundStyle(TP.ink2)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(TP.ink2)
                    }
                    .lineLimit(1).fixedSize().padding(.leading, 7).padding(.trailing, 12).frame(height: 32)
                    .background(Capsule().fill(TP.ink.opacity(0.06))).contentShape(Capsule())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .help("Change the tool or model \(c.name) works with").accessibilityLabel("\(c.name) works with \(team.modelName(c))")
            }
        }
    }

    static func line(_ p: TeamProject) -> String? {
        switch p.state {
        case "new": return "The team is ready. Tell them below what to do; you see a plan before anyone starts."
        case "paused": return "Paused. Nobody works until you resume."
        case "merged": return "Merged into your folder. The team is still here: talk to them, or tell them what comes next."
        case "stopped": return "Stopped after \(p.steps.filter { $0.status == "done" }.count) of \(p.steps.count) steps."
        default: return nil
        }
    }

    private func row(_ s: TeamProject.Step, _ i: Int, stand: PlanTrack.Stand?, last: Bool) -> some View {
        let done = s.status == "done", shown = stand != nil || opened.contains(s.id)
        let ask = stand.flatMap { d in project.asks.first { $0.who == d.who } }
        let live = stand.flatMap { d in team.desks.first { $0.id == d.who && $0.pid != nil } }
        return HStack(alignment: .top, spacing: 20) {
            ZStack {
                StepDot(id: "dot:\(project.id):\(s.id)", done: done, here: stand != nil, size: 18, order: i)
                if last { Color.clear.frame(width: 1, height: 1).travels("end:\(project.id)", size: 1, order: project.steps.count) }
                if let stand { RoamingOrb(id: "orb:\(project.id):\(stand.who)", color: team.colleague(stand.who)?.color, size: 60, mood: team.mood(stand.who), order: i) }
            }
            .frame(width: 60, height: stand == nil ? 40 : 64)
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Button { if opened.contains(s.id) { opened.remove(s.id) } else { opened.insert(s.id) } } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Text(s.title).font(.system(size: stand == nil ? 16 : 20, weight: done ? .regular : .semibold)).foregroundStyle(done ? TP.ink2 : TP.ink).multilineTextAlignment(.leading)
                                .travels("step:\(project.id):\(s.id)", .topLeading, size: stand == nil ? 16 : 20, order: i)
                            Spacer(minLength: 8)
                            if done, let proof = s.proof, !proof.isEmpty { ProofBadge(passed: proof == "passed") }
                            if stand == nil, done { Text(team.name(s.who)).font(.system(size: 14)).foregroundStyle(TP.ink2).arrives("name:\(project.id):\(s.id)", order: i) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).allowsHitTesting(stand == nil)
                    .accessibilityLabel("\(s.title), \(team.name(s.who)), \(done ? (s.proof == "none" ? "done, not tested" : "done") : stand != nil ? "being worked on" : "not started")")
                        if !done { worker(s, here: stand != nil).arrives("name:\(project.id):\(s.id)", order: i) }
                    }
                    if let stand {
                        if let ask {
                            Text("\(team.name(stand.who)) asks: \(ask.prompt)").font(.system(size: 15, weight: .medium)).foregroundStyle(TP.cutaway).fixedSize(horizontal: false, vertical: true).arrives("question:\(ask.id)", order: i)
                            HStack(spacing: 10) { AskAnswers(team: team, ask: ask) }.padding(.vertical, 6).travels("ask:\(ask.id)", .topLeading, size: 1)
                        } else {
                            Text("\(team.name(stand.who)): \(stand.says)").font(.system(size: 15)).foregroundStyle(TP.ink2).lineLimit(2)
                                .travels("says:\(project.id):\(stand.who)", .topLeading, size: 1, order: i, delay: 0.04)
                        }
                    }
                    if shown {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(Array(s.details.enumerated()), id: \.offset) { _, d in
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    if d.done { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(OB.ok).frame(width: 14) } else { Circle().fill(TP.ink2).frame(width: 6, height: 6).frame(width: 14).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 } }
                                    Text(d.text).font(.system(size: 14)).foregroundStyle(TP.ink).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            ForEach(s.checks ?? [], id: \.self) { c in
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Image(systemName: "terminal").font(.system(size: 11)).foregroundStyle(TP.ink2).frame(width: 14)
                                    Text(verbatim: c).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(TP.ink2).lineLimit(2).textSelection(.enabled)
                                }
                            }
                            if let why = s.unproven, !why.isEmpty { Text("Not tested: \(why)").font(.system(size: 14)).foregroundStyle(TP.ink2).fixedSize(horizontal: false, vertical: true) }
                            if !s.note.isEmpty { Text(s.note).font(.system(size: 14)).foregroundStyle(TP.ink2).fixedSize(horizontal: false, vertical: true) }
                        }
                        .padding(.top, 6).arrives("details:\(project.id):\(s.id)", order: i)
                    }
                }
                if let live {
                    Button { team.onStage = live.id; team.tab = .showcase } label: { LiveThumb(desk: live).travels("win:\(project.id):\(live.id)", order: i, from: "orb:\(project.id):\(live.id)") }
                        .buttonStyle(.plain).accessibilityLabel("Watch \(team.name(live.id)) live")
                }
            }
            .padding(.top, stand == nil ? 9 : 6).padding(.bottom, stand == nil && !shown ? 9 : 26)
        }
    }

    /// Who does a step that is not finished, and with which model.
    private func worker(_ s: TeamProject.Step, here: Bool) -> some View {
        let own = (s.engine ?? "").isEmpty ? "" : team.modelName(s.engine, s.model)
        return StepWorkerMenu(team: team, who: s.who, engine: s.engine ?? "", model: s.model ?? "", underWay: s.status == "working") { w, e, m in
            team.assign(s, in: project.id, to: w, e, m)
        } label: {
            HStack(spacing: 6) {
                if !here { Text(team.name(s.who)).foregroundStyle(TP.ink2) }
                if !own.isEmpty { Text(verbatim: own).foregroundStyle(TP.ink).fontWeight(.medium) } else if here { Text("Model").foregroundStyle(TP.ink2) }
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(TP.ink2)
            }
            .font(.system(size: 14)).lineLimit(1).contentShape(Rectangle())
        }
        .accessibilityLabel("\(s.title) is done by \(team.name(s.who)). Change").accessibilityValue(own)
    }

    private func ready(_ p: TeamProject) -> some View {
        let c = p.changes
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text((p.report ?? []).contains { $0.result == "missing" } ? "Not everything you asked for is there" : "Every step is done").font(.system(size: 20, weight: .semibold)).foregroundStyle(TP.ink)
                Text(c.map { "\($0.files) files changed: \($0.added) lines added, \($0.removed) removed. Your folder is unchanged until you merge." } ?? "Your folder is unchanged until you merge.")
                    .font(.system(size: 15)).foregroundStyle(TP.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if let names = c?.names, !names.isEmpty {
                Text(names.prefix(8).joined(separator: "\n") + (names.count > 8 ? "\nand \(names.count - 8) more" : "")).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(TP.ink2)
            }
            HStack(spacing: 10) {
                HoldButton(title: "Hold to merge into my folder", question: "Merge the finished work into your folder?") { team.send(TeamCommand("merge", ok: true, project: p.id)) }
                if let patch = c?.patch { TeamButton(title: "See the changes", quiet: true) { NSWorkspace.shared.open(URL(fileURLWithPath: patch)) } }
            }
        }
        .padding(22).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(TP.surface))
    }
}

/// A colleague's window, small and live. Password fields stay covered.
struct LiveThumb: View {
    @ObservedObject var desk: TeamModel.Desk
    var size = CGSize(width: 248, height: 152)
    var tag = true
    @StateObject private var feed = PiPFeed()

    var body: some View {
        PiPFeedView(feed: feed)
            .frame(width: size.width, height: size.height).background(TP.surface)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TP.hairline, lineWidth: 1))
            .overlay(alignment: .topLeading) {
                if tag { HStack(spacing: 6) {
                    Circle().fill(TP.cutaway).frame(width: 7, height: 7)
                    Text("Live").font(.system(size: 12, weight: .semibold)).foregroundStyle(TP.surface)
                }
                .padding(.horizontal, 9).frame(height: 23).background(Capsule().fill(TP.ink)).padding(9) }
            }
            .onAppear { if let p = desk.pid { feed.show(pid: p) } }
            .onChange(of: desk.pid) { _, p in if let p { feed.show(pid: p) } else { feed.stop() } }
            .onDisappear { feed.stop() }
    }
}

// MARK: - The form: a project in one sentence

struct ProjectForm: View {
    @ObservedObject var team: TeamModel
    var project: TeamProject?
    @ViewState private var title = ""
    @ViewState private var folder = ""
    @ViewState private var members: Set<String> = []
    @ViewState private var work = ""
    @ViewState private var sent = false
    @ViewState private var asksToRemove = false

    static func hasHistory(_ folder: String) -> Bool {
        var u = URL(fileURLWithPath: folder)
        while u.path != "/" {
            if FileManager.default.fileExists(atPath: u.appendingPathComponent(".git").path) { return true }
            u.deleteLastPathComponent()
        }
        return false
    }

    private var fresh: Bool { !folder.isEmpty && !Self.hasHistory(folder) }
    private var chosen: [TeamColleague] { team.colleagues.filter { members.contains($0.key) } }
    private var missing: String? {
        if chosen.isEmpty { return "Choose who works on it." }
        if project == nil, folder.isEmpty { return "Choose a folder." }
        return nil
    }
    private func busy(_ id: String) -> String? {
        team.underWay.first { p in p.id != project?.id && p.steps.contains { $0.who == id && $0.status != "done" } }?.title
    }

    var body: some View {
        let who = chosen.isEmpty ? "Nobody yet" : chosen.map(\.name).formatted(.list(type: .and).locale(Words.shared.code == "en" ? Locale(identifier: "en_GB") : Words.shared.locale))
        VStack(alignment: .leading, spacing: 38) {
            VStack(alignment: .leading, spacing: 16) {
                line {
                    HStack(spacing: 10) {
                        ForEach(chosen.prefix(3), id: \.key) { ColleagueOrb(color: $0.color, size: 36) }
                        Text(who).foregroundStyle(chosen.isEmpty ? TP.ink2 : TP.ink).lineLimit(1).minimumScaleFactor(0.6)
                    }
                    .modifier(Slot())
                    word(chosen.count == 1 ? "works on" : "work on")
                }
                line {
                    input("New website", $title, "Name of the project")
                    if project == nil {
                        word("in the folder")
                        Button(action: pick) {
                            Text(folder.isEmpty ? "Choose…" : (folder as NSString).lastPathComponent).foregroundStyle(folder.isEmpty ? TP.ink2 : TP.ink).lineLimit(1).truncationMode(.middle).modifier(Slot())
                        }
                        .buttonStyle(.plain).help(folder).accessibilityLabel(folder.isEmpty ? "Choose the folder" : "Folder: \(folder)")
                    }
                }
                if project == nil {
                    line {
                        word("and first they")
                        input("add a contact form", $work, "What they do first. You can leave this empty.")
                    }
                }
            }
            .font(.system(size: 34, weight: .semibold))
            if fresh {
                Text("“\((folder as NSString).lastPathComponent)” has no version history (git) yet. Colleo starts one, so your colleagues can work on copies.")
                    .font(.system(size: 14.5)).foregroundStyle(TP.ink2).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 16) {
                Text("Who should work on it?").font(.system(size: 16, weight: .semibold)).foregroundStyle(TP.ink)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 14, alignment: .top)], alignment: .leading, spacing: 20) {
                    ForEach(team.colleagues, id: \.key) { person($0) }
                }
            }
            if let why = team.problem { Text(why).font(.system(size: 14)).foregroundStyle(TP.cutaway).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 16) {
                TeamButton(title: project != nil ? "Save" : work.isEmpty ? "Create the project" : "Make the plan", quiet: missing != nil, action: save).disabled(missing != nil)
                Text(missing ?? (project == nil ? "You see the plan before anyone starts." : "")).font(.system(size: 14.5)).foregroundStyle(TP.ink2)
                Spacer()
                if let p = project, !p.underWay {
                    Button(asksToRemove ? "Really remove it? Your folder stays." : "Remove the project") {
                        if asksToRemove { team.send(TeamCommand("project.remove", project: p.id)); team.creating = false; team.home = true }
                        asksToRemove.toggle()
                    }
                    .buttonStyle(.plain).font(.system(size: 14, weight: .medium)).foregroundStyle(asksToRemove ? TP.cutaway : TP.ink2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 24)
        .onAppear {
            title = project?.title ?? ""
            members = Set(project?.colleagues.map(\.id) ?? [])
            if project == nil, team.colleagues.count == 1 { members = [team.colleagues[0].key] }
        }
        .onChange(of: team.project?.id) { _, id in if sent, let id { team.show(id) } }
    }

    private func line<C: View>(@ViewBuilder _ c: () -> C) -> some View { HStack(spacing: 13, content: c) }
    private func word(_ t: String) -> some View { Text(t).foregroundStyle(TP.ink2).fixedSize() }
    private func input(_ example: String, _ text: Binding<String>, _ label: String) -> some View {
        TextField("", text: text, prompt: Text(example).foregroundStyle(TP.ink3)).textFieldStyle(.plain).foregroundStyle(TP.ink)
            .frame(width: min(560, max(150, Self.width(text.wrappedValue.isEmpty ? example : text.wrappedValue) + 14)))
            .modifier(Slot()).accessibilityLabel(label)
    }
    static func width(_ t: String) -> CGFloat { (t as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 34, weight: .semibold)]).width }

    private struct Slot: ViewModifier {
        func body(content: Content) -> some View {
            content.padding(.horizontal, 17).frame(height: 56)
                .background(RoundedRectangle(cornerRadius: 17, style: .continuous).fill(TP.surface))
                .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(TP.hairline, lineWidth: 1)).contentShape(Rectangle())
        }
    }

    private func person(_ c: TeamColleague) -> some View {
        let on = members.contains(c.key)
        return Button { if on { members.remove(c.key) } else { members.insert(c.key) } } label: {
            VStack(spacing: 4) {
                ColleagueOrb(color: c.color, size: 72, mood: on ? .talking : .calm)
                    .overlay(alignment: .bottomTrailing) {
                        if on { Image(systemName: "checkmark").font(.system(size: 11, weight: .heavy)).foregroundStyle(TP.surface).frame(width: 24, height: 24).background(Circle().fill(TP.ink)) }
                    }
                    .padding(.bottom, 4)
                Text(c.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(TP.ink)
                Text(c.role ?? "").font(.system(size: 13.5)).foregroundStyle(TP.ink2).lineLimit(1)
                if let b = busy(c.key) { Text("Busy with \(b)").font(.system(size: 13)).foregroundStyle(TP.ink2).lineLimit(2).multilineTextAlignment(.center) }
            }
            .padding(.vertical, 14).padding(.horizontal, 8).frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(on ? TP.surface : .clear)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func pick() {
        TeamModel.pickFolder("Choose the project's folder, or make a new one") { path in
            guard let path else { return }
            folder = path
            if title.isEmpty { title = (path as NSString).lastPathComponent }
        }
    }

    private func save() {
        guard missing == nil else { return }
        let to = chosen.map(\.key)
        if let p = project {
            team.send(TeamCommand("project.save", text: title, to: to, project: p.id))
            if team.problem == nil { team.show(p.id) }
        } else {
            let first = work.trimmingCharacters(in: .whitespacesAndNewlines)
            sent = true
            team.send(TeamCommand("project.new", text: title, to: to, ok: fresh ? true : nil, folder: folder, work: first.isEmpty ? nil : first))
        }
    }
}

/// Whether Colleo itself ran a passing test of a finished step.
struct ProofBadge: View {
    let passed: Bool
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: passed ? "checkmark.seal.fill" : "questionmark.circle").font(.system(size: 11, weight: .semibold))
            Text(passed ? "Tested" : "Not tested").font(.system(size: 12.5, weight: .medium))
        }
        .foregroundStyle(passed ? OB.ok : TP.ink2)
        .help(passed ? "Colleo ran the test itself and it passed." : "Nothing could be run to prove this step.")
        .accessibilityHidden(true)
    }
}

struct CheckingLine: View {
    let doing: String
    var body: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("The coordinator is testing the work").font(.system(size: 15, weight: .semibold)).foregroundStyle(TP.ink)
                Text(verbatim: doing).font(.system(size: 13.5)).foregroundStyle(TP.ink2).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// What the coordinator found, what is missing first.
struct FindingsList: View {
    let found: [TeamProject.Finding]
    let ready: Bool

    static func sorted(_ f: [TeamProject.Finding]) -> [TeamProject.Finding] {
        ["missing", "unsure", "met"].flatMap { r in f.filter { $0.result == r } }
    }
    static func headline(_ f: [TeamProject.Finding]) -> String {
        if f.contains(where: \.what.isEmpty) { return "The coordinator could not test the work" }
        let met = f.filter { $0.result == "met" }.count
        return met == f.count ? "The coordinator tried everything you asked for, and it works" : "The coordinator tested the work: \(met) of \(f.count) things are right"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(Self.headline(found)).font(.system(size: 15, weight: .semibold)).foregroundStyle(TP.ink).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(Self.sorted(found).enumerated()), id: \.offset) { _, x in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: x.result == "met" ? "checkmark" : x.result == "missing" ? "xmark" : "questionmark")
                        .font(.system(size: 11, weight: .bold)).foregroundStyle(x.result == "met" ? OB.ok : x.result == "missing" ? TP.cutaway : TP.ink2).frame(width: 14)
                    VStack(alignment: .leading, spacing: 2) {
                        if !x.what.isEmpty { Text(verbatim: x.what).font(.system(size: 14, weight: x.result == "met" ? .regular : .semibold)).foregroundStyle(TP.ink) }
                        if !x.how.isEmpty { Text(verbatim: x.how).font(.system(size: 13)).foregroundStyle(TP.ink2) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(x.result == "met" ? "Works" : x.result == "missing" ? "Missing" : "Could not be tested")
            }
        }
    }
}
