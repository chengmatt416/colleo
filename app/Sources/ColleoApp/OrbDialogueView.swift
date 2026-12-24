import ColleoClient
import ColleoCore
import SwiftUI

/// Top-bar native glass Orb matching `SpotlightMetrics.orbDiameter` (`54 × 54`)
/// so expanding into the voice orb or `640 × 57` Spotlight bar stays 1:1 with zero size jump.
struct CompactTopOrbView: View {
    var status: SpotlightOrbStatus
    var detail: String? = nil
    var micLevel: Double = 0
    var time: Double = 0
    var onTap: () -> Void
    @ViewState private var hovered = false
    @ViewState private var pressed = false

    static let diameter: CGFloat = SpotlightMetrics.orbDiameter  // 54 pt — matches voice orb 1:1

    var body: some View {
        let isBusy = status == .connecting || status == .thinking || status == .working
        let scale: CGFloat = pressed ? 0.92 : (hovered ? 1.06 : 1.0)
        let tip = detail.map { "Colleo · \($0)" } ?? "Colleo · \(status.label)"

        Button(action: onTap) {
            ZStack {
                if status == .listening && !Theme.Motion.reduce {
                    let pulse = max(0, min(1, micLevel))
                    Circle()
                        .stroke(Theme.Palette.ink.opacity(0.18 + pulse * 0.28), lineWidth: 1.5)
                        .frame(width: 34, height: 34)
                        .scaleEffect(0.88 + pulse * 0.42 + 0.05 * sin(time * 5.0))
                }

                if isBusy && !Theme.Motion.reduce {
                    Circle()
                        .trim(from: 0.0, to: status == .thinking ? 0.34 : 0.26)
                        .stroke(
                            Theme.Palette.ink.opacity(status == .thinking ? 0.65 : 0.48),
                            style: StrokeStyle(lineWidth: 1.9, lineCap: .round)
                        )
                        .rotationEffect(.radians(time * (status == .thinking ? 3.8 : 2.6)))
                } else if status == .waiting || status == .paused || status == .done || status == .error {
                    Circle()
                        .stroke(status.accent.opacity(0.72), lineWidth: 1.7)
                }

                orbIcon
                    .frame(width: 21, height: 21)
            }
            .frame(width: Self.diameter, height: Self.diameter)
            .spotlightGlass(Circle(),
                            emphasized: hovered || isBusy || status == .listening,
                            shimmering: status == .thinking || status == .listening,
                            time: time,
                            hovered: hovered)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .scaleEffect(scale)
        .animation(SpotlightMotion.tactile, value: hovered)
        .animation(SpotlightMotion.tactile, value: pressed)
        .animation(SpotlightMotion.content, value: status)
        .onHover { hovered = $0 }
        .help(tip)
        .accessibilityLabel(tip)
        .accessibilityHint("Click to toggle status dialogue")
    }

    @ViewBuilder
    private var orbIcon: some View {
        switch status {
        case .listening:
            SpotlightMicIcon()
                .stroke(Theme.Palette.ink, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
        case .done:
            SpotlightConfirmIcon()
                .stroke(OB.ok, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                .frame(width: 17, height: 13)
        case .error:
            Text("!")
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.Palette.cutaway)
        case .paused, .waiting:
            HStack(spacing: 4) {
                Capsule().fill(status.accent).frame(width: 2.8, height: 13)
                Capsule().fill(status.accent).frame(width: 2.8, height: 13)
            }
        case .thinking:
            let pulse = Theme.Motion.reduce ? 1.0 : 0.72 + 0.28 * sin(time * 4.5)
            Circle()
                .fill(Theme.Palette.ink.opacity(pulse))
                .frame(width: 8, height: 8)
                .scaleEffect(Theme.Motion.reduce ? 1.0 : 0.90 + 0.22 * sin(time * 4.5))
        case .connecting, .working, .idle:
            SpotlightCursorIcon()
                .stroke(Theme.Palette.ink.opacity(status == .idle ? 0.85 : 1.0),
                        style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
        }
    }
}

/// Apple Music / Spotify-inspired **horizontal synced lyrics** text view:
/// works for any length (short status OR extra-long 100+ word messages) with zero truncation.
/// Previous words glide softly left and dim; the newest active word enters smoothly from the right
/// inside a faded horizontal viewport using `ScrollViewReader` spring scrolling.
struct StreamingWordText: View {
    let text: String
    var font: Font = .system(size: 12.5, weight: .medium)
    var color: Color = Theme.Palette.ink
    var lineLimit: Int = 1
    var alignment: TextAlignment = .leading
    var wordIntervalMs: Int = 220
    var staticRender: Bool = false

    @ViewState private var activeIndex: Int = 0
    @ViewState private var animationToken: UUID = UUID()

    private var words: [String] {
        text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    }

    var body: some View {
        let shouldInstant = Theme.Motion.reduce || staticRender || ProcessInfo.processInfo.environment["COLLEO_SOLID"] == "1"
        let currentIdx = shouldInstant ? max(0, words.count - 1) : min(activeIndex, max(0, words.count - 1))
        let useHorizontalFlow = (lineLimit == 1) || (words.count > 14)

        Group {
            if words.isEmpty {
                EmptyView()
            } else if useHorizontalFlow {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            Spacer(minLength: 10)
                            ForEach(Array(words.enumerated()), id: \.offset) { idx, word in
                                let isNewest = (idx == currentIdx)
                                let isPast = (idx < currentIdx)
                                Text(word)
                                    .font(isNewest ? font.weight(.semibold) : font)
                                    .foregroundStyle(
                                        isNewest ? color
                                            : (isPast ? color.opacity(0.42) : color.opacity(shouldInstant ? 0.65 : 0.14))
                                    )
                                    .scaleEffect(isNewest ? 1.04 : 0.97)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .id(idx)
                            }
                            Spacer(minLength: 10)
                        }
                        .frame(minWidth: 0)
                        .animation(
                            Theme.Motion.reduce ? nil : .spring(response: 0.38, dampingFraction: 0.86),
                            value: currentIdx
                        )
                    }
                    .scrollDisabled(false)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.08),
                                .init(color: .black, location: 0.92),
                                .init(color: .clear, location: 1.0),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .onChange(of: currentIdx) { _, idx in
                        guard !shouldInstant else { return }
                        withAnimation(.spring(response: 0.44, dampingFraction: 0.88)) {
                            proxy.scrollTo(idx, anchor: .center)
                        }
                    }
                    .onAppear {
                        if !shouldInstant {
                            proxy.scrollTo(0, anchor: .leading)
                        }
                    }
                }
                .frame(height: lineLimit == 1 ? 20 : 24)
            } else {
                // Short multi-line text bubble: crisp wrapped layout with horizontal word-by-word glow
                let attributed: AttributedString = {
                    var result = AttributedString()
                    for (idx, word) in words.enumerated() {
                        var part = AttributedString(idx == 0 ? word : " " + word)
                        let isNewest = idx == currentIdx
                        part.font = isNewest ? font.weight(.semibold) : font
                        if idx < currentIdx {
                            part.foregroundColor = color.opacity(0.72)
                        } else if isNewest {
                            part.foregroundColor = color
                        } else {
                            part.foregroundColor = color.opacity(0.0)
                        }
                        result.append(part)
                    }
                    return result
                }()
                Text(attributed)
                    .multilineTextAlignment(alignment)
                    .fixedSize(horizontal: false, vertical: true)
                    .animation(.spring(response: 0.34, dampingFraction: 0.86), value: currentIdx)
            }
        }
        .onAppear {
            if shouldInstant {
                activeIndex = max(0, words.count - 1)
            } else {
                startStream()
            }
        }
        .onChange(of: text) { _, _ in
            if shouldInstant {
                activeIndex = max(0, words.count - 1)
            } else {
                startStream()
            }
        }
    }

    private func startStream() {
        let token = UUID()
        animationToken = token
        activeIndex = 0
        let total = words.count
        guard total > 1 else { return }
        // Slightly quicker cadence on very long text so everything reads smoothly in a few seconds.
        let stepMs = total > 24 ? max(115, wordIntervalMs - 70) : wordIntervalMs
        Task { @MainActor in
            while animationToken == token {
                for i in 1..<total {
                    try? await Task.sleep(for: .milliseconds(stepMs))
                    guard animationToken == token else { return }
                    withAnimation(.spring(response: 0.40, dampingFraction: 0.86)) {
                        activeIndex = i
                    }
                }
                // Extra-long text gently loops after a pause so no word is ever permanently missed.
                if total > 14 {
                    try? await Task.sleep(for: .milliseconds(1600))
                    guard animationToken == token else { return }
                    withAnimation(.easeInOut(duration: 0.35)) {
                        activeIndex = 0
                    }
                } else {
                    break
                }
            }
        }
    }
}

/// Minimal "just texted me" dialogue + single-pill "doing now" capsule.
/// Features word-by-word animated reveals, specular glass, and tactile micro-chips.
struct OrbDialogueView: View {
    @ObservedObject var state: AppState
    @ObservedObject var overlayModel: BuddyModel
    var status: SpotlightOrbStatus
    var width: CGFloat = 320
    var time: Double = 0
    var onAsk: () -> Void = {}
    var onStop: () -> Void = {}
    var onOpenHistory: () -> Void = {}
    var onCollapse: () -> Void = {}
    var onDismissError: () -> Void = {}
    var onRequestReplyFocus: () -> Void = {}

    @ViewState private var clarifyText = ""
    @ViewState private var chipsRevealed = false
    @FocusState private var replyFocused: Bool
    @Environment(\.onboardingStatic) private var isStatic

    private var isWorking: Bool {
        state.listening || state.live
            || overlayModel.state == .working
            || overlayModel.state == .thinking
            || state.current?.state == "active"
    }

    /// Strictly shows what the AGENT is actually doing right now — NEVER what the user typed.
    private var capsuleText: String {
        if state.listening { return "Listening…" }
        if state.runState.paused {
            return state.previewHandsOn ? "Your turn. Hand back when you are done"
                : state.runState.reason == "input" ? "Paused: you moved the mouse" : "Paused"
        }
        if state.runState.takeover { return "Using your mouse · " + workText }
        if state.live && !taskRunning { return "Listening, talk any time" }
        return workText
    }

    private var taskRunning: Bool {
        state.current?.state == "active" || overlayModel.state == .thinking || overlayModel.state == .working
    }

    private var workText: String {
        if let active = state.current?.steps.last(where: { $0.status == .active }) {
            let t = active.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { return t }
        }
        if let latest = state.current?.steps.last {
            let t = latest.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty {
                if latest.status == .failed, let err = latest.error, !err.isEmpty {
                    let shortErr = err.split(separator: ":").first.map(String.init) ?? err
                    return t.hasPrefix("Failed:") ? "\(t) (\(shortErr))" : "Failed: \(t) (\(shortErr))"
                }
                return t
            }
        }
        let label = overlayModel.labelText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !label.isEmpty && overlayModel.state != .idle && label.lowercased() != "ready" {
            return label
        }
        switch overlayModel.state {
        case .thinking: return "Thinking…"
        case .working: return "Working…"
        case .waiting: return "Waiting for you"
        case .paused: return "Paused"
        case .done: return "Done"
        case .error: return "Something went wrong"
        case .listening: return "Listening…"
        case .idle: break
        }
        if state.status == .connecting { return "Connecting…" }
        if let answer = state.answer, !answer.isEmpty, !state.answerIsProblem { return answer }
        return "Ready"
    }

    private var dotColor: Color {
        if status == .error { return Theme.Palette.cutaway }
        if status == .waiting || status == .paused { return Theme.Palette.hold }
        if isWorking || status == .done { return OB.ok }
        return Theme.Palette.ink2.opacity(0.65)
    }

    /// What went wrong now. The last answer of an earlier task is not it.
    private var problem: String? {
        if state.answerIsProblem, let a = state.answer { return a }
        let label = overlayModel.labelText.trimmingCharacters(in: .whitespacesAndNewlines)
        return overlayModel.state == .error && !label.isEmpty ? label : state.brainNote
    }

    private var activeMessageKey: String {
        if let c = overlayModel.confirm { return "c:\(c.id)" }
        if let q = overlayModel.clarify { return "q:\(q.id)" }
        if state.planCardShown { return "plan" }
        if status == .error, let err = problem { return "e:\(err)" }
        return "cap:\(capsuleText)"
    }

    var body: some View {
        VStack(spacing: 6) {
            if let c = overlayModel.confirm {
                let ratio = c.total > 0 ? max(0, min(1, c.remaining(at: time) / c.total)) : 0
                textBubble(c.summary, accent: ratio, time: time)
                    .onHover { overlayModel.hoverConfirm($0) }
                HStack(spacing: 6) {
                    microChip("No", key: "esc", filled: false, highlighted: overlayModel.highlighted == 0) {
                        overlayModel.flashAndAnswerConfirm(false, source: .click)
                    }
                    microChip("Approve", key: "↩", filled: true, highlighted: overlayModel.highlighted == 1) {
                        overlayModel.flashAndAnswerConfirm(true, source: .click)
                    }
                }
                .opacity(chipsRevealed || isStatic ? 1 : 0)
                .offset(y: chipsRevealed || isStatic ? 0 : 4)
            } else if let q = overlayModel.clarify {
                textBubble(q.prompt, accent: nil, time: time)
                    .onHover { overlayModel.hoverClarify($0) }
                replyCapsule
                    .opacity(chipsRevealed || isStatic ? 1 : 0)
                    .offset(y: chipsRevealed || isStatic ? 0 : 4)
            } else if status == .error, let err = problem {
                textBubble(err, accent: nil, isError: true, time: time)
                microChip("Dismiss", filled: false, action: onDismissError)
                    .opacity(chipsRevealed || isStatic ? 1 : 0)
            } else if state.planCardShown, let plan = state.plan {
                PlanCardView(state: state, overlayModel: overlayModel, plan: plan, time: time)
            } else {
                doingNowCapsule
                if let plan = state.plan, plan.underWay {
                    microChip("Plan · \(plan.doneCount) of \(plan.counted.count)", filled: false) { state.planOpen = true }
                }
                if state.runState.paused {
                    HStack(spacing: 6) {
                        microChip("Stop", filled: false, action: onStop)
                        microChip(state.previewHandsOn ? "Hand back" : "Resume", filled: true) {
                            state.previewHandsOn ? state.handBack() : state.resumeTask()
                        }
                    }
                } else if state.runState.takeover {
                    Text("Move the mouse to pause · Esc twice stops")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Theme.Palette.ink2)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .spotlightGlass(Capsule(), time: time)
                }
            }
        }
        .frame(maxWidth: width)
        .onAppear { revealChips() }
        .onChange(of: activeMessageKey) { _, _ in revealChips() }
    }

    private func revealChips() {
        if Theme.Motion.reduce || isStatic {
            chipsRevealed = true
            return
        }
        chipsRevealed = false
        withAnimation(.spring(response: 0.36, dampingFraction: 0.78).delay(0.14)) {
            chipsRevealed = true
        }
    }

    // MARK: - Doing-Now Capsule

    private var doingNowCapsule: some View {
        let pulse: CGFloat = (isWorking && !Theme.Motion.reduce) ? (0.86 + 0.24 * CGFloat(0.5 + 0.5 * sin(time * 4.5))) : 1.0
        return HStack(spacing: 6) {
            Button(action: onAsk) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6.5, height: 6.5)
                        .scaleEffect(pulse)
                    StreamingWordText(
                        text: capsuleText,
                        font: .system(size: 12, weight: .medium),
                        color: Theme.Palette.ink,
                        lineLimit: 1,
                        alignment: .center,
                        wordIntervalMs: 210,
                        staticRender: isStatic
                    )
                    .frame(minWidth: 110, maxWidth: 236)
                    if let current = state.current, current.state == "active" {
                        Text(formatDuration(current.duration))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.Palette.ink3)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .spotlightGlass(Capsule(), emphasized: false, shimmering: isWorking, time: time)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Click to open the Colleo bar")
            .accessibilityLabel(capsuleText)

            if isWorking {
                Button(action: onStop) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.Palette.cutaway)
                        .frame(width: 30, height: 30)
                        .spotlightGlass(Circle(), time: time)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Stop task")
                .accessibilityLabel("Stop task")
            }
        }
    }

    // MARK: - Text-Message Bubble

    private func textBubble(_ message: String, accent countdownRatio: Double?, isError: Bool = false, time: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        return VStack(alignment: .center, spacing: 0) {
            StreamingWordText(
                text: message,
                font: .system(size: 12.5, weight: .medium),
                color: isError ? Theme.Palette.cutaway : Theme.Palette.ink,
                lineLimit: 3,
                alignment: .center,
                wordIntervalMs: 44,
                staticRender: isStatic
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(maxWidth: width)
        .overlay(alignment: .bottom) {
            if let ratio = countdownRatio {
                GeometryReader { geo in
                    let usable = max(0, geo.size.width - 32)
                    Capsule()
                        .fill(Theme.Palette.hold)
                        .frame(width: usable * ratio, height: 2.2)
                        .padding(.horizontal, 16)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 3.5)
                }
                .allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .spotlightGlass(shape, emphasized: true, shimmering: false, time: time)
    }

    // MARK: - Quick-Reply Chips

    private var replyCapsule: some View {
        HStack(spacing: 6) {
            TextField("Reply…", text: $clarifyText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Theme.Palette.ink)
                .focused($replyFocused)
                .onSubmit { sendClarify() }
                .onKeyPress(.escape) {
                    if !clarifyText.isEmpty {
                        clarifyText = ""
                        return .handled
                    }
                    overlayModel.answerClarify(nil, source: .key)
                    return .handled
                }
            Button {
                sendClarify()
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.Palette.surface)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Theme.Palette.ink))
            }
            .buttonStyle(.plain)
            .disabled(clarifyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.leading, 12)
        .padding(.trailing, 5)
        .frame(width: min(width, 244), height: 32)
        .spotlightGlass(Capsule(), emphasized: replyFocused, time: time)
        .contentShape(Capsule())
        .onTapGesture {
            onRequestReplyFocus()
            replyFocused = true
        }
        .onAppear {
            onRequestReplyFocus()
            DispatchQueue.main.async {
                replyFocused = true
            }
        }
    }

    private func keyHint(_ key: String, filled: Bool = false) -> some View {
        Text(key)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle((filled ? Theme.Palette.surface : Theme.Palette.ink).opacity(0.6))
            .accessibilityHidden(true)
    }

    /// Around the choice Return would take.
    private func ring(_ on: Bool) -> some View {
        Capsule().strokeBorder(Theme.Palette.canopy, lineWidth: 2).opacity(on ? 1 : 0)
    }

    private func microChip(_ title: String, key: String? = nil, filled: Bool, highlighted: Bool = false,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(filled ? Theme.Palette.surface : Theme.Palette.ink)
                if let key, overlayModel.keysTaken { keyHint(key, filled: filled) }
            }
                .padding(.horizontal, 13)
                .frame(height: 26)
                .background {
                    if filled {
                        Capsule().fill(Theme.Palette.ink)
                    } else {
                        Color.clear.spotlightGlass(Capsule(), time: time)
                    }
                }
                .overlay { ring(highlighted) }
        }
        .buttonStyle(.plain)
    }

    private func sendClarify() {
        let trimmed = clarifyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        clarifyText = ""
        overlayModel.answerClarify(trimmed, source: .key)
    }
}

/// Standalone host view for the independent Dialogue Window (separate from the Orb).
struct IndependentDialogueHostView: View {
    @ObservedObject var state: AppState
    @ObservedObject var overlayModel: BuddyModel
    var onAsk: () -> Void = {}
    var onStop: () -> Void = {}
    var onOpenHistory: () -> Void = {}
    var onCollapse: () -> Void = {}
    var onDismissError: () -> Void = {}
    var onRequestReplyFocus: () -> Void = {}

    static let panelSize = CGSize(width: 400, height: 184)
    /// The plan card needs more room.
    static let planSize = CGSize(width: 512, height: 640)
    static func size(_ state: AppState) -> CGSize { state.planCardShown ? planSize : panelSize }

    private var status: SpotlightOrbStatus {
        if state.listening || state.live { return .listening }
        if case .unreachable = state.status { return .error }
        if state.status == .connecting { return .connecting }
        switch overlayModel.state {
        case .listening, .thinking, .working, .waiting, .paused:
            return SpotlightOrbStatus(buddyState: overlayModel.state)
        case .error:
            return .error
        case .done, .idle:
            break
        }
        switch state.label {
        case .listening, .thinking, .working, .waiting, .paused:
            return SpotlightOrbStatus(buddyState: state.label)
        default:
            break
        }
        // Always surface a recorded failure/give-up message in the Dialogue window
        // instead of letting a resting idle/Ready label hide it.
        if state.answerIsProblem && state.answer != nil { return .error }
        if overlayModel.state == .done { return .done }
        return .idle
    }

    var body: some View {
        TimelineView(.animation(paused: Theme.Motion.reduce || !status.isAnimated)) { _ in
            let now = overlayModel.pose.time
            VStack {
                OrbDialogueView(
                    state: state,
                    overlayModel: overlayModel,
                    status: status,
                    width: 328,
                    time: now,
                    onAsk: onAsk,
                    onStop: onStop,
                    onOpenHistory: onOpenHistory,
                    onCollapse: onCollapse,
                    onDismissError: onDismissError,
                    onRequestReplyFocus: onRequestReplyFocus
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 24)
            .padding(.horizontal, 36)
            .padding(.bottom, 28)
        }
        .frame(width: Self.size(state).width, height: Self.size(state).height)
        .background(Color.clear)
    }
}
