import ColleoClient
import ColleoCore
import SwiftUI

/// Unified Spotlight menu (`640 × 57`) that smoothly compacts into a `54 × 54`
/// native glass status Orb when not in input, expands without locking focus,
/// and reflects both mouse clicks and keyboard input with tactile visual feedback.
struct PopoverView: View {
    @ObservedObject var state: AppState
    @ObservedObject var overlayModel: BuddyModel
    var openSettings: () -> Void = {}
    var openHistory: () -> Void = {}
    var maximumHeight: CGFloat? = nil
    /// Explicit mode overrides for previews/shots.
    var initialVoiceMode: Bool = false
    var initialExpanded: Bool? = nil
    var initialOrbStatus: SpotlightOrbStatus? = nil
    var initialDialogueOpen: Bool = false
    /// When true, applies transparent shadow padding inside the view so floating
    /// window shadows and spring overshoot never clip.
    var includeShadowPadding: Bool = false

    static let dialogueWidth: CGFloat = 320
    static let dialogueGap: CGFloat = 6
    static let dialogueMaxHeight: CGFloat = 136

    @ViewState private var voiceMode: Bool = false
    @ViewState private var historyIndex: Int = -1
    @ViewState private var savedLiveDraft: String = ""
    @ViewState private var clarifyDraft: String = ""
    @ViewState private var appeared: Bool = false
    @FocusState var askFocused: Bool

    init(state: AppState, openSettings: @escaping () -> Void = {}, openHistory: @escaping () -> Void = {},
         maximumHeight: CGFloat? = nil, initialVoiceMode: Bool = false,
         initialExpanded: Bool? = nil, initialOrbStatus: SpotlightOrbStatus? = nil,
         initialDialogueOpen: Bool = false,
         includeShadowPadding: Bool = false)
    {
        self.state = state
        self.overlayModel = state.overlay.model
        self.openSettings = openSettings
        self.openHistory = openHistory
        self.maximumHeight = maximumHeight
        self.initialVoiceMode = initialVoiceMode
        self.initialExpanded = initialExpanded
        self.initialOrbStatus = initialOrbStatus
        self.initialDialogueOpen = initialDialogueOpen
        self.includeShadowPadding = includeShadowPadding
        self._voiceMode = ViewState(wrappedValue: initialVoiceMode)
    }

    func makeController() -> NSHostingController<PopoverView> {
        let host = NSHostingController(rootView: self)
        host.sizingOptions = [.preferredContentSize]
        let pad = includeShadowPadding ? SpotlightMetrics.shadowPadding : EdgeInsets()
        let size = CGSize(
            width: SpotlightMetrics.totalWidth + pad.leading + pad.trailing,
            height: SpotlightMetrics.height + pad.top + pad.bottom
        )
        host.view.setFrameSize(size)
        return host
    }

    private var activeMode: SpotlightMode {
        (voiceMode || state.listening || state.live) ? .voice : .cursor
    }

    private var isPromptActive: Bool {
        overlayModel.confirm != nil || overlayModel.decision != nil || overlayModel.clarify != nil
    }

    private var isBarShown: Bool {
        if let forced = initialExpanded {
            return forced || isPromptActive
        }
        return state.spotlightExpanded || state.listening || state.inCall || isPromptActive
    }

    private var orbStatus: SpotlightOrbStatus {
        if let override = initialOrbStatus { return override }
        if state.listening || state.live { return .listening }
        if case .unreachable = state.status { return .error }
        if state.status == .connecting { return .connecting }
        if overlayModel.state != .idle { return SpotlightOrbStatus(buddyState: overlayModel.state) }
        if state.label != .idle { return SpotlightOrbStatus(buddyState: state.label) }
        if state.answerIsProblem && state.answer != nil { return .error }
        return .idle
    }

    private var orbDetail: String? {
        if let d = state.brainNote, state.status != .connected { return d }
        if let current = state.current, !current.title.isEmpty { return current.title }
        if !overlayModel.labelText.isEmpty && overlayModel.state != .idle { return overlayModel.labelText }
        return nil
    }

    private var isShimmering: Bool {
        if !isBarShown { return orbStatus == .thinking || orbStatus == .listening }
        if activeMode == .voice { return state.listening || state.live || initialVoiceMode }
        return overlayModel.state == .thinking || overlayModel.state == .working
    }

    private var needsAnimationClock: Bool {
        if Theme.Motion.reduce { return false }
        if !isBarShown { return orbStatus.isAnimated }
        return activeMode == .voice || isShimmering || isPromptActive
    }

    var body: some View {
        TimelineView(.animation(paused: !needsAnimationClock)) { _ in
            let now = overlayModel.pose.time
            ZStack {
                if let d = overlayModel.decision {
                    DecisionPill(
                        prompt: d.prompt,
                        options: d.options,
                        remaining: d.remaining(at: now),
                        total: d.total,
                        hovering: d.hoverStart != nil,
                        mode: activeMode,
                        micLevel: overlayModel.micLevel,
                        time: now,
                        flashingOption: overlayModel.activeOptionFlash,
                        highlighted: overlayModel.highlighted,
                        onToggleMode: toggleMode,
                        onChoose: { choice, source in overlayModel.flashAndAnswerDecision(choice, source: source) },
                        onCancel: { overlayModel.flashAndAnswerDecision(nil, source: .click) }
                    )
                    .onHover { overlayModel.hoverDecision($0) }
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.92)),
                        removal: .opacity.combined(with: .scale(scale: 0.96))
                    ))
                } else if let c = overlayModel.confirm {
                    ConfirmPill(
                        summary: c.summary,
                        remaining: c.remaining(at: now),
                        total: c.total,
                        hovering: c.hoverStart != nil,
                        mode: activeMode,
                        micLevel: overlayModel.micLevel,
                        time: now,
                        cancelFlashing: overlayModel.cancelFlash,
                        confirmFlashing: overlayModel.confirmFlash,
                        highlighted: overlayModel.highlighted,
                        onToggleMode: toggleMode,
                        onApprove: { overlayModel.flashAndAnswerConfirm(true, source: $0) },
                        onCancel: { overlayModel.flashAndAnswerConfirm(false, source: .click) }
                    )
                    .onHover { overlayModel.hoverConfirm($0) }
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.92)),
                        removal: .opacity.combined(with: .scale(scale: 0.96))
                    ))
                } else if let q = overlayModel.clarify {
                    clarifyPill(q, time: now)
                        .onHover { overlayModel.hoverClarify($0) }
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.92)),
                            removal: .opacity.combined(with: .scale(scale: 0.96))
                        ))
                } else if isBarShown {
                    expandedPill(time: now)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.88)),
                            removal: .opacity.combined(with: .scale(scale: 0.88))
                        ))
                } else {
                    CompactTopOrbView(
                        status: orbStatus,
                        detail: orbDetail,
                        micLevel: overlayModel.micLevel,
                        time: now,
                        onTap: toggleOrbDialogue
                    )
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.72)),
                        removal: .opacity.combined(with: .scale(scale: 0.72))
                    ))
                }
            }
            .frame(width: SpotlightMetrics.totalWidth, height: contentHeight, alignment: .top)
            .onHover { hovering in
                state.spotlightHovered = hovering
            }
        }
        .frame(width: SpotlightMetrics.totalWidth, height: contentHeight, alignment: .top)
        .scaleEffect(appeared || Theme.Motion.reduce ? 1.0 : 0.90)
        .opacity(appeared ? 1.0 : 0.0)
        .blur(radius: appeared || Theme.Motion.reduce ? 0 : 3)
        .padding(includeShadowPadding ? SpotlightMetrics.shadowPadding : EdgeInsets())
        .background(Color.clear)
        .onAppear {
            if initialVoiceMode { voiceMode = true }
            if isBarShown && activeMode == .cursor { askFocused = true }
            withAnimation(SpotlightMotion.summon) {
                appeared = true
            }
        }
        .onChange(of: state.focusRequestID) { _, _ in
            if isBarShown && activeMode == .cursor && !isPromptActive {
                askFocused = true
            }
            if !appeared {
                withAnimation(SpotlightMotion.summon) { appeared = true }
            }
        }
        .onChange(of: state.listening) { _, listening in
            if listening { voiceMode = true }
        }
        .onChange(of: state.spotlightExpanded) { _, expanded in
            if expanded && activeMode == .cursor && !isPromptActive {
                askFocused = true
            } else if !expanded && !state.listening && !state.live {
                askFocused = false
                voiceMode = false
            }
        }
        .onChange(of: overlayModel.clarify?.id) { _, id in
            if id != nil && activeMode == .cursor {
                askFocused = true
            }
        }
        .animation(SpotlightMotion.morph, value: isBarShown)
        .animation(SpotlightMotion.morph, value: overlayModel.confirm?.id)
        .animation(SpotlightMotion.morph, value: overlayModel.decision?.id)
        .animation(SpotlightMotion.morph, value: overlayModel.clarify?.id)
        .animation(SpotlightMotion.content, value: activeMode)
    }

    /// The choice menu needs a row for each option; everything else is one bar.
    private var contentHeight: CGFloat {
        overlayModel.decision.map { SpotlightMetrics.menuHeight(options: $0.options.count) } ?? SpotlightMetrics.height
    }

    private func toggleOrbDialogue() {
        withAnimation(SpotlightMotion.morph) {
            state.orbDialogueOpen.toggle()
        }
    }

    private func expandFromOrb() {
        withAnimation(SpotlightMotion.morph) {
            state.orbDialogueOpen = false
            state.spotlightExpanded = true
            voiceMode = false
        }
        state.onExpandSpotlight?()
        state.requestAskFocus()
    }

    private func collapseToOrb() {
        if state.listening { state.stopListening() }
        withAnimation(SpotlightMotion.morph) {
            voiceMode = false
            state.spotlightExpanded = false
            askFocused = false
        }
        state.onCollapseSpotlight?()
    }

    private func toggleMode() {
        withAnimation(SpotlightMotion.content) {
            if activeMode == .voice {
                if state.listening { state.stopListening() }
                if state.live { state.setLive(false) }
                voiceMode = false
                askFocused = true
            } else {
                voiceMode = true
                askFocused = false
                // Talk any time, also while it works; hold the talk
                // shortcut for one request instead.
                if !state.listening && !state.live {
                    state.setLive(true)
                    if !state.live { voiceMode = false }
                }
            }
        }
    }

    private func clarifyPill(_ q: BuddyModel.Clarify, time: Double) -> some View {
        SpotlightPillShell(
            width: SpotlightMetrics.totalWidth,
            mode: activeMode,
            shimmering: true,
            micLevel: overlayModel.micLevel,
            time: time,
            onToggleMode: toggleMode
        ) {
            if activeMode == .voice {
                SpotlightWaveform(
                    level: overlayModel.micLevel,
                    time: time,
                    active: state.listening || state.live || initialVoiceMode
                )
                .contentShape(Rectangle())
                .onTapGesture { toggleMode() }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                TextField(q.prompt, text: $clarifyDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(P.ink)
                    .focused($askFocused)
                    .onSubmit {
                        let trimmed = clarifyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        clarifyDraft = ""
                        overlayModel.answerClarify(trimmed, source: .key)
                        collapseToOrb()
                    }
                    .onKeyPress(.escape) {
                        if !clarifyDraft.isEmpty {
                            clarifyDraft = ""
                            return .handled
                        }
                        overlayModel.answerClarify(nil, source: .key)
                        collapseToOrb()
                        return .handled
                    }
                    .accessibilityLabel(q.prompt)
                    .help(q.prompt)
            }
        }
    }

    private var placeholderText: String {
        if let plan = state.plan {
            if plan.state == "review" { return "Say what to change, or “go ahead”…" }
            if plan.underWay { return "Add to the plan, or ask…" }
        }
        if let current = state.current, !current.title.isEmpty {
            return current.title
        }
        if let answer = state.answer, !answer.isEmpty {
            return answer
        }
        if state.status != .connected, let note = state.brainNote {
            return note
        }
        return "Ask Colleo…"
    }

    private func expandedPill(time: Double) -> some View {
        SpotlightPillShell(
            width: SpotlightMetrics.totalWidth,
            mode: activeMode,
            shimmering: isShimmering,
            micLevel: overlayModel.micLevel,
            time: time,
            onToggleMode: toggleMode
        ) {
            if state.inCall {
                HStack(spacing: 10) {
                    SpotlightWaveform(level: state.callMuted ? 0 : overlayModel.micLevel, time: time, active: !state.callMuted)
                    CallControls(state: state)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else if activeMode == .voice {
                SpotlightWaveform(
                    level: overlayModel.micLevel,
                    time: time,
                    active: state.listening || state.live || initialVoiceMode
                )
                .contentShape(Rectangle())
                .onTapGesture { toggleMode() }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                HStack(spacing: 8) {
                TextField(placeholderText, text: $state.draft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(P.ink)
                    .focused($askFocused)
                    // The field exists only from here on: asked for earlier, the
                    // keyboard does not come and the first letter is lost.
                    .onAppear { DispatchQueue.main.async { askFocused = true } }
                    .onSubmit { submitDraft() }
                    .onChange(of: state.draft) { _, _ in state.holdPlan() }
                    .onKeyPress(.upArrow) { recallPrompt(older: true) }
                    .onKeyPress(.downArrow) { recallPrompt(older: false) }
                    .onKeyPress(.escape) {
                        if !state.draft.isEmpty {
                            state.draft = ""
                            historyIndex = -1
                            return .handled
                        }
                        collapseToOrb()
                        return .handled
                    }
                    .accessibilityLabel("Ask Colleo")
                callButton
                planButton
                takeoverButton
                }
                    .transition(.opacity.combined(with: .offset(y: 2)))
            }
        }
    }

    /// Opens the line until the user hangs up.
    private var callButton: some View {
        Button { state.startCall() } label: {
            Image(systemName: "phone.fill")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(P.ink3)
                .frame(width: 28, height: 28).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Start a call\(state.companion.call.map { " (\($0.display))" } ?? "")")
        .accessibilityLabel("Start a call")
    }

    /// The next request gets a plan to review first, whatever its size.
    private var planButton: some View {
        Button { state.togglePlanNext() } label: {
            Image(systemName: "list.bullet.clipboard")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(state.planNext ? P.canopy : P.ink3)
                .frame(width: 28, height: 28)
                .background(Circle().fill(P.ink.opacity(state.planNext ? 0.10 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!state.planPossible)
        .help(state.planNext ? "The next request gets a plan first. Click to turn that off."
              : "Make a plan for the next request")
        .accessibilityLabel("Make a plan first")
        .accessibilityValue(state.planNext ? "On" : "Off")
    }

    /// Colleo works with the real mouse and keyboard, where the user can watch.
    private var takeoverButton: some View {
        Button { state.setTakeover(!state.takeoverOn) } label: {
            Image(systemName: state.takeoverOn ? "cursorarrow.motionlines" : "cursorarrow")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(state.takeoverOn ? P.canopy : P.ink3)
                .frame(width: 28, height: 28)
                .background(Circle().fill(P.ink.opacity(state.takeoverOn ? 0.10 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(state.takeoverOn ? "Colleo uses your mouse for this task. Click to stop that."
              : "Let Colleo use your mouse and keyboard for this task")
        .accessibilityLabel("Let Colleo use my mouse and keyboard")
        .accessibilityValue(state.takeoverOn ? "On" : "Off")
    }

    func submitDraft() {
        let text = state.draft
        historyIndex = -1
        savedLiveDraft = ""
        guard state.ask(text) else { return }
        collapseToOrb()
    }

    func recallPrompt(older: Bool) -> KeyPress.Result {
        let prompts = state.recentPrompts
        guard !prompts.isEmpty else { return .ignored }
        if older {
            if historyIndex == -1 {
                guard state.draft.isEmpty || prompts.contains(state.draft) else { return .ignored }
                savedLiveDraft = state.draft
            }
            let next = min(historyIndex + 1, prompts.count - 1)
            guard next != historyIndex else { return .handled }
            historyIndex = next
            state.draft = prompts[next]
            return .handled
        } else {
            guard historyIndex >= 0 else { return .ignored }
            let next = historyIndex - 1
            historyIndex = next
            state.draft = next >= 0 ? prompts[next] : savedLiveDraft
            return .handled
        }
    }
}
