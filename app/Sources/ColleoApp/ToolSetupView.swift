import AppKit
import ColleoClient
import ColleoCore
import SwiftUI

extension AppState {
    /// Opens Terminal on the setup of one tool and watches until it is signed in.
    func setUpTool(_ cli: AgentCLI) {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Colleo")
        let file = folder.appendingPathComponent("Set up \(ToolSetup.toolName(cli)).command")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try ToolSetup.script(cli).write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch {
            toolSetupProblem = "Colleo could not write the setup file. Check that your disk has free space."
            return
        }
        guard NSWorkspace.shared.open(file) else {
            toolSetupProblem = "Terminal did not open. Open it once yourself, then try again."
            return
        }
        toolSetupProblem = nil
        settingUp = cli
        watchTool(cli, until: Date().addingTimeInterval(15 * 60))
    }

    private func watchTool(_ cli: AgentCLI, until end: Date) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.settingUp == cli else { return }
            guard Date() < end else { self.settingUp = nil; return }
            self.checkAgentAccounts(quietly: true) {
                guard self.settingUp == cli else { return }
                if self.agentAccounts[cli] == .signedIn {
                    self.settingUp = nil
                    NSApp.activate(ignoringOtherApps: true)
                } else {
                    self.watchTool(cli, until: end)
                }
            }
        }
    }

    /// The models of the chosen service, for its menu. Picks one when the service has no usual one.
    func loadModels(_ name: String) {
        let p = BrainLaunch.provider(named: name)
        guard modelLists[name] == nil, let account = p.keyAccount, let key = KeychainStore.read(account: account),
              let r = ModelList.request(provider: name, key: key, baseURL: brainBaseURL(vendor: p.vendor),
                                        allowCleartext: ProcessInfo.processInfo.environment["COLLEO_ALLOW_CLEARTEXT_BASE_URL"] == "1")
        else { return }
        Task { @MainActor in
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            guard let (data, answer) = try? await session.data(for: r), (answer as? HTTPURLResponse)?.statusCode == 200 else { return }
            let list = ModelList.parse(data)
            guard !list.isEmpty else { return }
            modelLists[name] = list
            if provider == name, model.isEmpty, let first = list.first {
                model = first.id
                brainSettingsChanged()
            }
        }
    }
}

/// One line for each coding tool: ready, or the one button that gets it ready.
struct ToolSetupList: View {
    @ObservedObject var state: AppState
    var tools: [AgentCLI] = [.claude, .codex, .antigravity]
    @Environment(\.onboardingStatic) private var isStatic

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                ForEach(Array(tools.enumerated()), id: \.element) { i, cli in
                    if i > 0 { Rectangle().fill(OB.line).frame(height: 1).padding(.leading, 14) }
                    row(cli)
                }
            }
            .background(RoundedRectangle(cornerRadius: 14).fill(OB.card))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(OB.line, lineWidth: 1))
            if let why = state.toolSetupProblem { Text(why).font(.callout).foregroundStyle(Theme.Palette.cutaway) }
        }
        .onAppear { if state.agentAccounts.isEmpty && !isStatic { state.checkAgentAccounts() } }
    }

    static func account(_ cli: AgentCLI) -> String {
        switch cli {
        case .claude: return "Claude account"
        case .codex: return "ChatGPT account"
        case .antigravity: return "Google account"
        }
    }

    private func row(_ cli: AgentCLI) -> some View {
        let need = ToolSetup.need(state.agentAccounts[cli]), name = ToolSetup.toolName(cli), busy = state.settingUp == cli
        let line = busy ? "Finish in the Terminal window that opened. Colleo notices when it is done."
            : need == .install ? "Works with your \(Self.account(cli)). Not on this Mac yet."
            : need == .signIn ? "Sign in with your \(Self.account(cli))." : "Works with your \(Self.account(cli))."
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
                Text(line).font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if busy {
                if isStatic { Image(systemName: "hourglass").foregroundStyle(OB.ink2) } else { ProgressView().controlSize(.small) }
                Button("Cancel") { state.settingUp = nil }.buttonStyle(OBTextButton()).obControl("Cancel", hint: "Stops waiting for \(name)")
            } else {
                switch need {
                case .nothing: OBStatusTag(on: true, onText: "Ready")
                case .checking: Text("Checking").font(.callout).foregroundStyle(OB.ink2)
                case .install, .signIn:
                    Button(need == .install ? "Set up" : "Sign in") { state.setUpTool(cli) }
                        .buttonStyle(OBSecondaryButton()).disabled(state.settingUp != nil)
                        .obControl(need == .install ? "Set up \(name)" : "Sign in to \(name)",
                                   hint: "Opens Terminal, where \(name) is installed if needed and signs you in")
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

/// The service's own models to choose from, the ones that read the screen first.
struct ModelMenu: View {
    @ObservedObject var state: AppState
    @Environment(\.onboardingStatic) private var isStatic

    var body: some View {
        let list = state.modelLists[state.provider] ?? []
        Group {
            if !isStatic, !list.isEmpty {
                Menu("Choose") {
                    let sees = list.filter { $0.sees == true }, rest = list.filter { $0.sees != true }
                    if !sees.isEmpty { Section("Reads the screen") { ForEach(sees.prefix(80)) { choice($0) } } }
                    if !rest.isEmpty { Section(sees.isEmpty ? "Models" : "Text only, or not stated") { ForEach(rest.prefix(60)) { choice($0) } } }
                }
                .fixedSize()
                .obControl("Choose a model", hint: "Models from \(state.provider)")
            }
        }
        .onAppear { if !isStatic { state.loadModels(state.provider) } }
        .onChange(of: state.provider) { _, name in if !isStatic { state.loadModels(name) } }
    }

    private func choice(_ m: ModelInfo) -> some View {
        Button(m.id) {
            state.model = m.id
            state.brainSettingsChanged()
        }
    }
}
