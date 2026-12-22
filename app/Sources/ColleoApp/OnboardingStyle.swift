import AppKit
import ColleoClient
import SwiftUI

/// Onboarding look: native Spotlight minimalist monochrome glass, crisp hairlines,
/// few colours, every text pair at least WCAG AA (4.5:1) in light and dark.
/// The colours are hex pairs so the contrast test can check the exact values drawn.
enum OB {
    struct Pair: Equatable { let light: UInt32, dark: UInt32 }

    // Text and surfaces — aligned with the floating Orb & 640×57 Spotlight bar
    static let inkHex = Pair(light: 0x111216, dark: 0xF4F5F7)
    static let ink2Hex = Pair(light: 0x525660, dark: 0xAEB4C0)
    static let surfaceHex = Pair(light: 0xF5F6F8, dark: 0x111318)
    static let cardHex = Pair(light: 0xFFFFFF, dark: 0x1A1D24)
    static let cardOnHex = Pair(light: 0xECEDF2, dark: 0x262A34)
    /// Monochrome primary buttons and focused borders. Passes AAA in both modes.
    static let actionHex = Pair(light: 0x14161B, dark: 0xF3F4F7)
    static let actionTextHex = Pair(light: 0xFFFFFF, dark: 0x111216)
    /// Quiet high-contrast link/selected text.
    static let accentTextHex = Pair(light: 0x14161B, dark: 0xF3F4F7)
    /// Granted / verified status accent.
    static let okHex = Pair(light: 0x12734A, dark: 0x4CD99A)
    static let lineHex = Pair(light: 0xDCE0E6, dark: 0x2E333E)
    /// Hero text on the frosted studio mist band.
    static let heroInkHex = Pair(light: 0x111216, dark: 0xF4F5F7)

    static func color(_ p: Pair) -> Color {
        Color(nsColor: NSColor(name: nil) { app in
            let dark = app.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua]) != nil
            return NSColor(hex: dark ? p.dark : p.light)
        })
    }

    static let ink = color(inkHex)
    static let ink2 = color(ink2Hex)
    static let surface = color(surfaceHex)
    static let card = color(cardHex)
    static let cardOn = color(cardOnHex)
    static let action = color(actionHex)
    static let actionText = color(actionTextHex)
    static let accentText = color(accentTextHex)
    static let ok = color(okHex)
    static let line = color(lineHex)
    static let heroInk = color(heroInkHex)

    /// Text drawn on a background; the contrast test walks this list.
    static let textPairs: [(name: String, text: Pair, on: Pair)] = [
        ("ink on surface", inkHex, surfaceHex), ("ink2 on surface", ink2Hex, surfaceHex),
        ("ink on card", inkHex, cardHex), ("ink2 on card", ink2Hex, cardHex),
        ("ink on selected card", inkHex, cardOnHex), ("ink2 on selected card", ink2Hex, cardOnHex),
        ("accent on surface", accentTextHex, surfaceHex), ("accent on card", accentTextHex, cardHex),
        ("accent on selected card", accentTextHex, cardOnHex),
        ("ok on card", okHex, cardHex), ("ok on surface", okHex, surfaceHex),
        ("button text", actionTextHex, actionHex),
    ]

    /// Subtle frosted studio mist band dissolving seamlessly into `surface`.
    /// Every stop passes AA contrast against `heroInkHex`.
    static let skyLight: [UInt32] = [0xEAEDF3, 0xEFF2F6, 0xF2F4F8, 0xF5F6F8]
    static let skyDark: [UInt32] = [0x1C202A, 0x181B24, 0x14171E, 0x111318]

    static func sky(_ scheme: ColorScheme) -> LinearGradient {
        LinearGradient(colors: (scheme == .dark ? skyDark : skyLight).map { Color(nsColor: NSColor(hex: $0)) },
                       startPoint: .top, endPoint: .bottom)
    }

    // MARK: - WCAG

    static func luminance(_ hex: UInt32) -> Double {
        func ch(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * ch((hex >> 16) & 0xFF) + 0.7152 * ch((hex >> 8) & 0xFF) + 0.0722 * ch(hex & 0xFF)
    }

    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

// MARK: - VoiceOver

/// What the onboarding views gave VoiceOver while rendering. Tests turn it on,
/// render each screen and check that every control has a label and a hint.
@MainActor
enum OBAccessibilityLog {
    struct Entry: Equatable { let label: String; let hint: String?; let control: Bool }
    static var recording = false
    static var entries: [Entry] = []
}

extension View {
    /// A control: label and hint for VoiceOver (and the onboarding accessibility test).
    @MainActor
    func obControl(_ label: String, hint: String, value: String? = nil) -> some View {
        if OBAccessibilityLog.recording { OBAccessibilityLog.entries.append(.init(label: label, hint: hint, control: true)) }
        return accessibilityLabel(label).accessibilityHint(hint).accessibilityValue(value ?? "")
    }

    /// Something VoiceOver reads that is not a control (a heading, a status).
    @MainActor
    func obLabel(_ label: String) -> some View {
        if OBAccessibilityLog.recording { OBAccessibilityLog.entries.append(.init(label: label, hint: nil, control: false)) }
        return accessibilityLabel(label)
    }
}

// MARK: - Buttons

struct OBPrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, weight: .semibold))
            .foregroundStyle(OB.actionText)
            .padding(.horizontal, 22)
            .frame(minHeight: 38)
            .background(Capsule().fill(OB.action))
            .shadow(color: .black.opacity(enabled ? 0.14 : 0), radius: 8, y: 3)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .opacity(enabled ? (configuration.isPressed ? 0.88 : 1) : 0.42)
            .contentShape(Capsule())
    }
}

struct OBSecondaryButton: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, weight: .medium))
            .foregroundStyle(OB.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: 34)
            .background(Capsule().fill(OB.card))
            .overlay(Capsule().stroke(OB.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.05), radius: 4, y: 1.5)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.42)
            .contentShape(Capsule())
    }
}

/// Quiet text button (Back, Skip, links).
struct OBTextButton: ButtonStyle {
    var accent = false
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, weight: accent ? .semibold : .medium))
            .foregroundStyle(accent ? OB.accentText : OB.ink2)
            .padding(.vertical, 6).padding(.horizontal, 4)
            .opacity(enabled ? (configuration.isPressed ? 0.55 : 1) : 0.42)
            .contentShape(Rectangle())
    }
}

/// A selectable card: icon, title, one line, and who gets the data. The
/// selected card has a crisp border and a "Selected" tag, not colour alone.
struct OBChoiceCard: View {
    let icon: String
    let title: String
    let line: String
    var footnote: String?
    let selected: Bool
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 10) {
                    Image(systemName: icon).font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selected ? OB.actionText : OB.ink)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? OB.action : OB.surface))
                        .accessibilityHidden(true)
                    Text(title).font(.system(.title3, weight: .semibold)).foregroundStyle(OB.ink)
                    Spacer(minLength: 4)
                    if selected {
                        Label("Selected", systemImage: "checkmark.circle.fill")
                            .font(.system(.callout, weight: .semibold)).foregroundStyle(OB.accentText)
                            .labelStyle(.titleAndIcon)
                    }
                }
                Text(line).font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                if let footnote {
                    Text(footnote).font(.system(.callout, weight: .semibold)).foregroundStyle(OB.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(selected ? OB.cardOn : OB.card))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(selected ? OB.action : OB.line, lineWidth: selected ? 1.8 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(enabled ? 1 : 0.6)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .obControl(title, hint: [line, footnote].compactMap { $0 }.joined(separator: ". "),
                   value: selected ? "Selected" : "Not selected")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// A two or three way choice drawn as pills (pure SwiftUI so it renders to PNG).
struct OBSegments<V: Hashable>: View {
    let label: String
    let options: [(value: V, title: String)]
    @Binding var selection: V
    var enabled = true

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options.indices, id: \.self) { i in
                let o = options[i]
                let on = o.value == selection
                Button { selection = o.value } label: {
                    HStack(spacing: 5) {
                        if on { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).accessibilityHidden(true) }
                        Text(o.title).font(.system(.callout, weight: on ? .semibold : .regular))
                    }
                    .foregroundStyle(on ? OB.actionText : OB.ink)
                    .padding(.horizontal, 12).frame(minHeight: 30)
                    .background(Capsule().fill(on ? OB.action : OB.surface))
                    .overlay(Capsule().stroke(on ? Color.clear : OB.line, lineWidth: 1))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .obControl("\(label): \(o.title)", hint: "Choose \(o.title) for \(label.lowercased())",
                           value: on ? "Selected" : "Not selected")
                .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            }
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
    }
}

/// On/off switch with the word next to it, never colour alone.
struct OBSwitch: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool
    var hint: String

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
                    if let detail {
                        Text(detail).font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Text(isOn ? "On" : "Off").font(.system(.callout, weight: .semibold)).foregroundStyle(OB.ink2)
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule().fill(isOn ? OB.action : OB.line).frame(width: 38, height: 22)
                    Circle().fill(isOn ? OB.actionText : Color.white).frame(width: 18, height: 18).padding(2)
                        .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .obControl(title, hint: hint, value: isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
    }
}

/// "On" with a check, or "Off" with an empty circle.
struct OBStatusTag: View {
    let on: Bool
    var onText = "On"
    var offText = "Off"
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 12, weight: .semibold))
            Text(on ? onText : offText).font(.system(.callout, weight: .semibold))
        }
        .foregroundStyle(on ? OB.ok : OB.ink2)
        .padding(.horizontal, 10).frame(minHeight: 26)
        .background(Capsule().fill(OB.surface))
        .overlay(Capsule().stroke(on ? OB.ok.opacity(0.75) : OB.line, lineWidth: 1))
    }
}

struct OBKeycap: View {
    let text: String
    var small = false
    var body: some View {
        Text(text).font(.system(small ? .callout : .body, design: .rounded, weight: .semibold)).foregroundStyle(OB.ink)
            .padding(.horizontal, small ? 8 : 11).frame(minWidth: small ? 30 : 40, minHeight: small ? 25 : 34)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(OB.card))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(OB.line, lineWidth: 1))
            .shadow(color: .black.opacity(0.08), radius: 0, y: 1.5)
    }
}
