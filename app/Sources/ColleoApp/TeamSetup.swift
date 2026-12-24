import ColleoClient
import ColleoCore
import SwiftUI

/// Setting up colleagues one after another: in onboarding, and on the
/// dashboard while there is no team.
struct TeamSetup: View {
    @ObservedObject var team: TeamModel
    @Environment(\.onboardingStatic) private var isStatic
    @ViewState private var now: TeamColleague?

    static let people: [(name: String, role: String, color: String)] = [
        ("Mia", "Design and front end", "coral"), ("Theo", "Server and data", "blue"), ("Ines", "Testing and review", "green"),
        ("Noah", "Research and writing", "violet"), ("Lena", "Apps for phones", "amber"), ("Kai", "Automation", "teal"),
        ("Ada", "Data and charts", "pink"), ("Sam", "A bit of everything", "slate"),
    ]
    static let limit = 8

    /// The next one to set up: a name nobody has, and a tool used least so far.
    static func suggestion(taken: [TeamColleague], engines: [String]) -> TeamColleague {
        let names = Set(taken.map { $0.name.lowercased() })
        let p = people.first { !names.contains($0.name.lowercased()) } ?? ("New", "", "slate")
        let engine = engines.min { a, b in taken.filter { $0.engine == a }.count < taken.filter { $0.engine == b }.count }
        return TeamColleague(name: p.name, role: tr(p.role), engine: engine ?? "claude", color: p.color, screen: "ask")
    }

    /// The tools that are installed and signed in, by the brain's names.
    private var ready: [String] { isStatic ? team.engines : team.readyEngines }
    private var hired: [TeamColleague] { team.colleagues + team.drafts }
    private var current: TeamColleague { now ?? Self.suggestion(taken: hired, engines: ready) }

    private func set(_ change: (inout TeamColleague) -> Void) {
        var c = current
        change(&c)
        now = c
    }

    /// Why this one cannot join yet; nil when they can.
    static func hurdle(_ c: TeamColleague, taken: [TeamColleague]) -> String? {
        let name = c.name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return "Give this colleague a name." }
        if name.count > 20 || name.contains(where: \.isWhitespace) || name.first?.isLetter != true { return "A name is one word, such as Mia." }
        if ["you", "me", "user", "everyone", "all", "team", "colleo"].contains(name.lowercased()) { return "“\(name)” already means something here. Choose another name." }
        if taken.contains(where: { $0.name.lowercased() == name.lowercased() }) { return "There is already a \(name)." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !hired.isEmpty { joined }
            if ready.isEmpty {
                Text("Colleagues work through your own Claude, ChatGPT or Google account. Set up one to begin. You can add the others later.")
                    .font(.system(size: 14)).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                    .obLabel("Set up a coding tool for your colleagues")
                ToolSetupList(state: team.state)
            } else if hired.count < Self.limit {
                form(current).id(hired.count)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            }
            if let why = team.problem { Text(why).font(.system(size: 13)).foregroundStyle(Theme.Palette.cutaway) }
        }
        .animation(Theme.Motion.reduce ? nil : .spring(response: 0.45, dampingFraction: 0.86), value: hired.count)
    }

    private var joined: some View {
        HStack(spacing: 16) {
            ForEach(hired, id: \.name) { c in
                HStack(spacing: 7) {
                    ColleagueOrb(color: c.color, size: 28, still: isStatic)
                    Text(c.name).font(.system(size: 13.5, weight: .medium)).foregroundStyle(OB.ink).lineLimit(1)
                }
                .accessibilityElement(children: .ignore).obLabel("\(c.name) is in your team")
            }
        }
    }

    private func form(_ c: TeamColleague) -> some View {
        let why = Self.hurdle(c, taken: hired)
        return HStack(alignment: .top, spacing: 26) {
            VStack(spacing: 14) {
                ColleagueOrb(color: c.color, size: 128, mood: .talking, still: isStatic)
                Button("Hear \(c.name)") {
                    team.voice.say("Hi, I am \(c.name). Good to meet you.", who: c.name, voice: c.voice, seat: hired.count)
                }
                .buttonStyle(OBSecondaryButton()).obControl("Hear \(c.name)", hint: "Plays this colleague's voice")
            }
            .frame(width: 160).padding(.top, 8)
            VStack(alignment: .leading, spacing: 13) {
                field("Name", c.name, "For example Mia", hint: "One word. You use it to talk to this colleague.") { t in set { $0.name = t } }
                field("Good at", c.role ?? "", "For example design and front end", hint: "Colleo uses this to decide who does what.") { t in set { $0.role = t } }
                row("Colour") {
                    HStack(spacing: 9) {
                        ForEach(ColleagueOrb.colors, id: \.name) { x in
                            let on = c.color == x.name
                            Button { set { $0.color = x.name } } label: {
                                Circle().fill(ColleagueOrb.tint(x.name)).frame(width: 22, height: 22)
                                    .overlay(Circle().inset(by: -3.5).stroke(OB.ink, lineWidth: on ? 2 : 0)).padding(3).contentShape(Circle())
                            }
                            .buttonStyle(.plain).obControl("Colour: \(x.name)", hint: "Gives this colleague the colour \(x.name)", value: on ? "Selected" : "Not selected")
                        }
                    }
                }
                row("Works with") {
                    VStack(alignment: .leading, spacing: 7) {
                        OBSegments(label: "Works with", options: ready.map { ($0, TeamPane.engineName($0)) },
                                   selection: Binding(get: { c.engine ?? "" }, set: { e in set { $0.engine = e; $0.model = nil } }))
                        Text("Reads the project folder and sends what the work needs to \(TeamPane.company(c.engine)), through your own account.")
                            .font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !team.models(of: c.engine).isEmpty {
                    row("Model") {
                        let own = "Chosen by \(TeamPane.engineName(c.engine ?? ""))"
                        let title = c.model?.isEmpty == false ? team.modelName(c) : own
                        if isStatic { OBFieldLook(text: title, menu: true).frame(width: 260) } else {
                            Menu(title) { ModelChoices(team: team, engine: c.engine ?? "", picked: c.model ?? "") { m in set { $0.model = m } } }
                                .fixedSize().obControl("Model", hint: "Which of the tool's models this colleague uses", value: title)
                        }
                    }
                }
                HStack(spacing: 12) {
                    Button(c.name.isEmpty ? "Add" : "Add \(c.name)") {
                        var n = c
                        n.name = n.name.trimmingCharacters(in: .whitespaces)
                        now = nil
                        team.hire(n)
                    }
                    .buttonStyle(OBSecondaryButton()).disabled(why != nil)
                    .obControl(c.name.isEmpty ? "Add" : "Add \(c.name)", hint: "Puts this colleague in your team and goes to the next one")
                    if let why { Text(why).font(.callout).foregroundStyle(OB.ink2) }
                }
                .padding(.top, 2)
            }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(OB.card))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(OB.line, lineWidth: 1))
    }

    private func row<C: View>(_ title: String, @ViewBuilder _ control: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(.callout, weight: .semibold)).foregroundStyle(OB.ink2)
            control()
        }
    }

    private func field(_ title: String, _ value: String, _ example: String, hint: String, _ change: @escaping (String) -> Void) -> some View {
        row(title) {
            Group {
                if isStatic { Text(value.isEmpty ? example : value).frame(maxWidth: .infinity, alignment: .leading) } else {
                    TextField(example, text: Binding(get: { value }, set: change)).textFieldStyle(.plain)
                }
            }
            .font(.system(size: 15)).foregroundStyle(OB.ink).padding(.horizontal, 12).frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(OB.surface))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(OB.line, lineWidth: 1))
            .obControl(title, hint: hint, value: value)
        }
    }
}

/// The dashboard before there is a team.
struct TeamStart: View {
    @ObservedObject var team: TeamModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Meet your team").font(.system(size: 28, weight: .bold)).foregroundStyle(OB.ink)
                Text("Colleagues do the real project work, each in their own copy. Set them up one by one; one is enough to start.")
                    .font(.system(size: 14.5)).foregroundStyle(OB.ink2).padding(.bottom, 12)
                TeamSetup(team: team)
            }
            .frame(width: 660).frame(maxWidth: .infinity).padding(.vertical, 50)
        }
    }
}
