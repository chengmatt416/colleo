import AppKit
import SwiftUI

/// The Drop: a circle (r 9, centre 16,16 in a 28 pt box) with a tangent point
/// at (3, 3), which is the hotspot.
public struct DropShape: Shape {
    public init() {}
    public func path(in rect: CGRect) -> Path {
        let k = rect.width / 28
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        var path = Path()
        path.move(to: p(3, 3))
        path.addLine(to: p(18.43, 7.34))
        let c = p(16, 16)
        let a0 = atan2(7.34 - 16, 18.43 - 16)
        let a1 = atan2(18.43 - 16, 7.34 - 16)
        path.addArc(center: c, radius: 9 * k, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// Inner glyph: pause bars, check or "!".
struct BuddyGlyph: View {
    let state: BuddyState
    var body: some View {
        Group {
            switch state {
            case .paused, .waiting:
                HStack(spacing: 2.2) {
                    RoundedRectangle(cornerRadius: 0.8).frame(width: 2.2, height: 7)
                    RoundedRectangle(cornerRadius: 0.8).frame(width: 2.2, height: 7)
                }
            case .error:
                Text("!").font(.system(size: 10, weight: .heavy))
            case .done:
                Image(systemName: "checkmark").font(.system(size: 7.5, weight: .heavy))
            default:
                EmptyView()
            }
        }
        .foregroundStyle(.white)
        .position(x: 16, y: 16)
        .transition(.scale.combined(with: .opacity))
    }
}

/// The companion body with its state effects. 28 x 28, tip at (3, 3).
public struct BuddyView: View {
    public let state: BuddyState
    public var micLevel: Double = 0
    public var time: Double = 0
    public var breath: Double = 0
    public var burst: Double? = nil  // seconds since a done burst started

    public init(state: BuddyState, micLevel: Double = 0, time: Double = 0, breath: Double = 0, burst: Double? = nil) {
        self.state = state
        self.micLevel = micLevel
        self.time = time
        self.breath = breath
        self.burst = burst
    }

    var glow: (Color, CGFloat, CGFloat) {
        switch state {
        case .waiting, .paused: return (Theme.Palette.hold.opacity(0.45), 7, 4)
        case .error: return (Theme.Palette.cutaway.opacity(0.4), 6, 4)
        case .working: return (Theme.Palette.canopy.opacity(0.55), 10, 6)
        default: return (Theme.Palette.canopy.opacity(0.40), 6, 4)
        }
    }

    public var body: some View {
        let reduce = Theme.Motion.reduce
        ZStack {
            if state == .listening {
                let lv = micLevel
                Circle().stroke(Theme.Palette.canopy, lineWidth: 1.6)
                    .frame(width: 22, height: 22)
                    .scaleEffect(reduce ? 1.3 : 1 + lv * 0.9)
                    .opacity(reduce ? 0.2 + lv * 0.5 : 0.55)
                    .position(x: 16, y: 16)
                if !reduce {
                    Circle().stroke(Theme.Palette.canopy, lineWidth: 1.2)
                        .frame(width: 22, height: 22)
                        .scaleEffect(1.3 + lv * 1.3)
                        .opacity(0.22)
                        .position(x: 16, y: 16)
                }
            }
            if let b = burst, b < 0.6 {
                Circle().stroke(Theme.Palette.landed, lineWidth: 2)
                    .frame(width: 22, height: 22)
                    .scaleEffect(0.6 + 1.6 * (b / 0.6))
                    .opacity(0.5 * (1 - b / 0.6))
                    .position(x: 16, y: 16)
            }
            // Two stacked fills so state colour crossfades instead of interpolating gradients.
            DropShape().fill(Theme.Gradient.body(for: .idle)).opacity(state.usesCanopy ? 1 : 0)
            DropShape().fill(Theme.Gradient.body(for: state)).opacity(state.usesCanopy ? 0 : 1)
            if state == .thinking {
                ShimmerBand(time: time).frame(width: 28, height: 28).clipped().mask(DropShape())
            }
            Ellipse().fill(.white.opacity(0.35)).frame(width: 9, height: 6)
                .rotationEffect(.degrees(-45)).position(x: 12.5, y: 12.5)
            if Theme.Accessibility.increaseContrast {
                DropShape().stroke(Theme.Palette.ink.opacity(0.6), lineWidth: 2.6)
            }
            DropShape().stroke(.white.opacity(0.95), lineWidth: 1.6)
            BuddyGlyph(state: state)
        }
        .frame(width: 28, height: 28)
        .compositingGroup()
        .shadow(color: glow.0, radius: glow.1, y: glow.2)
        .scaleEffect(1 + 0.035 * breath, anchor: UnitPoint(x: 16 / 28, y: 16 / 28))
        .offset(y: -1.5 * breath)
        .animation(.easeInOut(duration: Theme.Duration.fast), value: state)
        .accessibilityHidden(true)
    }
}

extension BuddyState {
    var usesCanopy: Bool { !(self == .waiting || self == .paused || self == .error) }
}

/// A light band sweeping across at 115 degrees every 1.1 s.
struct ShimmerBand: View {
    let time: Double
    var body: some View {
        let phase: Double = time.truncatingRemainder(dividingBy: 1.1) / 1.1
        let colors: [Color] = [Color.clear, Color.white.opacity(0.8), Theme.Palette.sky.opacity(0.5), Color.clear]
        let x: CGFloat = -24 + 48 * CGFloat(phase)
        return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
            .frame(width: 14, height: 48)
            .rotationEffect(.degrees(25))
            .offset(x: x)
            .frame(width: 28, height: 28)
    }
}

/// Capsule under the buddy: state dot, word, stop button.
public struct LabelPill: View {
    public let state: BuddyState
    public let text: String
    public var time: Double = 0
    public var onStop: () -> Void

    public init(state: BuddyState, text: String, time: Double = 0, onStop: @escaping () -> Void) {
        self.state = state
        self.text = text
        self.time = time
        self.onStop = onStop
    }

    public var body: some View {
        HStack(spacing: 7) {
            Circle().fill(state.dot).frame(width: 6, height: 6)
                .opacity(state == .listening ? 0.55 + 0.45 * cos(2 * .pi * time / 1.2) : 1)
            labelText
            Button(action: onStop) {
                ZStack {
                    Circle().fill(Theme.Palette.ink.opacity(0.10))
                    RoundedRectangle(cornerRadius: 1.5).fill(Theme.Palette.ink).frame(width: 7, height: 7)
                }
                .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop task")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 26)
        .floatingSurface(Capsule(), material: .ultraThinMaterial)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Colleo, \(text)")
    }

    @ViewBuilder var labelText: some View {
        let t = Text(text).font(Theme.Typography.label).foregroundStyle(Theme.Palette.ink)
        if state == .thinking && !Theme.Motion.reduce {
            let phase = time.truncatingRemainder(dividingBy: 1.1) / 1.1
            t.overlay(
                LinearGradient(stops: [.init(color: .clear, location: max(0, phase - 0.25)),
                                       .init(color: Theme.Palette.sky, location: phase),
                                       .init(color: .clear, location: min(1, phase + 0.25))],
                               startPoint: .leading, endPoint: .trailing)
                    .mask(t)
            )
        } else {
            t.contentTransition(.interpolate)
        }
    }
}

/// Unified Figma Spotlight confirmation bar: pill (`512`) + Cancel (`×`) + Confirm (`✓`).
/// Esc cancels. Return answers with the highlighted choice, but only once the
/// prompt has the keyboard (PromptKeyboard), never in its first 0.5 s and
/// never from input Colleo posted itself.
public struct ConfirmPill: View {
    public let summary: String
    public let remaining: Double
    public let total: Double
    public var hovering = false
    public var mode: SpotlightMode = .cursor
    public var micLevel: Double = 0
    public var time: Double = 0
    public var cancelFlashing: Bool = false
    public var confirmFlashing: Bool = false
    /// What Return does now: 1 confirm, 0 cancel.
    public var highlighted: Int?
    public var onToggleMode: (() -> Void)? = nil
    public var onApprove: (BuddyModel.ConfirmSource) -> Void
    public var onCancel: () -> Void

    public init(summary: String, remaining: Double, total: Double, hovering: Bool = false,
                mode: SpotlightMode = .cursor, micLevel: Double = 0, time: Double = 0,
                cancelFlashing: Bool = false, confirmFlashing: Bool = false, highlighted: Int? = nil,
                onToggleMode: (() -> Void)? = nil,
                onApprove: @escaping (BuddyModel.ConfirmSource) -> Void, onCancel: @escaping () -> Void)
    {
        self.summary = summary
        self.remaining = remaining
        self.total = total
        self.hovering = hovering
        self.mode = mode
        self.micLevel = micLevel
        self.time = time
        self.cancelFlashing = cancelFlashing
        self.confirmFlashing = confirmFlashing
        self.highlighted = highlighted
        self.onToggleMode = onToggleMode
        self.onApprove = onApprove
        self.onCancel = onCancel
    }

    public var body: some View {
        let secs = Int(remaining.rounded(.up))
        let frac = total > 0 ? remaining / total : 0
        HStack(spacing: SpotlightMetrics.gap) {
            SpotlightPillShell(width: SpotlightMetrics.pillWidth(for: .confirm), mode: mode,
                               shimmering: false, micLevel: micLevel, time: time, onToggleMode: onToggleMode) {
                if mode == .voice {
                    SpotlightWaveform(level: micLevel, time: time, active: true)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    Text(summary)
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(Theme.Palette.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .contentTransition(.opacity)
                        .help(summary)
                }
            }
            SpotlightCircleButton(label: "Cancel", staggerIndex: 0, isFlashing: cancelFlashing || highlighted == 0, action: onCancel) {
                SpotlightCancelIcon()
                    .stroke(Theme.Palette.ink, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            .keyboardShortcut(.cancelAction)
            SpotlightCircleButton(progress: frac, progressColor: hovering ? Theme.Palette.hold : Theme.Palette.ink,
                                  label: "Confirm", staggerIndex: 1, isFlashing: confirmFlashing || highlighted == 1) { onApprove(Self.buttonSource()) } icon: {
                SpotlightConfirmIcon()
                    .stroke(Theme.Palette.ink, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: SpotlightMetrics.totalWidth, height: SpotlightMetrics.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Colleo asks to \(summary.lowercased()). \(secs) seconds left to allow it")
        .accessibilityAction(named: "Cancel", onCancel)
        .accessibilityAction(named: "Do it now") { onApprove(.accessibility) }
    }

    /// A click, or a key on the focused button (full keyboard access).
    static func buttonSource() -> BuddyModel.ConfirmSource {
        switch (NSApp as NSApplication?)?.currentEvent?.type {
        case .keyDown?, .keyUp?: return .key
        default: return .click
        }
    }
}

/// The Spotlight choice menu: the whole question in the bar, and under it one
/// large row for each option, a numbered glass circle with its full label.
public struct DecisionPill: View {
    public let prompt: String
    public let options: [BuddyModel.DecisionOption]
    public let remaining: Double
    public let total: Double
    public var hovering = false
    public var mode: SpotlightMode = .cursor
    public var micLevel: Double = 0
    public var time: Double = 0
    public var flashingOption: Int? = nil
    /// What Return would choose now.
    public var highlighted: Int?
    public var onToggleMode: (() -> Void)? = nil
    public var onChoose: (Int, BuddyModel.ConfirmSource) -> Void
    public var onCancel: () -> Void

    public init(prompt: String, options: [BuddyModel.DecisionOption], remaining: Double, total: Double,
                hovering: Bool = false, mode: SpotlightMode = .cursor, micLevel: Double = 0, time: Double = 0,
                flashingOption: Int? = nil, highlighted: Int? = nil,
                onToggleMode: (() -> Void)? = nil,
                onChoose: @escaping (Int, BuddyModel.ConfirmSource) -> Void, onCancel: @escaping () -> Void)
    {
        self.prompt = prompt
        self.options = Array(options.prefix(4))
        self.remaining = remaining
        self.total = total
        self.hovering = hovering
        self.mode = mode
        self.micLevel = micLevel
        self.time = time
        self.flashingOption = flashingOption
        self.highlighted = highlighted
        self.onToggleMode = onToggleMode
        self.onChoose = onChoose
        self.onCancel = onCancel
    }

    public var body: some View {
        let frac = total > 0 ? remaining / total : 0
        VStack(spacing: SpotlightMetrics.gap) {
            SpotlightPillShell(width: SpotlightMetrics.totalWidth, mode: mode, shimmering: false, micLevel: micLevel,
                               time: time, onToggleMode: onToggleMode) {
                HStack(spacing: 12) {
                    Text(prompt)
                        .font(.system(size: prompt.count > 62 ? 13.5 : 16, weight: .regular))
                        .foregroundStyle(Theme.Palette.ink)
                        .lineLimit(prompt.count > 62 ? 3 : 1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(prompt)
                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Theme.Palette.ink2)
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help("Close without choosing (Esc)")
                    .accessibilityLabel("Cancel choice")
                }
            }
            ForEach(Array(options.enumerated()), id: \.element.id) { index, opt in
                DecisionRow(option: opt, index: index, chosen: flashingOption == opt.id, highlighted: highlighted == opt.id,
                            progress: frac) { onChoose(opt.id, ConfirmPill.buttonSource()) }
            }
        }
        .frame(width: SpotlightMetrics.totalWidth, height: SpotlightMetrics.menuHeight(options: options.count), alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Colleo decision: \(prompt)")
        .accessibilityAction(named: "Cancel", onCancel)
    }
}

/// One option: the whole row is the button.
struct DecisionRow: View {
    let option: BuddyModel.DecisionOption
    let index: Int
    let chosen: Bool
    let highlighted: Bool
    let progress: Double
    let action: () -> Void
    @ViewState private var hovered = false
    @ViewState private var appeared = false

    var body: some View {
        let on = hovered || highlighted || chosen
        let d = SpotlightMetrics.circleDiameter
        Button(action: action) {
            HStack(spacing: SpotlightMetrics.gap) {
                ZStack {
                    if on { Circle().fill(Theme.Palette.ink) }
                    SpotlightDigitIcon(digit: option.id)
                        .stroke(on ? Theme.Palette.surface : Theme.Palette.ink,
                                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .frame(width: 20, height: 20)
                    if on {
                        Circle().trim(from: 0, to: max(0, min(1, progress)))
                            .stroke(Theme.Palette.surface.opacity(0.55), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .padding(3)
                    }
                }
                .frame(width: d, height: d)
                .spotlightGlass(Circle(), emphasized: on, hovered: on)
                HStack(spacing: 10) {
                    Text(option.label)
                        .font(.system(size: 16, weight: on ? .medium : .regular))
                        .foregroundStyle(Theme.Palette.ink)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    if highlighted {
                        Text("↩").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.Palette.ink2)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 22)
                .frame(maxWidth: .infinity)
                .frame(height: SpotlightMetrics.height)
                .background(Capsule(style: .continuous).fill(Theme.Palette.ink.opacity(on ? 0.07 : 0)))
                .spotlightGlass(Capsule(style: .continuous), emphasized: on, hovered: on)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .scaleEffect(chosen && !Theme.Motion.reduce ? 0.975 : 1)
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared || Theme.Motion.reduce ? 0 : -10)
        .animation(SpotlightMotion.tactile, value: on)
        .animation(SpotlightMotion.tactile, value: chosen)
        .onHover { hovered = $0 }
        .onAppear { withAnimation(SpotlightMotion.buttonPop(index: index)) { appeared = true } }
        .accessibilityLabel("Option \(option.id): \(option.label)")
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}

struct PillTextButton: ButtonStyle {
    let color: Color
    let filled: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Typography.label)
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background(Capsule().fill(filled ? Theme.Palette.ink.opacity(configuration.isPressed ? 0.14 : 0.07) : .clear))
            .contentShape(Capsule())
    }
}

/// Rounded bubble with a tail toward the buddy.
public struct BubbleShape: Shape {
    public var tailOnLeft: Bool
    public func path(in r: CGRect) -> Path {
        let tail: CGFloat = 8
        let rect = CGRect(x: tailOnLeft ? r.minX + tail : r.minX, y: r.minY, width: r.width - tail, height: r.height)
        var p = Path(roundedRect: rect, cornerRadius: min(Theme.Radius.bubble, rect.height / 2), style: .continuous)
        let cy = r.midY
        if tailOnLeft {
            p.move(to: CGPoint(x: rect.minX + 1, y: cy - 5))
            p.addQuadCurve(to: CGPoint(x: r.minX, y: cy), control: CGPoint(x: rect.minX - 2, y: cy - 1))
            p.addQuadCurve(to: CGPoint(x: rect.minX + 1, y: cy + 5), control: CGPoint(x: rect.minX - 2, y: cy + 1))
        } else {
            p.move(to: CGPoint(x: rect.maxX - 1, y: cy - 5))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: cy), control: CGPoint(x: rect.maxX + 2, y: cy - 1))
            p.addQuadCurve(to: CGPoint(x: rect.maxX - 1, y: cy + 5), control: CGPoint(x: rect.maxX + 2, y: cy + 1))
        }
        return p
    }
}

public struct SpeechBubble: View {
    public let bubble: BuddyModel.Bubble
    public let time: Double
    public let tailOnLeft: Bool

    public var body: some View {
        let shown = String(bubble.text.prefix(bubble.visible(at: time)))
        HStack(spacing: 1) {
            Text(shown)
                .font(Theme.Typography.bubble)
                .foregroundStyle(bubble.style == .transcript ? Theme.Palette.ink2 : Theme.Palette.ink)
            if bubble.style == .transcript {
                Rectangle().fill(Theme.Palette.canopy).frame(width: 1.5, height: 15)
                    .opacity(time.truncatingRemainder(dividingBy: 1) < 0.5 ? 1 : 0)
            }
        }
        .lineLimit(4)
        .frame(maxWidth: 240 - 24, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 9)
        .padding(.leading, 12 + (tailOnLeft ? 8 : 0))
        .padding(.trailing, 12 + (tailOnLeft ? 0 : 8))
        .floatingSurface(BubbleShape(tailOnLeft: tailOnLeft), material: .regularMaterial)
        .opacity(bubble.opacity(at: time))
        .offset(y: -4 * (1 - bubble.opacity(at: time)))
        .accessibilityHidden(true)
    }
}
