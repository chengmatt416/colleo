import AppKit
import SwiftUI

/// Live supervision model for one background surface PiP preview card (Section 6.1).
public struct PiPSurfaceSnapshot: Identifiable, Equatable, Sendable {
    public var id: String
    public var appName: String
    public var state: String  // FSM state label (e.g. RUNNING_BG, PLAN_EXECUTING, AWAITING_CONSENT)
    public var intentText: String
    public var ghostCursorNormalized: CGPoint?
    public var targetRectNormalized: CGRect?
    public var diffRectsNormalized: [CGRect]
    public var redactionRectsNormalized: [CGRect]
    public var pendingBanner: String?
    public var countdownRemainingMs: Int?
    public var isPaused: Bool

    public init(id: String, appName: String, state: String, intentText: String,
                ghostCursorNormalized: CGPoint? = nil, targetRectNormalized: CGRect? = nil,
                diffRectsNormalized: [CGRect] = [], redactionRectsNormalized: [CGRect] = [],
                pendingBanner: String? = nil, countdownRemainingMs: Int? = nil,
                isPaused: Bool = false)
    {
        self.id = id
        self.appName = appName
        self.state = state
        self.intentText = intentText
        self.ghostCursorNormalized = ghostCursorNormalized
        self.targetRectNormalized = targetRectNormalized
        self.diffRectsNormalized = diffRectsNormalized
        self.redactionRectsNormalized = redactionRectsNormalized
        self.pendingBanner = pendingBanner
        self.countdownRemainingMs = countdownRemainingMs
        self.isPaused = isPaused
    }
}

/// Compact native glass PiP preview card matching the unified Spotlight aesthetic.
public struct PiPSurfaceCardView: View {
    public let surface: PiPSurfaceSnapshot
    public var cardSize: CGSize = CGSize(width: 256, height: 148)
    /// The window's live picture; nil: a drawing for screenshots.
    public var feed: PiPFeed?
    public var expanded = false
    /// The user has the real window; the agent waits for Hand back.
    public var handsOn = false
    public var onExpand: () -> Void = {}
    public var onClose: (() -> Void)?
    public var onPauseToggle: () -> Void = {}
    public var onTakeOver: () -> Void = {}
    public var onNudge: (String) -> Void = { _ in }
    public var onApprove: () -> Void = {}
    public var onCancelBanner: () -> Void = {}
    @ViewState private var nudgeText: String = ""
    @ViewState private var showNudge: Bool = false
    @ViewState private var isCollapsed: Bool = false

    public init(surface: PiPSurfaceSnapshot, cardSize: CGSize = CGSize(width: 256, height: 148),
                feed: PiPFeed? = nil, expanded: Bool = false, handsOn: Bool = false,
                onPauseToggle: @escaping () -> Void = {}, onTakeOver: @escaping () -> Void = {},
                onNudge: @escaping (String) -> Void = { _ in },
                onExpand: @escaping () -> Void = {}, onClose: (() -> Void)? = nil,
                onApprove: @escaping () -> Void = {}, onCancelBanner: @escaping () -> Void = {})
    {
        self.surface = surface
        self.cardSize = cardSize
        self.feed = feed
        self.expanded = expanded
        self.handsOn = handsOn
        self.onExpand = onExpand
        self.onClose = onClose
        self.onPauseToggle = onPauseToggle
        self.onTakeOver = onTakeOver
        self.onNudge = onNudge
        self.onApprove = onApprove
        self.onCancelBanner = onCancelBanner
    }

    private var statusColor: Color {
        switch surface.state {
        case "AWAITING_CONSENT", "AWAITING_LOCKDOWN", "LOCKDOWN_COUNTDOWN", "PAUSED", "YOUR_TURN":
            return Theme.Palette.hold
        case "LOCKDOWN_ACTIVE":
            return Theme.Palette.cutaway
        case "COMPLETED":
            return Theme.Palette.landed
        default:
            return Theme.Palette.ink
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Minimal header
            HStack(spacing: 7) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6.5, height: 6.5)
                Text(surface.appName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.Palette.ink)
                    .lineLimit(1)
                Text(surface.state.replacingOccurrences(of: "_", with: " ").lowercased())
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.Palette.ink3)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button { showNudge.toggle() } label: {
                    Image(systemName: "bubble.left")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.Palette.ink2)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Nudge / Steer")
                .accessibilityLabel("Nudge surface")
                if !handsOn { Button(action: onPauseToggle) {
                    Image(systemName: surface.isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.Palette.ink)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help(surface.isPaused ? "Resume" : "Pause")
                .accessibilityLabel(surface.isPaused ? "Resume surface" : "Pause surface")
                }
                Button(action: onTakeOver) {
                    if feed == nil {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.Palette.ink)
                            .frame(width: 22, height: 22)
                    } else {
                        Text(handsOn ? "Hand back" : "Take over")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(handsOn ? Theme.Palette.surface : Theme.Palette.ink)
                            .fixedSize()
                            .padding(.horizontal, 9)
                            .frame(height: 22)
                            .background(Capsule().fill(Theme.Palette.ink.opacity(handsOn ? 1 : 0.08)))
                            .contentShape(Capsule())
                    }
                }
                .buttonStyle(.plain)
                .help(handsOn ? "Colleo goes on from here" : "Pause Colleo and use this window yourself")
                .accessibilityLabel(handsOn ? "Hand back to Colleo" : "Take over window")
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.Palette.ink2)
                            .frame(width: 20, height: 22)
                    }
                    .buttonStyle(.plain)
                    .help("Hide for this task")
                    .accessibilityLabel("Hide preview for this task")
                } else { Button {
                    withAnimation(SpotlightMotion.morph) { isCollapsed.toggle() }
                } label: {
                    Image(systemName: isCollapsed ? "chevron.down" : "chevron.up")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.Palette.ink2)
                        .frame(width: 20, height: 22)
                }
                .buttonStyle(.plain)
                .help(isCollapsed ? "Expand preview" : "Collapse preview")
                .accessibilityLabel(isCollapsed ? "Expand PiP preview" : "Collapse PiP preview")
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 32)

            if !isCollapsed || surface.pendingBanner != nil {
            // Live preview canvas with optimistic overlays & privacy redaction
            GeometryReader { geo in
                // The picture keeps the window's shape, so marks land on it.
                let fit = Self.fit(feed?.window?.size, in: geo.size)
                let w = fit.width
                let h = fit.height
                ZStack(alignment: .bottomLeading) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Theme.Palette.ink.opacity(0.05))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Theme.Palette.ink.opacity(0.08), lineWidth: 0.75)
                        )
                    if let feed {
                        PiPFeedView(feed: feed)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        if !feed.hasPicture { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
                    }

                    // Visual diff highlights
                    ForEach(Array(surface.diffRectsNormalized.enumerated()), id: \.offset) { _, r in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Theme.Palette.sky.opacity(0.18))
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.Palette.sky.opacity(0.70), lineWidth: 1.2))
                            .frame(width: max(8, r.width * w), height: max(8, r.height * h))
                            .position(x: r.midX * w, y: r.midY * h)
                    }

                    // Target bounding box
                    if let t = surface.targetRectNormalized {
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(Theme.Palette.ink.opacity(0.55), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                            .frame(width: max(12, t.width * w), height: max(12, t.height * h))
                            .position(x: t.midX * w, y: t.midY * h)
                    }

                    // Mandatory privacy redaction masks (SecureFieldMask & Tier 2)
                    ForEach(Array(surface.redactionRectsNormalized.enumerated()), id: \.offset) { _, r in
                        RoundedRectangle(cornerRadius: 5)
                            .fill(.ultraThinMaterial)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(Theme.Palette.ink.opacity(0.22))
                            )
                            .overlay(
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.white.opacity(0.85))
                            )
                            .frame(width: max(20, r.width * w), height: max(14, r.height * h))
                            .position(x: r.midX * w, y: r.midY * h)
                    }

                    // Optimistic ghost virtual cursor
                    if let c = surface.ghostCursorNormalized {
                        SpotlightCursorIcon()
                            .stroke(Theme.Palette.ink, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                            .frame(width: 16, height: 18)
                            .position(x: c.x * w, y: c.y * h)
                            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    }

                    // Intent pill
                    if !surface.intentText.isEmpty {
                        Text(surface.intentText)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.Palette.ink)
                            .lineLimit(1)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Theme.Palette.surface.opacity(0.82)))
                            .overlay(Capsule().stroke(Theme.Palette.ink.opacity(0.14), lineWidth: 0.7))
                            .padding(8)
                    }
                }
                .frame(width: w, height: h)
                .exactPlaces()
                .contentShape(Rectangle())
                .onTapGesture(perform: onExpand)
                .help(feed == nil ? "" : expanded ? "Click to shrink" : "Click to enlarge")
                .accessibilityElement(children: .contain)
                .accessibilityAction(named: expanded ? "Shrink" : "Enlarge", onExpand)
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 8)

            // Inline consent / lockdown countdown banner
            if let banner = surface.pendingBanner {
                HStack(spacing: 8) {
                    Text(banner)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.Palette.ink)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if let ms = surface.countdownRemainingMs {
                        Text("\(max(0, Int((Double(ms) / 1000.0).rounded(.up))))s")
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.Palette.hold)
                    }
                    Button("Cancel", action: onCancelBanner)
                        .font(.system(size: 11, weight: .medium))
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.Palette.ink2)
                    if surface.countdownRemainingMs == nil {
                        Button("Approve", action: onApprove)
                            .font(.system(size: 11, weight: .semibold))
                            .buttonStyle(.plain)
                            .foregroundStyle(Theme.Palette.ink)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(Theme.Palette.hold.opacity(0.14))
            }

            // Optional inline Nudge / Voice-Steer bar
            if showNudge {
                HStack(spacing: 6) {
                    TextField("Nudge this surface…", text: $nudgeText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .onSubmit {
                            let clean = nudgeText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !clean.isEmpty else { return }
                            onNudge(clean)
                            nudgeText = ""
                            showNudge = false
                        }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Theme.Palette.ink.opacity(0.05))
            }
            }
        }
        .frame(width: cardSize.width)
        .frame(minHeight: isCollapsed && surface.pendingBanner == nil ? 32 : cardSize.height)
        .clipShape(RoundedRectangle(cornerRadius: isCollapsed && surface.pendingBanner == nil ? 16 : 18, style: .continuous))
        .spotlightGlass(RoundedRectangle(cornerRadius: isCollapsed && surface.pendingBanner == nil ? 16 : 18, style: .continuous),
                        emphasized: surface.pendingBanner != nil,
                        shimmering: false)
    }
}

extension PiPSurfaceCardView {
    static func fit(_ size: CGSize?, in area: CGSize) -> CGSize {
        guard let size, size.width > 0, size.height > 0 else { return area }
        let k = min(area.width / size.width, area.height / size.height)
        return CGSize(width: size.width * k, height: size.height * k)
    }
}

/// Auto-collapsing stack/drawer rendered ONLY when at least one background surface is active.
public struct PiPSupervisionClusterView: View {
    public let surfaces: [PiPSurfaceSnapshot]
    public var cardSize: CGSize = CGSize(width: 256, height: 148)
    public var onPauseToggle: (String) -> Void = { _ in }
    public var onTakeOver: (String) -> Void = { _ in }
    public var onNudge: (String, String) -> Void = { _, _ in }
    public var onApprove: (String) -> Void = { _ in }
    public var onCancelBanner: (String) -> Void = { _ in }

    public init(surfaces: [PiPSurfaceSnapshot], cardSize: CGSize = CGSize(width: 256, height: 148),
                onPauseToggle: @escaping (String) -> Void = { _ in },
                onTakeOver: @escaping (String) -> Void = { _ in },
                onNudge: @escaping (String, String) -> Void = { _, _ in },
                onApprove: @escaping (String) -> Void = { _ in },
                onCancelBanner: @escaping (String) -> Void = { _ in })
    {
        self.surfaces = surfaces
        self.cardSize = cardSize
        self.onPauseToggle = onPauseToggle
        self.onTakeOver = onTakeOver
        self.onNudge = onNudge
        self.onApprove = onApprove
        self.onCancelBanner = onCancelBanner
    }

    public var body: some View {
        if !surfaces.isEmpty {
            VStack(spacing: 8) {
                ForEach(surfaces) { s in
                    PiPSurfaceCardView(
                        surface: s,
                        cardSize: cardSize,
                        onPauseToggle: { onPauseToggle(s.id) },
                        onTakeOver: { onTakeOver(s.id) },
                        onNudge: { text in onNudge(s.id, text) },
                        onApprove: { onApprove(s.id) },
                        onCancelBanner: { onCancelBanner(s.id) }
                    )
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.92)).combined(with: .offset(y: 8)),
                        removal: .opacity.combined(with: .scale(scale: 0.94))
                    ))
                }
            }
            .animation(SpotlightMotion.morph, value: surfaces.map(\.id))
        }
    }
}
