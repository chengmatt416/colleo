import ColleoClient
import ColleoCore
import SwiftUI

/// Quick call: one press opens the line and it stays open until the user hangs
/// up. No button to talk; Colleo sorts what is said (stop, change, next, question),
/// answers out loud and is silent as soon as the user speaks.
extension AppState {
    var inCall: Bool { callSince != nil }

    func toggleCall() { inCall ? hangUp() : startCall() }

    func startCall() {
        guard !inCall else { return }
        if live { setLive(false) }
        callSince = Date()
        callMuted = false
        micRestarts = 0
        speechChanged()
        setLive(true)
        // Refused (no microphone, voice kept here), or the disclosure is open and starts it later.
        if !live { callSince = nil; callWanted = wantsLive; speechChanged() }
    }

    func hangUp() {
        callWanted = false
        guard inCall else { return }
        if live { setLive(false) } else { callEnded() }
    }

    /// Live ended, whoever ended it.
    func callEnded() {
        guard inCall else { return }
        callSince = nil
        callMuted = false
        session?.stopSpeaking()
        speechChanged()
    }
}

/// The voice bar during a call: how long, mute, hang up.
struct CallControls: View {
    @ObservedObject var state: AppState

    var body: some View {
        HStack(spacing: 8) {
            if let since = state.callSince {
                Text(since, style: .timer)
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.Palette.ink2)
                    .frame(minWidth: 38, alignment: .trailing)
                    .accessibilityLabel("Call time")
            }
            button(state.callMuted ? "mic.slash.fill" : "mic.fill", state.callMuted ? "Unmute" : "Mute",
                   fill: AnyShapeStyle(Theme.Palette.ink.opacity(state.callMuted ? 0.85 : 0.10)),
                   ink: state.callMuted ? AnyShapeStyle(.background) : AnyShapeStyle(Theme.Palette.ink)) { state.callMuted.toggle() }
            button("phone.down.fill", "Hang up", fill: AnyShapeStyle(Color(red: 0.88, green: 0.20, blue: 0.18)), ink: AnyShapeStyle(.white)) { state.hangUp() }
        }
    }

    private func button(_ symbol: String, _ label: String, fill: AnyShapeStyle, ink: AnyShapeStyle, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(ink)
                .frame(width: 32, height: 32).background(Circle().fill(fill)).contentShape(Circle())
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}
