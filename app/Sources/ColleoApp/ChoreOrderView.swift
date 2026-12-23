import ColleoCore
import SwiftUI

extension AppState {
    var choreEntries: [ChoreOrder.Entry] {
        ChoreOrder.available(provider: provider, model: model, claude: agentAccounts[.claude] == .signedIn || choreOrder.contains(ChoreOrder.claude),
                             chatGPT: chatgptSignIn == .chatgpt, agy: agentAccounts[.antigravity] == .signedIn || antigravitySignIn == .signedIn || choreOrder.contains(ChoreOrder.agy),
                             risky: riskyConnections, models: choreModels,
                             keySaved: keyIsSaved)
    }

    var choreList: [ChoreOrder.Entry] { ChoreOrder.chosen(choreOrder, from: choreEntries) }

    /// What the next brain is started with.
    func updateChoreEnvironment() {
        ChoreOrder.environment = ChoreOrder.environment(choreList, payAllowed: paidFallback)
    }

    func setChoreOrder(_ ids: [String]) {
        choreOrder = ids
        updateChoreEnvironment()
        brainSettingsChanged()
    }

    func moveChore(_ id: String, by step: Int) {
        var ids = choreList.map(\.id)
        guard let i = ids.firstIndex(of: id), ids.indices.contains(i + step) else { return }
        ids.swapAt(i, i + step)
        setChoreOrder(ids)
    }

    /// RISKY on also puts the plan in the list, so the switch does something.
    func setRiskyConnection(_ id: String, _ on: Bool) {
        if on { riskyConnections.insert(id) } else { riskyConnections.remove(id) }
        let ids = choreList.map(\.id)
        setChoreOrder(on && !ids.contains(id) ? ids + [id] : ids)
    }
}

/// Settings > Model & Voice: who takes a chore, and who takes over.
struct ChoreOrderCard: View {
    @ObservedObject var state: AppState
    @Environment(\.onboardingStatic) private var isStatic

    var body: some View {
        let list = state.choreList
        let more = state.choreEntries.filter { e in !list.contains { $0.id == e.id } }
        SettingsCard {
            VStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.element.id) { i, e in
                    if i > 0 { SettingsDivider() }
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(e.title).font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
                                if let kind = e.connection { ConnectionTag(kind: kind) }
                            }
                            Text(e.detail).font(.caption).foregroundStyle(OB.ink2)
                        }
                        Spacer(minLength: 8)
                        if e.id == ChoreOrder.main {
                            Text(state.modelTitle(source: state.provider, model: state.model)).font(.system(size: 12)).foregroundStyle(OB.ink2).lineLimit(1)
                        } else {
                            ModelPicker(state: state, sources: [state.choreSource(e)], source: e.id, model: e.model, width: 170) { _, m in
                                state.choreModels[e.id] = m
                                state.setChoreOrder(list.map(\.id))
                            }
                        }
                        if list.count > 1 {
                            step("chevron.up", "Move \(e.title) up", i > 0) { state.moveChore(e.id, by: -1) }
                            step("chevron.down", "Move \(e.title) down", i < list.count - 1) { state.moveChore(e.id, by: 1) }
                        }
                        if e.id != ChoreOrder.main {
                            step("xmark", "Remove \(e.title)", true) {
                                state.riskyConnections.remove(e.id)
                                state.setChoreOrder(list.map(\.id).filter { $0 != e.id })
                            }
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                }
                if more.isEmpty, list.count == 1 {
                    SettingsDivider()
                    Text("Sign in to AGY or Claude Code, or save an API key, to let another one take over.")
                        .font(.caption).foregroundStyle(OB.ink2).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                }
                if !more.isEmpty {
                    SettingsDivider()
                    HStack {
                        Text(list.count > 1 ? "The first one works. The next takes over when a plan is used up." : "Add another plan or key to take over when this one is used up.")
                            .font(.caption).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if isStatic {
                            OBFieldLook(text: "Add", menu: true).frame(width: 80)
                        } else {
                            Menu("Add") { ForEach(more) { e in Button(e.title) { state.setChoreOrder(list.map(\.id) + [e.id]) } } }
                                .fixedSize()
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                }
                if list.dropFirst().contains(where: \.paid) {
                    SettingsDivider()
                    SettingsRow("Before using a paid key") {
                        OBSegments(label: "Before using a paid key", options: [(false, "Ask me"), (true, "Just use it")],
                                   selection: Binding(get: { state.paidFallback }, set: { state.paidFallback = $0; state.setChoreOrder(list.map(\.id)) }))
                    }
                }
            }
        }
        .onAppear { if !isStatic, state.agentAccounts.isEmpty { state.checkAgentAccounts(quietly: true) } }
    }

    private func step(_ symbol: String, _ label: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(OB.ink2).opacity(on ? 1 : 0.25).disabled(!on).accessibilityLabel(label)
    }
}

/// How a plan is reached: STABLE is quiet, RISKY is red.
struct ConnectionTag: View {
    let kind: String

    var body: some View {
        let risky = kind == "RISKY"
        Text(kind)
            .font(.system(size: 9, weight: .heavy))
            .foregroundStyle(risky ? AnyShapeStyle(.white) : AnyShapeStyle(OB.ink2))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(risky ? AnyShapeStyle(Color(red: 0.80, green: 0.10, blue: 0.12)) : AnyShapeStyle(OB.ink2.opacity(0.14))))
            .accessibilityLabel(risky ? "Risky connection" : "Stable connection")
    }
}

/// A switch that can cost the user an account: the tag, the reason, the switch.
struct RiskRow: View {
    let title: String
    let tag: String
    let warning: String
    @Binding var isOn: Bool
    @Environment(\.onboardingStatic) private var isStatic

    var body: some View {
        SettingsCard {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(OB.ink)
                        Text(tag)
                            .font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Capsule().fill(Color(red: 0.80, green: 0.10, blue: 0.12)))
                    }
                    Text(warning)
                        .font(.caption).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if isStatic {
                    OBStatusTag(on: isOn, onText: "On")
                } else {
                    Toggle("\(title), \(tag.lowercased())", isOn: $isOn)
                        .labelsHidden().toggleStyle(.switch)
                        .accessibilityHint(warning)
                }
            }
            .padding(14)
        }
    }
}
