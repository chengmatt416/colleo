import AppKit
import SwiftUI

/// Visual mode of the unified Figma Spotlight menu.
public enum SpotlightMode: String, CaseIterable, Sendable {
    /// Text / cursor input mode (leading pointer icon + text field / status).
    case cursor
    /// Voice input mode (leading microphone icon + live waveform).
    case voice
}

/// Layout state of the unified Figma Spotlight menu.
public enum SpotlightState: Equatable, Sendable {
    case orb
    case expanded
    case confirm
    case decision(optionCount: Int)
}

/// Visual status shown when the menu is compacted to the floating Orb.
public enum SpotlightOrbStatus: Equatable, Sendable {
    case idle
    case connecting
    case listening
    case thinking
    case working
    case waiting
    case paused
    case done
    case error

    public init(buddyState: BuddyState) {
        switch buddyState {
        case .idle: self = .idle
        case .listening: self = .listening
        case .thinking: self = .thinking
        case .working: self = .working
        case .waiting: self = .waiting
        case .paused: self = .paused
        case .done: self = .done
        case .error: self = .error
        }
    }

    public var label: String {
        switch self {
        case .idle: return "Ready"
        case .connecting: return "Connecting…"
        case .listening: return "Listening"
        case .thinking: return "Thinking…"
        case .working: return "Working"
        case .waiting: return "Waiting for you"
        case .paused: return "Paused"
        case .done: return "Done"
        case .error: return "Needs attention"
        }
    }

    public var accent: Color {
        switch self {
        case .waiting, .paused: return Theme.Palette.hold
        case .done: return Theme.Palette.landed
        case .error: return Theme.Palette.cutaway
        default: return Theme.Palette.ink
        }
    }

    public var isAnimated: Bool {
        switch self {
        case .connecting, .listening, .thinking, .working: return true
        default: return false
        }
    }
}

/// Exact geometry constants from the Figma redesign (`design/*.svg`).
public enum SpotlightMetrics {
    public static let totalWidth: CGFloat = 640
    public static let height: CGFloat = 57
    public static let orbDiameter: CGFloat = 54
    public static let circleDiameter: CGFloat = 54
    public static let gap: CGFloat = 10
    public static let iconBox: CGFloat = 24
    public static let leadingPadding: CGFloat = 18
    public static let trailingPadding: CGFloat = 20

    /// Transparent padding around the floating panel so ambient shadows and
    /// spring overshoot never clip at the window bounds.
    public static let shadowPadding = EdgeInsets(top: 28, leading: 44, bottom: 48, trailing: 44)

    public static func pillWidth(for state: SpotlightState) -> CGFloat {
        switch state {
        case .orb:
            return orbDiameter
        case .expanded:
            return totalWidth
        case .confirm:
            return totalWidth - (circleDiameter * 2) - (gap * 2)  // 512
        case .decision(let count):
            let clamped = min(4, max(2, count))
            return totalWidth - (circleDiameter * CGFloat(clamped)) - (gap * CGFloat(clamped))
        }
    }

    /// The choice menu: the question, then one row for each option.
    public static func menuHeight(options: Int) -> CGFloat {
        height + CGFloat(min(4, max(0, options))) * (height + gap)
    }

    public static var outlineWidth: CGFloat {
        Theme.Accessibility.increaseContrast ? 1.5 : 0.9
    }
}

/// Calibrated spring presets matching native macOS Spotlight on ProMotion displays.
public enum SpotlightMotion {
    /// Summon / reveal spring: crisp, responsive, micro-settle.
    public static var summon: Animation {
        Theme.Motion.reduce ? .easeOut(duration: 0.14) : .spring(response: 0.30, dampingFraction: 0.78)
    }
    /// Dismiss animation: quick and unobtrusive.
    public static var dismiss: Animation {
        Theme.Motion.reduce ? .easeIn(duration: 0.10) : .easeIn(duration: 0.14)
    }
    /// Pill width morphing across expanded / confirm / decision.
    public static var morph: Animation {
        Theme.Motion.reduce ? .easeInOut(duration: 0.16) : .spring(response: 0.36, dampingFraction: 0.78)
    }
    /// Detaching circular action button cascade.
    public static func buttonPop(index: Int) -> Animation {
        guard !Theme.Motion.reduce else { return .easeOut(duration: 0.14) }
        return .spring(response: 0.34, dampingFraction: 0.70).delay(Double(index) * 0.032)
    }
    /// Tactile button press/hover rebound.
    public static var tactile: Animation {
        Theme.Motion.reduce ? .easeOut(duration: 0.10) : .spring(response: 0.22, dampingFraction: 0.66)
    }
    /// Icon & text crossfade transition.
    public static var content: Animation {
        Theme.Motion.reduce ? .easeOut(duration: 0.12) : .spring(response: 0.26, dampingFraction: 0.84)
    }
}

// MARK: - Native macOS Behind-Window Glass Backdrop

/// Real AppKit `NSVisualEffectView` for genuine native Spotlight blur/vibrancy.
public struct NativeGlassBackdrop: NSViewRepresentable {
    public var material: NSVisualEffectView.Material
    public var blendingMode: NSVisualEffectView.BlendingMode

    public init(material: NSVisualEffectView.Material = .hudWindow,
                blendingMode: NSVisualEffectView.BlendingMode = .behindWindow)
    {
        self.material = material
        self.blendingMode = blendingMode
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = true
        return view
    }

    public func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = true
    }
}

/// Multi-layered native Spotlight glass surface:
/// behind-window vibrancy + adaptive tint + inner top sheen + specular gradient rim
/// + optional monochrome edge shimmer + 3-layer ambient/focus/contact drop shadow.
public struct SpotlightGlassSurface<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let shape: S
    var emphasized: Bool
    var shimmering: Bool
    var time: Double
    var hovered: Bool

    public func body(content: Content) -> some View {
        let isDark = scheme == .dark
        let solid = Theme.Accessibility.reduceTransparency || Theme.Accessibility.increaseContrast
            || ProcessInfo.processInfo.environment["COLLEO_SOLID"] == "1"
        let highContrast = Theme.Accessibility.increaseContrast

        let tintColor = isDark
            ? Color(nsColor: NSColor(hex: 0x1A1D24)).opacity(hovered ? 0.62 : 0.54)
            : Color.white.opacity(hovered ? 0.72 : 0.60)

        let topSheen = LinearGradient(
            stops: [
                .init(color: Color.white.opacity(isDark ? 0.14 : 0.55), location: 0.0),
                .init(color: Color.white.opacity(isDark ? 0.03 : 0.12), location: 0.42),
                .init(color: .clear, location: 0.78),
            ],
            startPoint: .top,
            endPoint: .bottom
        )

        let rimGradient = LinearGradient(
            stops: [
                .init(color: Color.white.opacity(isDark ? (highContrast ? 0.65 : 0.36) : 0.90), location: 0.0),
                .init(color: Theme.Palette.ink.opacity(highContrast ? 0.55 : (isDark ? 0.16 : 0.16)), location: 0.48),
                .init(color: Theme.Palette.ink.opacity(highContrast ? 0.65 : (isDark ? 0.12 : 0.24)), location: 1.0),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        content
            .background {
                ZStack {
                    if solid {
                        shape.fill(Theme.Palette.surface)
                    } else {
                        NativeGlassBackdrop(material: isDark ? .hudWindow : .popover, blendingMode: .behindWindow)
                            .clipShape(shape)
                        shape.fill(tintColor)
                    }
                    // Subtle overhead glass refraction wash
                    shape.fill(topSheen)
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                ZStack {
                    // Crisp inner highlight bevel
                    shape.inset(by: 0.75)
                        .stroke(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(isDark ? 0.14 : 0.65),
                                    Color.clear,
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                    // Specular outer glass rim
                    shape.stroke(rimGradient, lineWidth: emphasized ? 1.15 : SpotlightMetrics.outlineWidth)
                    // Understated luminous sweep while actively listening / thinking
                    if shimmering && !Theme.Motion.reduce {
                        let angle = Angle.radians(time * 2.2)
                        shape.stroke(
                            AngularGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .clear, location: 0.68),
                                    .init(color: Color.white.opacity(isDark ? 0.42 : 0.85), location: 0.84),
                                    .init(color: Theme.Palette.ink.opacity(isDark ? 0.25 : 0.18), location: 0.90),
                                    .init(color: .clear, location: 1.0),
                                ],
                                center: .center,
                                angle: angle
                            ),
                            lineWidth: 1.4
                        )
                        .blur(radius: 0.4)
                    }
                }
                .allowsHitTesting(false)
            }
            // Native macOS Spotlight 3-layer elevation stack
            .shadow(color: .black.opacity(isDark ? 0.44 : 0.16), radius: hovered ? 28 : 22, y: hovered ? 14 : 11)
            .shadow(color: .black.opacity(isDark ? 0.28 : 0.09), radius: 8, y: 4)
            .shadow(color: .black.opacity(isDark ? 0.22 : 0.07), radius: 1.2, y: 0.5)
    }
}

public extension View {
    func spotlightGlass<S: InsettableShape>(_ shape: S, emphasized: Bool = false, shimmering: Bool = false,
                                            time: Double = 0, hovered: Bool = false) -> some View
    {
        modifier(SpotlightGlassSurface(shape: shape, emphasized: emphasized, shimmering: shimmering,
                                       time: time, hovered: hovered))
    }
}

// MARK: - Exact Vector Icons (from design/*.svg)

public struct SpotlightCursorIcon: Shape {
    public init() {}
    public func path(in rect: CGRect) -> Path {
        let s = min(rect.width / 19, rect.height / 21)
        let ox = rect.midX - 6.1 * s
        let oy = rect.midY - 9.4 * s
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + (x - 24.5) * s, y: oy + (y - 19.0) * s)
        }
        var p = Path()
        p.move(to: pt(24.5, 19.0))
        p.addLine(to: pt(24.5, 35.5))
        p.addLine(to: pt(28.6, 31.8))
        p.addLine(to: pt(31.4, 37.8))
        p.addLine(to: pt(34.0, 36.6))
        p.addLine(to: pt(31.3, 30.7))
        p.addLine(to: pt(36.7, 30.3))
        p.closeSubpath()
        return p
    }
}

public struct SpotlightMicIcon: Shape {
    public init() {}
    public func path(in rect: CGRect) -> Path {
        let s = min(rect.width / 19, rect.height / 21)
        let ox = rect.midX - 6.6 * s
        let oy = rect.midY - 9.0 * s
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + (x - 23.9) * s, y: oy + (y - 19.5) * s)
        }
        var p = Path()
        let capsule = CGRect(x: pt(26.9, 19.5).x, y: pt(26.9, 19.5).y, width: 7.2 * s, height: 11.6 * s)
        p.addRoundedRect(in: capsule, cornerSize: CGSize(width: 3.6 * s, height: 3.6 * s))
        p.move(to: pt(23.9, 27.3))
        p.addCurve(to: pt(30.5, 34.1), control1: pt(23.9, 31.5), control2: pt(26.9, 34.1))
        p.addCurve(to: pt(37.1, 27.3), control1: pt(34.1, 34.1), control2: pt(37.1, 31.5))
        p.move(to: pt(30.5, 34.1))
        p.addLine(to: pt(30.5, 37.5))
        p.move(to: pt(26.9, 37.5))
        p.addLine(to: pt(34.1, 37.5))
        return p
    }
}

public struct SpotlightCancelIcon: Shape {
    public init() {}
    public func path(in rect: CGRect) -> Path {
        let half = min(rect.width, rect.height) * 0.44
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var p = Path()
        p.move(to: CGPoint(x: c.x - half, y: c.y - half))
        p.addLine(to: CGPoint(x: c.x + half, y: c.y + half))
        p.move(to: CGPoint(x: c.x + half, y: c.y - half))
        p.addLine(to: CGPoint(x: c.x - half, y: c.y + half))
        return p
    }
}

public struct SpotlightConfirmIcon: Shape {
    public init() {}
    public func path(in rect: CGRect) -> Path {
        let s = min(rect.width / 16.8, rect.height / 12.2)
        let ox = rect.midX - 8.4 * s
        let oy = rect.midY - 6.1 * s
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + (x - 611.8) * s, y: oy + (y - 24.0) * s)
        }
        var p = Path()
        p.move(to: pt(611.8, 30.6))
        p.addLine(to: pt(617.3, 36.2))
        p.addLine(to: pt(628.6, 24.0))
        return p
    }
}

public struct SpotlightDigitIcon: Shape {
    public let digit: Int
    public init(digit: Int) { self.digit = digit }

    public func path(in rect: CGRect) -> Path {
        let s = min(rect.width / 14, rect.height / 18)
        let cx = rect.midX
        let cy = rect.midY
        var p = Path()
        switch digit {
        case 1:
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: cx + (x - 428.4) * s, y: cy + (y - 30.0) * s)
            }
            p.move(to: pt(425.0, 24.7))
            p.addLine(to: pt(428.6, 21.5))
            p.addLine(to: pt(428.6, 38.5))
            p.move(to: pt(424.4, 38.5))
            p.addLine(to: pt(432.4, 38.5))
        case 2:
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: cx + (x - 492.1) * s, y: cy + (y - 30.0) * s)
            }
            p.move(to: pt(487.2, 25.1))
            p.addCurve(to: pt(492.0, 21.5), control1: pt(487.2, 22.6), control2: pt(489.4, 21.5))
            p.addCurve(to: pt(496.9, 25.7), control1: pt(494.8, 21.5), control2: pt(496.9, 23.2))
            p.addCurve(to: pt(487.2, 38.5), control1: pt(496.9, 28.4), control2: pt(494.5, 30.6))
            p.addLine(to: pt(497.0, 38.5))
        case 3:
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: cx + (x - 556.1) * s, y: cy + (y - 30.0) * s)
            }
            p.move(to: pt(551.4, 24.6))
            p.addCurve(to: pt(556.1, 21.5), control1: pt(551.8, 22.5), control2: pt(553.7, 21.5))
            p.addCurve(to: pt(560.7, 25.5), control1: pt(558.8, 21.5), control2: pt(560.7, 23.1))
            p.addCurve(to: pt(555.2, 29.7), control1: pt(560.7, 27.9), control2: pt(558.9, 29.7))
            p.addCurve(to: pt(561.1, 34.3), control1: pt(559.1, 29.7), control2: pt(561.1, 31.6))
            p.addCurve(to: pt(556.0, 38.5), control1: pt(561.1, 37.0), control2: pt(558.9, 38.5))
            p.addCurve(to: pt(551.1, 35.2), control1: pt(553.3, 38.5), control2: pt(551.4, 37.2))
        default:
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: cx + (x - 620.1) * s, y: cy + (y - 30.0) * s)
            }
            p.move(to: pt(622.6, 38.5))
            p.addLine(to: pt(622.6, 21.5))
            p.addLine(to: pt(614.8, 33.0))
            p.addLine(to: pt(625.4, 33.0))
        }
        return p
    }
}

// MARK: - Fluid Multi-Harmonic Voice Waveform

public struct SpotlightWaveform: View {
    public var level: Double
    public var time: Double
    public var active: Bool

    public init(level: Double, time: Double = 0, active: Bool = true) {
        self.level = level
        self.time = time
        self.active = active
    }

    /// Reference bar envelope matching `voice-expanded-outline.svg`.
    static let envelope: [Double] = [
        0.14, 0.19, 0.20, 0.28, 0.34, 0.30, 0.42, 0.39, 0.31, 0.43,
        0.43, 0.41, 0.70, 0.65, 0.56, 0.76, 0.53, 0.41, 0.50, 0.39,
        0.43, 0.67, 0.54, 0.56, 0.69, 0.44, 0.45, 0.58, 0.47, 0.65,
        0.92, 0.67, 0.89, 1.00, 0.60, 0.69, 0.63, 0.39, 0.50, 0.55,
        0.44, 0.66, 0.63, 0.42, 0.53, 0.45, 0.37, 0.60, 0.63, 0.57,
        0.48, 0.68, 0.44, 0.52, 0.40, 0.36, 0.28, 0.32, 0.26, 0.22,
        0.19, 0.17, 0.16, 0.15, 0.14, 0.14,
    ]

    public var body: some View {
        Canvas { ctx, size in
            let barW: CGFloat = 2.6
            let step: CGFloat = 8.0
            let count = max(12, Int((size.width + step - barW) / step))
            let totalW = CGFloat(count - 1) * step + barW
            let startX = max(0, (size.width - totalW) * 0.5)
            let midY = size.height * 0.5
            let maxH: CGFloat = 30.0
            let minH: CGFloat = 3.8
            let energy = active ? max(0.74, min(1.0, 0.74 + level * 0.55)) : 0.30
            let animate = active && !Theme.Motion.reduce

            for i in 0..<count {
                let frac = count > 1 ? Double(i) / Double(count - 1) : 0.5
                let envIdx = min(Self.envelope.count - 1, Int(frac * Double(Self.envelope.count - 1)))
                let base = Self.envelope[envIdx]
                // Smooth symmetric edge fade + organic 3-harmonic wave
                let dist = abs(frac - 0.5) * 2.0
                let taper = 1.0 - 0.18 * pow(dist, 2.2)
                let wave: Double = animate
                    ? 0.76 + 0.22 * sin(time * 7.2 + Double(i) * 0.52)
                        + 0.12 * cos(time * 3.8 - Double(i) * 0.31)
                        + 0.08 * sin(time * 11.4 + Double(i) * 0.85)
                    : 1.0
                let h = max(minH, min(maxH, CGFloat(base * energy * wave * taper) * maxH))
                let x = startX + CGFloat(i) * step
                let rect = CGRect(x: x, y: midY - h * 0.5, width: barW, height: h)
                let alpha = active ? (0.62 + 0.38 * Double(h / maxH)) : 0.38
                ctx.fill(Path(roundedRect: rect, cornerRadius: barW * 0.5),
                         with: .color(Theme.Palette.ink.opacity(alpha)))
            }
        }
        .frame(height: 32)
        .accessibilityHidden(true)
    }
}

// MARK: - Tactile Circular Glass Button

private struct SpotlightPressStyle: ButtonStyle {
    @Binding var pressed: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, value in
                pressed = value
            }
    }
}

public struct SpotlightCircleButton<Icon: View>: View {
    public var progress: Double? = nil
    public var progressColor: Color = Theme.Palette.ink
    public var label: String
    public var staggerIndex: Int = 0
    public var isFlashing: Bool = false
    public var action: () -> Void
    @ViewBuilder public var icon: () -> Icon
    @ViewState private var hovered = false
    @ViewState private var pressed = false
    @ViewState private var appeared = false

    public init(progress: Double? = nil, progressColor: Color = Theme.Palette.ink, label: String,
                staggerIndex: Int = 0, isFlashing: Bool = false,
                action: @escaping () -> Void, @ViewBuilder icon: @escaping () -> Icon)
    {
        self.progress = progress
        self.progressColor = progressColor
        self.label = label
        self.staggerIndex = staggerIndex
        self.isFlashing = isFlashing
        self.action = action
        self.icon = icon
    }

    public var body: some View {
        let activePress = pressed || isFlashing
        let scale: CGFloat = !appeared ? (Theme.Motion.reduce ? 1.0 : 0.62)
            : (activePress ? 0.90 : (hovered ? 1.06 : 1.0))
        let offsetX: CGFloat = !appeared && !Theme.Motion.reduce ? -12 : 0
        let blurRadius: CGFloat = !appeared && !Theme.Motion.reduce ? 4 : 0

        Button(action: action) {
            ZStack {
                if hovered || isFlashing {
                    Circle().fill(Theme.Palette.ink.opacity(isFlashing ? 0.16 : 0.06))
                        .transition(.opacity)
                }
                if let p = progress {
                    Circle()
                        .trim(from: 0, to: max(0, min(1, p)))
                        .stroke(progressColor.opacity(0.72), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.08), value: p)
                }
                icon()
                    .frame(width: 20, height: 20)
                    .scaleEffect(activePress ? 0.90 : 1.0)
            }
            .frame(width: SpotlightMetrics.circleDiameter, height: SpotlightMetrics.circleDiameter)
            .spotlightGlass(Circle(), emphasized: hovered || isFlashing || progress != nil, hovered: hovered || isFlashing)
            .contentShape(Circle())
        }
        .buttonStyle(SpotlightPressStyle(pressed: $pressed))
        .scaleEffect(scale)
        .offset(x: offsetX)
        .opacity(appeared ? 1.0 : 0.0)
        .blur(radius: blurRadius)
        .animation(SpotlightMotion.tactile, value: hovered)
        .animation(SpotlightMotion.tactile, value: activePress)
        .onHover { hovered = $0 }
        .onAppear {
            withAnimation(SpotlightMotion.buttonPop(index: staggerIndex)) {
                appeared = true
            }
        }
        .accessibilityLabel(label)
    }
}

// MARK: - Compact Status Orb (When Not In Input)

/// Floating 54×54 native glass orb showing Colleo's live status when not in input.
/// Clicking expands into the full 640×57 Spotlight bar without locking focus.
public struct SpotlightOrbView: View {
    public var status: SpotlightOrbStatus
    public var detail: String? = nil
    public var micLevel: Double = 0
    public var time: Double = 0
    public var onTap: () -> Void
    @ViewState private var hovered = false
    @ViewState private var pressed = false

    public init(status: SpotlightOrbStatus, detail: String? = nil, micLevel: Double = 0, time: Double = 0,
                onTap: @escaping () -> Void)
    {
        self.status = status
        self.detail = detail
        self.micLevel = micLevel
        self.time = time
        self.onTap = onTap
    }

    public var body: some View {
        let isBusy = status == .connecting || status == .thinking || status == .working
        let scale: CGFloat = pressed ? 0.91 : (hovered ? 1.08 : 1.0)
        let tip = detail.map { "Colleo · \($0)" } ?? "Colleo · \(status.label)"

        Button(action: onTap) {
            ZStack {
                // Voice-reactive breathing halo when listening
                if status == .listening && !Theme.Motion.reduce {
                    let pulse = max(0, min(1, micLevel))
                    Circle()
                        .stroke(Theme.Palette.ink.opacity(0.20 + pulse * 0.28), lineWidth: 1.5)
                        .frame(width: 34, height: 34)
                        .scaleEffect(0.88 + pulse * 0.42 + 0.06 * sin(time * 5.0))
                }

                // Rotating subtle glass arc while connecting, thinking, or working
                if isBusy && !Theme.Motion.reduce {
                    Circle()
                        .trim(from: 0.0, to: status == .thinking ? 0.34 : 0.26)
                        .stroke(
                            Theme.Palette.ink.opacity(status == .thinking ? 0.65 : 0.48),
                            style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                        )
                        .rotationEffect(.radians(time * (status == .thinking ? 3.8 : 2.6)))
                } else if status == .waiting || status == .paused || status == .done || status == .error {
                    Circle()
                        .stroke(status.accent.opacity(0.68), lineWidth: 1.8)
                }

                orbIcon
                    .frame(width: 22, height: 22)
            }
            .frame(width: SpotlightMetrics.orbDiameter, height: SpotlightMetrics.orbDiameter)
            .spotlightGlass(Circle(), emphasized: hovered || isBusy || status == .listening,
                            shimmering: status == .thinking || status == .listening,
                            time: time, hovered: hovered)
            .contentShape(Circle())
        }
        .buttonStyle(SpotlightPressStyle(pressed: $pressed))
        .scaleEffect(scale)
        .animation(SpotlightMotion.tactile, value: hovered)
        .animation(SpotlightMotion.tactile, value: pressed)
        .animation(SpotlightMotion.content, value: status)
        .onHover { hovered = $0 }
        .help(tip)
        .accessibilityLabel(tip)
        .accessibilityHint("Click to open Colleo")
    }

    @ViewBuilder
    private var orbIcon: some View {
        switch status {
        case .listening:
            SpotlightMicIcon()
                .stroke(Theme.Palette.ink, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                .transition(.scale(scale: 0.65).combined(with: .opacity))
        case .done:
            SpotlightConfirmIcon()
                .stroke(Theme.Palette.landed, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                .frame(width: 17, height: 13)
                .transition(.scale(scale: 0.65).combined(with: .opacity))
        case .error:
            Text("!")
                .font(.system(size: 18, weight: .semibold, design: .rounded))
                .foregroundStyle(Theme.Palette.cutaway)
                .transition(.scale(scale: 0.65).combined(with: .opacity))
        case .paused, .waiting:
            HStack(spacing: 4) {
                Capsule().fill(status.accent).frame(width: 2.8, height: 13)
                Capsule().fill(status.accent).frame(width: 2.8, height: 13)
            }
            .transition(.scale(scale: 0.65).combined(with: .opacity))
        case .thinking:
            let pulse = Theme.Motion.reduce ? 1.0 : 0.72 + 0.28 * sin(time * 4.5)
            Circle()
                .fill(Theme.Palette.ink.opacity(pulse))
                .frame(width: 8, height: 8)
                .scaleEffect(Theme.Motion.reduce ? 1.0 : 0.90 + 0.22 * sin(time * 4.5))
                .transition(.scale(scale: 0.65).combined(with: .opacity))
        case .connecting, .working, .idle:
            SpotlightCursorIcon()
                .stroke(Theme.Palette.ink.opacity(status == .idle ? 0.85 : 1.0),
                        style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                .transition(.scale(scale: 0.65).combined(with: .opacity))
        }
    }
}

// MARK: - Morphing Glass Pill Shell

/// The pill half of the Figma Spotlight menu (`640`, `512`, or `384` pt wide, `57` pt tall).
public struct SpotlightPillShell<Content: View>: View {
    public var width: CGFloat
    public var mode: SpotlightMode
    public var shimmering: Bool
    public var micLevel: Double
    public var time: Double
    public var onToggleMode: (() -> Void)?
    @ViewBuilder public var content: () -> Content
    @ViewState private var iconHovered = false

    public init(width: CGFloat, mode: SpotlightMode = .cursor, shimmering: Bool = false,
                micLevel: Double = 0, time: Double = 0, onToggleMode: (() -> Void)? = nil,
                @ViewBuilder content: @escaping () -> Content)
    {
        self.width = width
        self.mode = mode
        self.shimmering = shimmering
        self.micLevel = micLevel
        self.time = time
        self.onToggleMode = onToggleMode
        self.content = content
    }

    public var body: some View {
        HStack(spacing: 12) {
            Group {
                if let onToggleMode {
                    Button(action: onToggleMode) { leadingIcon }
                        .buttonStyle(.plain)
                        .onHover { iconHovered = $0 }
                        .accessibilityLabel(mode == .voice ? "Switch to typing" : "Switch to voice")
                        .help(mode == .voice ? "Switch to typing" : "Switch to voice")
                } else {
                    leadingIcon
                }
            }
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, SpotlightMetrics.leadingPadding)
        .padding(.trailing, SpotlightMetrics.trailingPadding)
        .frame(width: width, height: SpotlightMetrics.height)
        .spotlightGlass(Capsule(style: .continuous), emphasized: shimmering, shimmering: shimmering, time: time)
        .animation(SpotlightMotion.morph, value: width)
    }

    private var leadingIcon: some View {
        ZStack {
            if mode == .voice && !Theme.Motion.reduce {
                let pulse = max(0.0, min(1.0, micLevel))
                Circle()
                    .fill(Theme.Palette.ink.opacity(0.08 + pulse * 0.10))
                    .frame(width: 28, height: 28)
                    .scaleEffect(0.88 + pulse * 0.36 + 0.06 * sin(time * 4.5))
            }
            if mode == .voice {
                SpotlightMicIcon()
                    .stroke(Theme.Palette.ink, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.65).combined(with: .opacity),
                        removal: .scale(scale: 0.65).combined(with: .opacity)
                    ))
            } else {
                SpotlightCursorIcon()
                    .stroke(Theme.Palette.ink, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.65).combined(with: .opacity),
                        removal: .scale(scale: 0.65).combined(with: .opacity)
                    ))
            }
        }
        .frame(width: SpotlightMetrics.iconBox, height: SpotlightMetrics.iconBox)
        .scaleEffect(iconHovered ? 1.12 : 1.0)
        .animation(SpotlightMotion.tactile, value: iconHovered)
        .animation(SpotlightMotion.content, value: mode)
        .contentShape(Rectangle())
    }
}

// MARK: - Unified Status Menu View (Used by Overlay)

public struct SpotlightStatusMenuView: View {
    public var mode: SpotlightMode
    public var text: String
    public var micLevel: Double
    public var time: Double
    public var waveformActive: Bool
    public var shimmering: Bool
    public var onToggleMode: (() -> Void)?
    public var onStop: (() -> Void)?

    public init(mode: SpotlightMode, text: String, micLevel: Double = 0, time: Double = 0,
                waveformActive: Bool = true, shimmering: Bool = false,
                onToggleMode: (() -> Void)? = nil, onStop: (() -> Void)? = nil)
    {
        self.mode = mode
        self.text = text
        self.micLevel = micLevel
        self.time = time
        self.waveformActive = waveformActive
        self.shimmering = shimmering
        self.onToggleMode = onToggleMode
        self.onStop = onStop
    }

    public var body: some View {
        SpotlightPillShell(width: SpotlightMetrics.totalWidth, mode: mode,
                           shimmering: shimmering || waveformActive, micLevel: micLevel, time: time,
                           onToggleMode: onToggleMode) {
            if mode == .voice {
                SpotlightWaveform(level: micLevel, time: time, active: waveformActive)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                Text(text)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(text.isEmpty ? Theme.Palette.ink3 : Theme.Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .contentTransition(.opacity)
                    .transition(.opacity)
            }
        }
        .animation(SpotlightMotion.content, value: text)
        .animation(SpotlightMotion.content, value: mode)
        .contentShape(Capsule(style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text.isEmpty ? "Colleo" : "Colleo, \(text)")
    }
}
