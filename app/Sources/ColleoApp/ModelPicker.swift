import ColleoCore
import SwiftUI

/// Something that offers models: a plan through its own program, a saved API key, or this Mac.
struct ModelSource: Identifiable {
    var id: String
    var title: String
    var note: String
    var families: [ModelFamily] = []
    /// The program can also work with what the user set up in it.
    var ownSetting = false
    /// Any model name can be typed: the service may know more than its list says.
    var typed = false
    var ready = true
}

extension AppState {
    private func families(_ name: String) -> [ModelFamily] {
        let list = modelLists[name] ?? []
        return ModelFamily.group(list.map { ($0.id, $0.id) }, sees: Dictionary(list.compactMap { m in m.sees.map { (m.id, $0) } }, uniquingKeysWith: { a, _ in a }))
    }

    /// Everything that can be Colleo's main model.
    var mainSources: [ModelSource] {
        BrainLaunch.providers.map { p in
            let plan = p.name == AntigravityPlan.providerName ? "agy" : p.name == ChatGPTPlan.providerName ? "codex" : nil
            let ready = p.keyAccount.map { keyIsSaved($0) } ?? (plan == "agy" ? antigravitySignIn.usable : plan == "codex" ? chatgptSignIn.usable : true)
            return ModelSource(id: p.name, title: p.name == AntigravityPlan.providerName ? "\(p.name) (SUPER RISKY)" : p.name,
                               note: p.scripted ? "Only shows how it works" : p.keyAccount != nil ? "API key, costs money" : p.vendor == "ollama" ? "On this Mac" : "Included in your plan",
                               families: plan.map { TeamModel.families(team.models(of: $0)) } ?? families(p.name),
                               ownSetting: plan == "codex", typed: !p.scripted && plan == nil, ready: ready || p.name == provider)
        }
    }

    func choreSource(_ e: ChoreOrder.Entry) -> ModelSource {
        let engine = e.id == ChoreOrder.agy ? "agy" : e.id == ChoreOrder.claude ? "claude" : e.id == ChatGPTPlan.providerName ? "codex" : nil
        return ModelSource(id: e.id, title: e.title, note: e.detail, families: engine.map { TeamModel.families(team.models(of: $0)) } ?? families(e.id), typed: engine == nil)
    }

    func modelTitle(source: String, model: String) -> String {
        for f in mainSources.first(where: { $0.id == source })?.families ?? [] {
            if let v = f.variants.first(where: { $0.id == model }) { return v.level.isEmpty ? f.title : "\(f.title) \(v.level)" }
        }
        return model
    }
}

extension TeamModel {
    static func families(_ list: [TeamUpdated.Model]) -> [ModelFamily] { ModelFamily.group(list.map { ($0.id, $0.title) }) }

    /// The coding tools, those that are not installed last.
    var sources: [ModelSource] {
        let all = ["claude", "agy", "codex"].map { e in
            ModelSource(id: e, title: TeamPane.engineName(e), note: "Included in your plan", families: Self.families(models(of: e)), ownSetting: true, ready: engines.contains(e))
        }
        return all.filter(\.ready) + all.filter { !$0.ready }
    }
}

/// The one way to choose a model, wherever one is chosen: where it comes from
/// on the left, its models on the right, thinking levels beside each.
struct ModelPicker: View {
    @ObservedObject var state: AppState
    let sources: [ModelSource]
    let source: String
    let model: String
    var width: CGFloat = 230
    let pick: (String, String) -> Void
    @ViewState private var open = false
    @Environment(\.onboardingStatic) private var isStatic

    private var title: String {
        let s = sources.first { $0.id == source }
        if source.isEmpty { return s?.title ?? "Choose" }
        if model.isEmpty { return s.map { $0.ownSetting ? "\($0.title), its setting" : "Choose a model" } ?? "Choose" }
        for f in s?.families ?? [] {
            if let v = f.variants.first(where: { $0.id == model }) { return v.level.isEmpty ? f.title : "\(f.title) \(v.level)" }
        }
        return ModelFamily.readable(model)
    }

    /// Several plans offer the same models, so the plan is named too.
    private var from: String? {
        guard sources.count > 1, !source.isEmpty, !model.isEmpty else { return nil }
        return sources.first { $0.id == source }?.title
    }

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(OB.ink).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                if let from { Text(from).font(.system(size: 11.5)).foregroundStyle(OB.ink2).lineLimit(1) }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(OB.ink2)
            }
            .padding(.horizontal, 10).frame(width: width, height: 28)
            .background(RoundedRectangle(cornerRadius: 8).fill(OB.cardOn)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model").accessibilityValue([title, from].compactMap { $0 }.joined(separator: ", "))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ModelChoiceList(state: state, sources: sources, source: source, model: model) { s, m, stay in
                pick(s, m)
                if !stay { open = false }
            }
        }
    }
}

/// What opens from a `ModelPicker`.
struct ModelChoiceList: View {
    @ObservedObject var state: AppState
    let sources: [ModelSource]
    let source: String
    let model: String
    /// The last value: the list stays open, because only the level changed.
    let pick: (String, String, Bool) -> Void
    @ViewState private var looking: String?
    @ViewState private var search = ""
    @Environment(\.onboardingStatic) private var isStatic

    private var shown: ModelSource? { sources.first { $0.id == (looking ?? source) } ?? sources.first(where: \.ready) }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if sources.count > 1 {
                scroll { VStack(alignment: .leading, spacing: 2) { ForEach(sources) { tab($0) } }.padding(8) }
                    .frame(width: 176)
                Rectangle().fill(OB.line).frame(width: 1)
            }
            VStack(alignment: .leading, spacing: 0) {
                if let s = shown {
                    if s.ready { choices(s) } else { missing(s) }
                }
            }
            .frame(width: 330, alignment: .topLeading)
        }
        .frame(height: 340)
        .background(OB.card)
        .onAppear { load() }
        .onChange(of: looking) { _, _ in search = ""; load() }
    }

    private func load() {
        guard !isStatic, let s = shown else { return }
        state.loadModels(s.id)
    }

    @ViewBuilder private func scroll<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        if isStatic { c().frame(maxHeight: .infinity, alignment: .top).clipped() } else { ScrollView { c() } }
    }

    private func tab(_ s: ModelSource) -> some View {
        let on = s.id == shown?.id
        return Button { looking = s.id } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(s.title).font(.system(size: 12.5, weight: on ? .semibold : .regular)).foregroundStyle(OB.ink).lineLimit(1)
                Text(s.ready ? s.note : "Not set up").font(.system(size: 10.5)).foregroundStyle(OB.ink2).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? OB.cardOn : .clear)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).opacity(s.ready ? 1 : 0.55).accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private func choices(_ s: ModelSource) -> some View {
        let all = s.families.filter { search.isEmpty || $0.matches(search) }
        if s.typed || s.families.count > 8 {
            Group {
                if isStatic { OBFieldLook(text: "Search") } else {
                    TextField(s.typed ? "Search, or type a model name" : "Search", text: $search).textFieldStyle(.roundedBorder).font(.system(size: 12.5))
                        .onSubmit { enter(s, all) }
                }
            }
            .padding(10)
        }
        scroll {
            VStack(alignment: .leading, spacing: 2) {
                if s.ownSetting, search.isEmpty {
                    if s.id.isEmpty {
                        line(s.title, s.note, on: source.isEmpty) { pick("", "", false) }
                    } else {
                        line("Your setting in \(s.title)", "The model you set up there yourself.", on: s.id == source && model.isEmpty) { pick(s.id, "", false) }
                    }
                }
                ForEach(all.prefix(120)) { family($0, s) }
                if s.typed, !search.isEmpty, !s.families.contains(where: { f in f.variants.contains { $0.id == search } }) {
                    line("Use “\(search)”", "Exactly this name.", on: false) { pick(s.id, search, false) }
                }
                if all.isEmpty, search.isEmpty, !s.ownSetting {
                    Text(s.typed ? "This service gave no list. Type the name of a model above." : "No list yet. It appears as soon as the tool has answered.")
                        .font(.system(size: 12)).foregroundStyle(OB.ink2).padding(9)
                }
                if s.id == source, !model.isEmpty, search.isEmpty, !s.families.contains(where: { f in f.variants.contains { $0.id == model } }) {
                    line(model, "Chosen now", on: true) {}
                }
            }
            .padding(8)
        }
    }

    private func enter(_ s: ModelSource, _ found: [ModelFamily]) {
        let t = search.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        if let f = found.first { pick(s.id, f.start(from: nil).id, false) } else if s.typed { pick(s.id, t, false) }
    }

    private func family(_ f: ModelFamily, _ s: ModelSource) -> some View {
        let now = s.id == source ? f.variants.first { $0.id == model } : nil
        return VStack(alignment: .leading, spacing: 0) {
            line(f.title, f.sees == true ? "Reads the screen" : f.sees == false ? "Text only" : nil, on: now != nil) {
                pick(s.id, f.start(from: now?.level).id, f.variants.count > 1)
            }
            if f.variants.count > 1, now != nil {
                HStack(spacing: 3) {
                    Text("Thinks").font(.system(size: 11)).foregroundStyle(OB.ink2).padding(.trailing, 3)
                    ForEach(f.variants, id: \.id) { v in
                        let on = v.id == model
                        Button { pick(s.id, v.id, true) } label: {
                            Text(v.level).font(.system(size: 11, weight: on ? .semibold : .regular)).foregroundStyle(on ? OB.actionText : OB.ink)
                                .padding(.horizontal, 8).frame(height: 22).background(Capsule().fill(on ? OB.action : OB.cardOn)).contentShape(Capsule())
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.leading, 28).padding(.bottom, 7)
            }
        }
    }

    private func line(_ title: String, _ note: String?, on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(OB.ink).opacity(on ? 1 : 0).frame(width: 12)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12.5, weight: on ? .semibold : .regular)).foregroundStyle(OB.ink).lineLimit(1).truncationMode(.middle)
                    if let note { Text(note).font(.system(size: 10.5)).foregroundStyle(OB.ink2).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 5).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private func missing(_ s: ModelSource) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(s.title) is not set up on this Mac.").font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
            Text(["claude", "agy", "codex"].contains(s.id) || s.note == "Included in your plan"
                ? "Install it or sign in under Settings > Colleagues, then its models appear here."
                : "Save its API key under Settings > Models, then its models appear here.")
                .font(.system(size: 12)).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
    }
}

/// A job on the left, who does it on the right.
struct RoleRow<C: View>: View {
    let title: String
    let note: String
    let control: C
    init(_ title: String, _ note: String, @ViewBuilder _ control: () -> C) {
        self.title = title
        self.note = note
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
                if !note.isEmpty { Text(note).font(.caption).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            control
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

/// Who goes on when a colleague's plan is used up.
struct SparePicker: View {
    @ObservedObject var team: TeamModel
    let who: TeamColleague

    var body: some View {
        let ask = ModelSource(id: "", title: "Ask me", note: "Nothing changes without you", ownSetting: true)
        ModelPicker(state: team.state, sources: [ask] + team.sources, source: who.spare ?? "", model: who.spare_model ?? "") { s, m in
            team.send(TeamCommand("colleague.save", colleague: TeamColleague(id: who.id, name: who.name, spare: s, spare_model: s.isEmpty ? "" : m)))
        }
    }
}

struct TeamModelsCard: View {
    @ObservedObject var state: AppState
    @ObservedObject var team: TeamModel

    var body: some View {
        SettingsCard {
            VStack(spacing: 0) {
                if team.colleagues.isEmpty {
                    Text("No colleagues yet. Add one under Colleagues.").font(.caption).foregroundStyle(OB.ink2)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
                if team.colleagues.count > 1 {
                    let first = team.colleagues[0], same = team.colleagues.allSatisfy { $0.engine == first.engine && $0.model ?? "" == first.model ?? "" }
                    let mixed = ModelSource(id: "", title: "Different models", note: "Each colleague as chosen below", ownSetting: true)
                    RoleRow("Everyone", "One choice for the whole team. You can still change each colleague, or a single step in a plan.") {
                        ModelPicker(state: state, sources: (same ? [] : [mixed]) + team.sources, source: same ? first.engine ?? "" : "", model: same ? first.model ?? "" : "") { e, m in
                            if !e.isEmpty { team.colleagues.forEach { team.work($0, with: e, m) } }
                        }
                    }
                    SettingsDivider()
                }
                ForEach(Array(team.colleagues.enumerated()), id: \.element.key) { i, c in
                    if i > 0 { SettingsDivider() }
                    VStack(spacing: 6) {
                        HStack(spacing: 10) {
                            ColleagueOrb(color: c.color, size: 26)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(c.name).font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
                                if let r = c.role, !r.isEmpty { Text(r).font(.caption).foregroundStyle(OB.ink2).lineLimit(1) }
                            }
                            Spacer(minLength: 8)
                            ModelPicker(state: state, sources: team.sources, source: c.engine ?? "", model: c.model ?? "") { team.work(c, with: $0, $1) }
                        }
                        HStack(spacing: 10) {
                            Spacer(minLength: 0)
                            Text("When that plan is used up").font(.caption).foregroundStyle(OB.ink2)
                            SparePicker(team: team, who: c)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
        }
    }
}

struct CoordinatorCard: View {
    @ObservedObject var state: AppState
    @ObservedObject var team: TeamModel

    static func explained(_ care: String) -> String {
        switch care {
        case "fast": return "Each step counts only when its own test passes on this Mac. Nobody else looks at it."
        case "thorough": return "The coordinator also tests after every finished step. Best result, and it uses the most of your plan."
        default: return "Each step needs a passing test, and at the end the coordinator tries everything you asked for and sends back what is missing."
        }
    }

    var body: some View {
        let now = team.now?.coordinator ?? TeamCoordinator()
        SettingsCard {
            VStack(spacing: 0) {
                RoleRow("Coordinator", "Did none of the work and believes nobody. A different model than your team's finds more.") {
                    ModelPicker(state: state, sources: [ModelSource(id: "", title: "Same as the team", note: "The first colleague's model", ownSetting: true)] + team.sources,
                                source: now.engine, model: now.model) { e, m in save(now, engine: e, model: e.isEmpty ? "" : m) }
                }
                SettingsDivider()
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("How carefully").font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
                        Spacer()
                        OBSegments(label: "How carefully", options: [("fast", "Fast"), ("balanced", "Balanced"), ("thorough", "Thorough")],
                                   selection: Binding(get: { now.care }, set: { save(now, care: $0) }))
                    }
                    Text(Self.explained(now.care)).font(.caption).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
    }

    private func save(_ now: TeamCoordinator, care: String? = nil, engine: String? = nil, model: String? = nil) {
        team.send(TeamCommand("coordinator", coordinator: TeamCoordinator(care: care ?? now.care, engine: engine ?? now.engine, model: model ?? now.model)))
    }
}
