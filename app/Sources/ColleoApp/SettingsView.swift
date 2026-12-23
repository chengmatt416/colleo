import ColleoClient
import ColleoCore
import SwiftUI

/// Streamlined Settings: 4 focused tabs (`General`, `Model & Voice`, `Safety & Privacy`, `Shortcuts`)
/// styled in the unified Spotlight monochrome-glass design (`OB`).
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General"
        case modelVoice = "Model & Voice"
        case safetyPrivacy = "Safety & Privacy"
        case colleagues = "Colleagues"
        case phone = "Phone & iPad"
        case memory = "Memory"
        case screens = "Screens"
        case shortcuts = "Shortcuts"

        var id: String { rawValue }
        /// Behind "More" in the sidebar: rarely needed.
        static let rare: [Pane] = [.memory, .screens, .shortcuts]

        var icon: String {
            switch self {
            case .general: return "slider.horizontal.3"
            case .modelVoice: return "sparkles"
            case .safetyPrivacy: return "shield"
            case .colleagues: return "person.2"
            case .phone: return "ipad.and.iphone"
            case .memory: return "brain"
            case .screens: return "display.2"
            case .shortcuts: return "command"
            }
        }

        var subtitle: String {
            switch self {
            case .general: return "How Colleo works for you."
            case .modelVoice: return "What thinks, listens and speaks."
            case .safetyPrivacy: return "When Colleo asks you, and what macOS lets it do."
            case .colleagues: return "Who works on your projects, and with which tool."
            case .phone: return "Your team in your pocket, wherever you are."
            case .memory: return "What Colleo remembers about you."
            case .screens: return "What each of your screens is for."
            case .shortcuts: return "Global keys to summon, talk, or stop."
            }
        }
    }

    @ObservedObject var state: AppState
    @ViewState var pane: Pane = .general
    @ViewState var showRare = false
    var rareOpen: Bool { showRare || Pane.rare.contains(pane) }
    @StateObject var mic = MicrophonePermission()
    @ViewState var reportNote: String?
    @ViewState var keyDraft = KeychainDraft()
    @ViewState var keyAccount = "OPENAI_API_KEY"
    @ViewState var microphoneList: [AudioInputDevice] = []
    @ViewState var launchAtLogin = false
    @ViewState var launchNote: String?
    @ViewState var memoryContents = MemoryStore.Contents()
    @Environment(\.onboardingStatic) var isStatic

    init(state: AppState, initialPane: Pane = .general) {
        self.state = state
        _pane = State(initialValue: initialPane)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 196)
                .background(OB.card.opacity(0.62))
            Rectangle().fill(OB.line).frame(width: 1)
            detailArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(OB.surface)
        .frame(width: 760, height: 540)
        .onAppear {
            launchAtLogin = state.loginItem.isOn
            launchNote = state.loginItem.note
            if !isStatic {
                microphoneList = state.microphones.inputDevices()
                memoryContents = state.memory.load()
                mic.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !isStatic { mic.refresh() }
        }
    }

    // MARK: - Sidebar

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                AppMark(size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Colleo")
                        .font(.system(size: 14, weight: .bold))
                        .tracking(-0.2)
                        .foregroundStyle(OB.ink)
                    Text(statusShortText)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(OB.ink2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 38)
            .padding(.bottom, 18)

            VStack(spacing: 3) {
                ForEach(Pane.allCases.filter { !Pane.rare.contains($0) }) { sidebarRow($0) }
                Button { showRare.toggle() } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).rotationEffect(.degrees(rareOpen ? 90 : 0)).frame(width: 18)
                        Text("More").font(.system(size: 13, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(OB.ink2).padding(.horizontal, 11).frame(height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityValue(rareOpen ? "Expanded" : "Collapsed")
                if rareOpen { ForEach(Pane.rare) { sidebarRow($0) } }
            }
            .padding(.horizontal, 10)

            Spacer(minLength: 12)

            Rectangle().fill(OB.line).frame(height: 1).padding(.horizontal, 14)

            Button {
                state.runOnboarding()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11.5, weight: .medium))
                    Text("Setup wizard…")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                }
                .foregroundStyle(OB.ink2)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.top, 8)

            Text("Version \(Colleo.version)")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(OB.ink2.opacity(0.75))
                .padding(.horizontal, 18)
                .padding(.top, 2)
                .padding(.bottom, 14)
        }
    }

    func sidebarRow(_ p: Pane) -> some View {
        let selected = pane == p
        return Button {
            withAnimation(Theme.Motion.reduce ? nil : .spring(response: 0.28, dampingFraction: 0.85)) {
                pane = p
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: p.icon)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .frame(width: 18)
                Text(p.rawValue)
                    .font(.system(size: 13, weight: selected ? .semibold : .medium))
                Spacer()
            }
            .foregroundStyle(selected ? OB.actionText : OB.ink)
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? OB.action : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    var statusRingColor: Color? {
        switch state.status {
        case .connected: return OB.ok
        case .unreachable: return Theme.Palette.cutaway
        default: return nil
        }
    }

    var statusShortText: String {
        switch state.status {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .unreachable: return "Offline"
        case .off: return "Idle"
        }
    }

    // MARK: - Detail Area

    var detailArea: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(pane.rawValue)
                    .font(.system(size: 24, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(OB.ink)
                Text(pane.subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(OB.ink2)
            }
            .padding(.horizontal, 26)
            .padding(.top, 26)
            .padding(.bottom, 14)

            Rectangle().fill(OB.line).frame(height: 1)

            settingsScroll {
                VStack(alignment: .leading, spacing: 16) {
                    paneBody
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder func settingsScroll<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if isStatic {
            content().frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped()
        } else {
            ScrollView { content() }.frame(maxHeight: .infinity)
        }
    }

    @ViewBuilder var paneBody: some View {
        switch pane {
        case .general: generalPane
        case .modelVoice: modelVoicePane
        case .safetyPrivacy: safetyPrivacyPane
        case .colleagues: TeamPane(team: state.team)
        case .phone: PhonePane(team: state.team)
        case .memory: MemoryPane(team: state.team, state: state)
        case .screens: ScreensPane(screens: state.screens)
        case .shortcuts: shortcutsPane
        }
    }

    // MARK: - General

    var generalPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard {
                HStack(spacing: 12) {
                    OBMiniOrbMark(diameter: 28, glyph: .cursor, statusRing: statusRingColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(state.provider) · \(state.model)")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(OB.ink)
                        Text(statusShortText + (state.brainNote.map { " — \($0)" } ?? ""))
                            .font(.caption)
                            .foregroundStyle(OB.ink2)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("Change…") { pane = .modelVoice }
                        .buttonStyle(OBSecondaryButton())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }

            SettingsSection("Control") {
                SettingsCard {
                    VStack(spacing: 0) {
                        SettingsRow("Input mode") {
                            SettingsModeSegments(mode: $state.mode, driveAllowed: state.driveConsent)
                        }
                        SettingsDivider()
                        HStack {
                            Text("Speed").font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
                            Spacer()
                            Text("Careful").font(.caption).foregroundStyle(OB.ink2)
                            if isStatic {
                                OBProgressBar(value: state.speed).frame(width: 120)
                            } else {
                                Slider(value: $state.speed, in: 0...1, step: 0.5).frame(width: 120)
                                    .accessibilityLabel("Speed")
                            }
                            Text("Fast").font(.caption).foregroundStyle(OB.ink2)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 11)
                        SettingsDivider()
                        SettingsSwitchRow(
                            title: "Open Colleo at login",
                            detail: launchNote,
                            isOn: Binding(get: { launchAtLogin }, set: { on in
                                state.loginItem.set(on)
                                launchAtLogin = state.loginItem.isOn
                                launchNote = state.loginItem.note
                            })
                        )
                        SettingsDivider()
                        LanguageRow(isStatic: isStatic)
                    }
                }
            }

            SettingsMore {
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsSwitchRow(
                        title: "Draw guidance on screen",
                        detail: "Arrows, highlights, and notes. Esc clears them.",
                        isOn: $state.drawingOn
                    )
                    SettingsDivider()
                    SettingsSwitchRow(
                        title: "Return focus after sending",
                        isOn: $state.dismissOnSubmit
                    )
                }
            }

            SettingsSection("Work plans") {
                SettingsCard {
                    VStack(spacing: 0) {
                        SettingsSwitchRow(
                            title: "Start plans by themselves",
                            detail: "Off: a plan waits for you. Risky steps ask either way.",
                            isOn: $state.planAutoAccept
                        )
                        if state.planAutoAccept {
                            SettingsDivider()
                            SettingsRow("Time to review") {
                                HStack(spacing: 8) {
                                    Text("\(state.planAutoSeconds) s").font(.system(size: 13).monospacedDigit()).foregroundStyle(OB.ink)
                                    if !isStatic {
                                        Stepper("Time to review", value: $state.planAutoSeconds, in: 3...120).labelsHidden()
                                    }
                                }
                            }
                        }
                        SettingsDivider()
                        SettingsSwitchRow(
                            title: "Show the progress note",
                            detail: "A sticky note at the top right while a plan runs.",
                            isOn: $state.showPlanNote
                        )
                    }
                }
            }

            SettingsSection("Preview, updates & help") {
                SettingsCard {
                    VStack(spacing: 0) {
                        SettingsSwitchRow(
                            title: "Show a live preview",
                            detail: "A small window with the app Colleo works in.",
                            isOn: $state.showPreview
                        )
                        SettingsDivider()
                        SettingsRow("Updates") {
                            HStack(spacing: 8) {
                                if let old = state.updateLine.back {
                                    Button("Go back to \(old)…") { state.updateBack() }.buttonStyle(OBSecondaryButton())
                                }
                                Button(state.updateLine.title) { state.updateStep() }
                                    .buttonStyle(OBSecondaryButton()).disabled(!state.updateLine.enabled)
                            }
                        }
                        SettingsDivider()
                        SettingsRow("What you asked before") {
                            Button("Open history") { state.openHistory() }.buttonStyle(OBSecondaryButton())
                        }
                        SettingsDivider()
                        SettingsRow("Diagnostics") {
                            HStack(spacing: 8) {
                                if let reportNote {
                                    Text(reportNote).font(.caption.weight(.medium)).foregroundStyle(OB.ok)
                                }
                                Button("Copy report") {
                                    reportNote = state.pasteboard.write(state.diagnosticReport()) ? "Copied" : "Failed"
                                }
                                .buttonStyle(OBSecondaryButton())
                            }
                        }
                    }
                }
            }
            }
        }
    }

    // MARK: - Model & Voice

    /// A plan needs no key; a provider with an API does.
    var onPlan: Bool { [AntigravityPlan.providerName, ChatGPTPlan.providerName, ColleoAI.providerName].contains(state.provider) }

    var modelVoicePane: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsSection("Model") {
                SettingsCard {
                    VStack(spacing: 0) {
                        SettingsRow("Provider & model") {
                            HStack(spacing: 8) {
                                if isStatic {
                                    OBFieldLook(text: state.provider, menu: true).frame(width: 130)
                                    OBFieldLook(text: state.model, mono: true).frame(width: 130)
                                } else {
                                    Picker("", selection: Binding(get: { state.provider }, set: { name in
                                        state.provider = name
                                        state.model = ModelChoice.preselectedModel(provider: name)
                                        state.brainSettingsChanged()
                                    })) {
                                        ForEach(BrainLaunch.providers, id: \.name) { Text($0.name == AntigravityPlan.providerName ? "\($0.name) (SUPER RISKY)" : $0.name).tag($0.name) }
                                    }
                                    .labelsHidden()
                                    .frame(width: 130)
                                    TextField("", text: $state.model)
                                        .font(.system(size: 12, design: .monospaced))
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 130)
                                        .onSubmit { state.brainSettingsChanged() }
                                    ModelMenu(state: state)
                                }
                            }
                        }
                        SettingsDivider()
                        SettingsRow("Status") {
                            HStack(spacing: 8) {
                                statusBadge
                                if case .unreachable = state.status {
                                    Button("Retry") { state.connect() }.buttonStyle(OBSecondaryButton())
                                }
                            }
                        }
                        if onPlan {
                            SettingsDivider()
                            Group {
                                if state.provider == ColleoAI.providerName {
                                    let ai = state.team.phone?.ai
                                    Text(ai.map { ColleoAI.summary(left: $0.left, next: $0.next) { $0.formatted(.dateTime.locale(Words.shared.locale).day().month()) } } ?? "Included in your Colleo plan.")
                                        .font(.system(size: 12.5)).foregroundStyle((ai?.left ?? 100) <= 20 ? OB.ink : OB.ink2)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                } else if state.provider == ChatGPTPlan.providerName { ChatGPTPlanRow(state: state) } else { AntigravityPlanRow(state: state) }
                            }
                            .padding(14)
                        }
                    }
                }
            }

            SettingsSection("Who does chores") { ChoreOrderCard(state: state) }

            if !onPlan { apiKey }

            if AntigravityPlan.planner, state.antigravitySignIn.usable || state.provider == AntigravityPlan.providerName {
                SettingsCard {
                    HStack(spacing: 12) {
                        OBMiniOrbMark(diameter: 26, glyph: .mic, statusRing: OB.ok)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("AGY voice ready")
                                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(OB.ink)
                            Text("Talk any time, also while it works. Your plan, no API key.")
                                .font(.caption).foregroundStyle(OB.ink2)
                        }
                        Spacer()
                        OBStatusTag(on: true, onText: "Zero key")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
            }

            SettingsSection("Voice") {
                SettingsCard {
                    VStack(spacing: 0) {
                        SettingsRow("Microphone") {
                            if isStatic {
                                OBFieldLook(text: "System default", menu: true).frame(width: 190)
                            } else {
                                Picker("Microphone", selection: Binding(
                                    get: { state.companion.microphoneUID ?? "" },
                                    set: { state.companion.microphoneUID = $0.isEmpty ? nil : $0 }
                                )) {
                                    Text("System default").tag("")
                                    ForEach(microphoneList) { Text($0.name).tag($0.uid) }
                                }
                                .labelsHidden()
                                .frame(width: 190)
                            }
                        }
                        SettingsDivider()
                        SettingsSwitchRow(
                            title: "Speak replies out loud",
                            isOn: $state.voiceOn
                        )
                    }
                }
            }

            SettingsMore {
                SettingsCard {
                    VStack(spacing: 0) {
                        SettingsRow("Turn speech into text") {
                            OBSegments(
                                label: "Turn speech into text",
                                options: [(AppState.VoiceSource.mac, "On this Mac"), (.provider, "Send to provider")],
                                selection: $state.voiceSource
                            )
                        }
                        SettingsDivider()
                        SettingsSwitchRow(
                            title: "Keep voice on this Mac",
                            isOn: Binding(get: { state.voiceLocal }, set: { state.setVoiceLocal($0) })
                        )
                        if state.voiceOn {
                            SettingsDivider()
                            SettingsRow("Reply voice") {
                                HStack(spacing: 8) {
                                    OBSegments(
                                        label: "Reply voice",
                                        options: [(SpeechSettings.Engine.system, "Mac"), (.openai, "OpenAI")],
                                        selection: Binding(get: { state.voiceEngine }, set: { e in
                                            state.voiceEngine = e
                                            state.voiceName = ""
                                        })
                                    )
                                    Button("Test") { state.playTestReply() }
                                        .buttonStyle(OBSecondaryButton())
                                }
                            }
                        }
                    }
                }
                if onPlan { apiKey }
                RiskRow(title: "Faster connection to Claude Code", tag: "RISKY", warning: ChoreOrder.claudeWarning,
                        isOn: Binding(get: { state.riskyConnections.contains(ChoreOrder.claude) }, set: { state.setRiskyConnection(ChoreOrder.claude, $0) }))
                RiskRow(title: "Direct connection to AGY", tag: "RISKY", warning: ChoreOrder.agyWarning,
                        isOn: Binding(get: { state.riskyConnections.contains(ChoreOrder.agy) }, set: { state.setRiskyConnection(ChoreOrder.agy, $0) }))
                RiskyAgyRow(state: state)
            }
        }
    }

    var apiKey: some View {
            SettingsSection("API key (Keychain)") {
            SettingsCard {
                HStack(spacing: 8) {
                    if isStatic {
                        OBFieldLook(text: keyAccount, mono: true, menu: true).frame(width: 170)
                    } else {
                        Picker("Key", selection: $keyAccount) {
                            ForEach(BrainLaunch.keyAccounts, id: \.self) {
                                Text($0).font(.system(size: 11.5, design: .monospaced))
                            }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                        .onChange(of: keyAccount) { _, _ in keyDraft = KeychainDraft() }
                    }
                    if KeychainStore.has(account: keyAccount) && !keyDraft.replacing {
                        OBStatusTag(on: true, onText: "Saved")
                        Spacer()
                        Button("Replace") { keyDraft.beginReplacement() }.buttonStyle(OBSecondaryButton())
                    } else {
                        if isStatic {
                            OBFieldLook(text: "Paste key…", placeholder: true)
                        } else {
                            SecureField("Paste key", text: $keyDraft.value)
                                .textFieldStyle(.roundedBorder)
                        }
                        Button("Save") {
                            if keyDraft.save(using: { KeychainStore.save($0, account: keyAccount) }) {
                                state.keySaved(account: keyAccount)
                            }
                        }
                        .buttonStyle(OBPrimaryButton())
                        .disabled(!keyDraft.canSave)
                    }
                }
                .padding(12)
            }
        }
    }

    var statusBadge: some View {
        let ok: Bool = {
            if case .connected = state.status { return true }
            return false
        }()
        return OBStatusTag(on: ok, onText: "Connected", offText: statusShortText)
    }

    // MARK: - Safety & Privacy

    var safetyPrivacyPane: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsSection("Approval mode") {
                SettingsCard {
                    VStack(spacing: 0) {
                        SettingsRow("Action mode") {
                            OBSegments(
                                label: "Action mode",
                                options: [(true, "Permission (asks)"), (false, "Auto (runs)")],
                                selection: $state.confirmRisky
                            )
                        }
                        if state.confirmRisky {
                            SettingsDivider()
                            let missing = isStatic ? nil : StepJudge.unavailable
                            SettingsSwitchRow(
                                title: "Smart safety check",
                                detail: missing ?? "Apple Intelligence on this Mac decides which steps need your OK. Turn it off on a slower Mac; simple word rules decide then.",
                                isOn: $state.smartSafety
                            )
                            .disabled(missing != nil)
                        }
                    }
                }
            }

            SettingsSection("macOS permissions") {
                SettingsCard {
                    let granted = state.currentPermissions()
                    VStack(spacing: 0) {
                        permissionRow("Screen Recording", granted.screenRecordingWorks) {
                            PermissionsModel.open("Privacy_ScreenCapture")
                        }
                        SettingsDivider()
                        permissionRow(ControlPermission.name(), granted.accessibility) {
                            PermissionsModel.open("Privacy_Accessibility")
                        }
                        SettingsDivider()
                        permissionRow(
                            "Microphone",
                            mic.status == .authorized,
                            button: mic.status == .notDetermined ? "Allow" : "Open"
                        ) {
                            Task { await mic.resolve { PermissionsModel.open("Privacy_Microphone") } }
                        }
                        .disabled(mic.requesting)
                    }
                }
            }

            SettingsMore {
                SettingsCard {
                    VStack(spacing: 0) {
                        SettingsRow("Wait for my answer") {
                            HStack(spacing: 8) {
                                Text("\(state.countdown) s")
                                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced).monospacedDigit())
                                    .foregroundStyle(OB.ink)
                                if !isStatic {
                                    Stepper("", value: $state.countdown, in: 30...120, step: 30).labelsHidden()
                                }
                            }
                        }
                        SettingsDivider()
                        SettingsSwitchRow(
                            title: "Allow Drive mode",
                            detail: "Uses your real pointer & keyboard. Press Esc twice to stop.",
                            isOn: $state.driveConsent
                        )
                    }
                }
            SettingsSection("Screen sharing & memory") {
                SettingsCard {
                    VStack(spacing: 0) {
                        SettingsRow("Share") {
                            OBSegments(
                                label: "Share",
                                options: [(CaptureMode.screen, "Whole screen"), (.app, "One app")],
                                selection: $state.captureMode
                            )
                        }
                        if state.captureMode == .app {
                            SettingsDivider()
                            SettingsRow("App") {
                                if isStatic {
                                    OBFieldLook(text: state.privateApp.isEmpty ? "Pick an app" : state.privateApp, menu: true)
                                        .frame(width: 190)
                                } else {
                                    Picker("App", selection: $state.privateApp) {
                                        Text("Pick an app").tag("")
                                        ForEach(Self.appChoices(state.privateApp), id: \.self) { Text($0).tag($0) }
                                    }
                                    .labelsHidden().frame(width: 190)
                                }
                            }
                        }
                        SettingsDivider()
                        SettingsSwitchRow(
                            title: "Remember recent tasks",
                            isOn: $state.companion.memoryEnabled
                        )
                        if !memoryContents.isEmpty {
                            SettingsDivider()
                            SettingsRow("\(memoryContents.tasks.count) saved tasks") {
                                Button("Clear") {
                                    state.clearMemory()
                                    memoryContents = state.memory.load()
                                }
                                .buttonStyle(OBSecondaryButton())
                            }
                        }
                    }
                }
            }
            }
        }
    }

    static func appChoices(_ saved: String) -> [String] {
        var apps = AppState.shareableApps()
        if !saved.isEmpty, !apps.contains(saved) { apps.insert(saved, at: 0) }
        return apps
    }

    func permissionRow(_ name: String, _ ok: Bool, button: String = "Open", action: @escaping () -> Void) -> some View {
        SettingsRow(name) {
            HStack(spacing: 10) {
                OBStatusTag(on: ok, onText: "Allowed", offText: "Not yet")
                Button(button, action: action)
                    .buttonStyle(ok ? AnyButtonStyle(OBSecondaryButton()) : AnyButtonStyle(OBPrimaryButton()))
            }
        }
    }

    // MARK: - Shortcuts

    var shortcutsPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard {
                VStack(spacing: 0) {
                    SettingsRow("Push to talk (hold)") {
                        if isStatic {
                            OBKeycap(text: state.companion.talk.display, small: true)
                        } else {
                            ShortcutRecorder(current: state.companion.talk,
                                             others: [state.companion.stop, state.companion.open],
                                             clearable: false) { s in
                                if let s { state.companion.talk = s }
                            }
                        }
                    }
                    SettingsDivider()
                    SettingsRow("Open the Colleo bar") {
                        if isStatic {
                            OBKeycap(text: state.companion.open?.display ?? "None", small: true)
                        } else {
                            ShortcutRecorder(current: state.companion.open,
                                             others: [state.companion.talk, state.companion.stop],
                                             clearable: true) { s in
                                state.companion.open = s
                            }
                        }
                    }
                    SettingsDivider()
                    SettingsRow("Emergency stop") {
                        HStack(spacing: 4) {
                            OBKeycap(text: "esc", small: true)
                            OBKeycap(text: "esc", small: true)
                        }
                    }
                    SettingsDivider()
                    SettingsRow("Start or end a call") {
                        if isStatic {
                            OBKeycap(text: state.companion.call?.display ?? "None", small: true)
                        } else {
                            ShortcutRecorder(current: state.companion.call,
                                             others: [state.companion.talk, state.companion.stop, state.companion.open, state.companion.walkie],
                                             clearable: true) { s in state.companion.call = s }
                        }
                    }
                    SettingsDivider()
                    SettingsRow("Walkie-talkie to your team (hold)") {
                        if isStatic {
                            OBKeycap(text: state.companion.walkie?.display ?? "None", small: true)
                        } else {
                            ShortcutRecorder(current: state.companion.walkie,
                                             others: [state.companion.talk, state.companion.stop, state.companion.open],
                                             clearable: true) { s in state.companion.walkie = s }
                        }
                    }
                    SettingsDivider()
                    SettingsRow("Alternate stop") {
                        if isStatic {
                            OBKeycap(text: state.companion.stop?.display ?? "None", small: true)
                        } else {
                            ShortcutRecorder(current: state.companion.stop,
                                             others: [state.companion.talk, state.companion.open],
                                             clearable: true) { s in
                                state.companion.stop = s
                            }
                        }
                    }
                }
            }

            if let note = state.openShortcutNote ?? state.shortcutNote {
                Text(note).font(.caption).foregroundStyle(Theme.Palette.cutaway)
            }
            Text("Double-Esc always stops everything. Reserved macOS shortcuts are skipped automatically.")
                .font(.caption).foregroundStyle(OB.ink2)

            if state.companion.talk != .defaultTalk {
                Button("Restore ⌃Space") { state.companion.talk = .defaultTalk }
                    .buttonStyle(OBSecondaryButton())
            }
        }
    }
}

// MARK: - Settings Monochrome Components

private struct SettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(verbatim: tr(title).uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(OB.ink2)
                .padding(.leading, 4)
            content()
        }
    }
}

struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(OB.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(OB.line, lineWidth: 1))
    }
}

struct SettingsDivider: View {
    var body: some View {
        Rectangle().fill(OB.line).frame(height: 1).padding(.leading, 14)
    }
}

/// Everything a page has that few people need, one click away.
struct SettingsMore<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @ViewState private var open = false

    var body: some View {
        Button { withAnimation(Theme.Motion.reduce ? nil : .easeOut(duration: 0.18)) { open.toggle() } } label: {
            HStack(spacing: 7) {
                Text(open ? "Fewer options" : "More options").font(.system(size: 13, weight: .medium))
                Image(systemName: "chevron.down").font(.system(size: 10.5, weight: .semibold)).rotationEffect(.degrees(open ? 180 : 0))
            }
            .foregroundStyle(OB.ink2).padding(.horizontal, 4).frame(height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if open { content() }
    }
}

struct SettingsRow<Control: View>: View {
    let title: String
    @ViewBuilder var control: () -> Control

    init(_ title: String, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.control = control
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(OB.ink)
            Spacer(minLength: 8)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

private struct SettingsSwitchRow: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(OB.ink)
                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(OB.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule().fill(isOn ? OB.action : OB.line).frame(width: 34, height: 20)
                    Circle().fill(isOn ? OB.actionText : Color.white)
                        .frame(width: 16, height: 16)
                        .padding(2)
                        .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
    }
}

private struct SettingsModeSegments: View {
    @Binding var mode: InputMode
    var driveAllowed: Bool

    var body: some View {
        HStack(spacing: 3) {
            ForEach(InputMode.allCases, id: \.self) { m in
                let disabled = m == .drive && !driveAllowed
                let selected = mode == m
                Button { if !disabled { mode = m } } label: {
                    Text(m.title)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(disabled ? OB.ink2.opacity(0.45) : (selected ? OB.actionText : OB.ink))
                        .padding(.horizontal, 11)
                        .frame(height: 26)
                        .background(Capsule().fill(selected ? OB.action : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .help(disabled ? "Turn on Allow Drive mode in Safety & Privacy first" : m.note)
                .accessibilityLabel(m.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(OB.surface))
        .overlay(Capsule().stroke(OB.line, lineWidth: 1))
    }
}
