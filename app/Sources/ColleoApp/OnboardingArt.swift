import AppKit
import ColleoClient
import ColleoCore
import SwiftUI

// Decorative art for the onboarding stage bands — styled in the same
// native Spotlight monochrome-glass language as the floating Orb & bar.
// All art is hidden from VoiceOver; every fact it shows is also in text.

/// Compact frosted monochrome mini-orb mark used in the top bar and stages.
struct OBMiniOrbMark: View {
    var diameter: CGFloat = 28
    var glyph: Glyph = .cursor
    var statusRing: Color? = nil

    enum Glyph { case cursor, mic, check }

    var body: some View {
        ZStack {
            Circle()
                .fill(OB.card)
                .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
            Circle()
                .stroke(
                    LinearGradient(
                        colors: [Color.white.opacity(0.75), OB.line],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            if let statusRing {
                Circle()
                    .stroke(statusRing.opacity(0.75), lineWidth: 1.5)
                    .padding(1.5)
            }
            Group {
                switch glyph {
                case .cursor:
                    SpotlightCursorIcon()
                        .stroke(OB.ink, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                case .mic:
                    SpotlightMicIcon()
                        .stroke(OB.ink, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                case .check:
                    SpotlightConfirmIcon()
                        .stroke(OB.ok, style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
                        .padding(1)
                }
            }
            .frame(width: diameter * 0.44, height: diameter * 0.44)
        }
        .frame(width: diameter, height: diameter)
    }
}

/// Frosted glass chip on the studio mist band.
private struct MistChip: View {
    let text: String
    var icon: String?
    var on = false
    var body: some View {
        HStack(spacing: 6) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(on ? OB.ok : OB.ink2)
            }
            Text(text)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(OB.ink)
            if on {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(OB.ok)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Capsule().fill(OB.card))
        .overlay(Capsule().stroke(on ? OB.ok.opacity(0.7) : OB.line, lineWidth: on ? 1.2 : 1))
        .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
        .fixedSize()
    }
}

/// Minimal monochrome glass window frame.
private struct GlassWindow<Content: View>: View {
    var width: CGFloat
    var height: CGFloat
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(OB.ink2.opacity(i == 0 ? 0.35 : 0.22))
                        .frame(width: 6.5, height: 6.5)
                }
            }
            .padding(.leading, 10)
            .padding(.top, 9)
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: width, height: height)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(OB.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(OB.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.11), radius: 16, y: 8)
    }
}

private func skeletonLines(_ widths: [CGFloat]) -> some View {
    VStack(alignment: .leading, spacing: 7) {
        ForEach(widths.indices, id: \.self) { i in
            Capsule().fill(OB.ink2.opacity(0.16)).frame(width: widths[i], height: 5)
        }
    }
}

struct ShareArt: View {
    @Environment(\.colorScheme) private var scheme
    let recipients: [String]
    let privateApp: String?

    var body: some View {
        let maskFill = Color.black.opacity(scheme == .dark ? 0.68 : 0.80)
        let maskBorder = scheme == .dark ? Color.white.opacity(0.14) : Color.clear
        HStack(spacing: 24) {
            ZStack {
                if privateApp != nil {
                    // Every other window is redacted before anything is sent.
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(maskFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(maskBorder, lineWidth: 1)
                        )
                        .frame(width: 148, height: 92)
                        .overlay(
                            Image(systemName: "eye.slash.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.white.opacity(0.60))
                                .offset(x: -44, y: -22)
                        )
                        .offset(x: -46, y: -16)
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(maskFill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(maskBorder, lineWidth: 1)
                        )
                        .frame(width: 118, height: 76)
                        .offset(x: 60, y: 24)
                }
                GlassWindow(width: 190, height: 108) {
                    HStack(alignment: .top, spacing: 9) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(OB.ink2.opacity(0.10))
                            .frame(width: 52, height: 68)
                        skeletonLines([96, 76, 102, 58])
                    }
                    .padding(10)
                }
                Text(privateApp.map { "Only \($0)" } ?? "Whole screen")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(OB.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .background(Capsule().fill(OB.card))
                    .overlay(Capsule().stroke(OB.line, lineWidth: 1))
                    .shadow(color: .black.opacity(0.06), radius: 4, y: 2)
                    .offset(y: 62)
            }

            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { _ in
                    Circle().fill(OB.ink2.opacity(0.45)).frame(width: 4, height: 4)
                }
                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(OB.ink)
            }

            VStack(alignment: .leading, spacing: 8) {
                if recipients.isEmpty {
                    MistChip(text: "This Mac only", icon: "desktopcomputer", on: true)
                } else {
                    ForEach(recipients.prefix(3), id: \.self) {
                        MistChip(text: $0, icon: "lock.shield.fill")
                    }
                }
            }
        }
    }
}

struct PermissionsArt: View {
    let granted: [Bool]

    var body: some View {
        HStack(spacing: 24) {
            tile("hand.tap.fill", "Act", granted[0])
            tile("rectangle.dashed.badge.record", "See", granted[1])
            tile("mic.fill", "Hear", granted[2])
        }
    }

    func tile(_ icon: String, _ word: String, _ on: Bool) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(on ? OB.ink : OB.ink2)
                .frame(width: 72, height: 72)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(OB.card))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(on ? OB.ok.opacity(0.65) : OB.line, lineWidth: on ? 1.5 : 1)
                )
                .overlay(alignment: .topTrailing) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(on ? OB.ok : OB.ink2.opacity(0.55))
                        .background(Circle().fill(OB.card).padding(2))
                        .offset(x: 6, y: -6)
                }
                .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
            Text(word)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? OB.ink : OB.ink2)
        }
    }
}

/// Interactive practice stage showcasing the new floating Orb → Spotlight pill
/// interacting with a monochrome glass Practice Directory window.
struct PracticeStage: View {
    let phase: GuidePhase

    // Stage coordinates (720 x 176)
    static let card = CGRect(x: 118, y: 20, width: 396, height: 128)
    static let field = CGPoint(x: 118 + 16 + 150, y: 20 + 14 + 17 + 10 + 14)
    static let search = CGPoint(x: 118 + 16 + 236 + 8 + 64, y: 20 + 14 + 17 + 10 + 20)
    static let rest = CGPoint(x: 590, y: 84)

    var query: String { phase.rawValue >= GuidePhase.typing.rawValue ? "Jev" : "" }
    var result: String { phase == .done ? "Results for Jev: Jev Lindqvist" : "No search yet" }

    var target: CGPoint {
        switch phase {
        case .idle, .asked, .done: return Self.rest
        case .clickField, .typing: return Self.field
        case .pressSearch: return Self.search
        }
    }

    var orbGlyph: OBMiniOrbMark.Glyph {
        phase == .done ? .check : .cursor
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear

            // Monochrome Practice Directory window
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { i in
                        Circle()
                            .fill(OB.ink2.opacity(i == 0 ? 0.38 : 0.22))
                            .frame(width: 7, height: 7)
                    }
                    Text("Practice: Directory")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(OB.ink)
                        .padding(.leading, 6)
                }
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundStyle(OB.ink2)
                        Text(query.isEmpty ? "Search people" : query)
                            .font(.system(size: 13))
                            .foregroundStyle(query.isEmpty ? OB.ink2 : OB.ink)
                        Spacer()
                    }
                    .padding(.horizontal, 9)
                    .frame(width: 236, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(OB.surface))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(phase == .clickField || phase == .typing ? OB.action : OB.line,
                                    lineWidth: phase == .clickField || phase == .typing ? 1.8 : 1)
                    )
                    Text("Search")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(phase == .pressSearch ? OB.actionText : OB.ink)
                        .frame(width: 80, height: 30)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(phase == .pressSearch ? OB.action : OB.surface)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(phase == .pressSearch ? OB.action : OB.line, lineWidth: 1)
                        )
                }
                HStack(spacing: 6) {
                    if phase == .done {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(OB.ok)
                    }
                    Text(result)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(phase == .done ? OB.ink : OB.ink2)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .frame(width: Self.card.width, height: Self.card.height, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(OB.card))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(OB.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.11), radius: 18, y: 8)
            .offset(x: Self.card.minX, y: Self.card.minY)

            // Spotlight bar preview bubble when prompted
            if phase == .asked || phase == .idle {
                HStack(spacing: 7) {
                    SpotlightCursorIcon()
                        .stroke(OB.ink, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(width: 12, height: 12)
                    Text(phase == .asked ? "\u{201C}Search the directory for Jev\u{201D}" : "Idle orb · tap or type")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(OB.ink)
                }
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(Capsule().fill(OB.card))
                .overlay(Capsule().stroke(OB.line, lineWidth: 1))
                .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
                .fixedSize()
                .offset(x: phase == .asked ? 470 : 514, y: 122)
            }

            // Floating status Orb acting on the stage
            OBMiniOrbMark(diameter: 38, glyph: orbGlyph, statusRing: phase == .done ? OB.ok : nil)
                .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                .offset(x: target.x - 19, y: target.y - 19)

            if phase.running && phase != .asked {
                Text(phase.caption)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(OB.actionText)
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(Capsule().fill(OB.action))
                    .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
                    .fixedSize()
                    .offset(x: min(target.x + 22, 480), y: target.y + 18)
            }
        }
        .frame(width: 720, height: OnboardingView.practiceHeight)
    }
}
