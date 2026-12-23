import AppKit
import ColleoClient
import ColleoCore
import SwiftUI

/// `ColleoApp --render-settings DIR`: renders every Settings tab light and dark at 2× PNG.
@MainActor
enum SettingsRender {
    static let suite = "ai.colleo.app.settings-render"

    static func run(to dir: String) -> Bool {
        KeychainStore.service = "ai.colleo.settings-render"
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let out = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        guard let store = UserDefaults(suiteName: suite) else { return false }
        store.removePersistentDomain(forName: suite)
        AppState.store = store
        HistoryStore.enabled = false
        defer { store.removePersistentDomain(forName: suite) }

        let state = AppState.shared
        state.keyIsSaved = { _ in false }
        state.provider = ChatGPTPlan.providerName
        state.model = ""
        state.chatgptSignIn = .chatgpt
        state.status = .connected
        state.keyIsSaved = { $0 == "OPENROUTER_API_KEY" || $0 == "OPENAI_API_KEY" }
        state.agentAccounts = [.antigravity: .signedIn]
        state.choreOrder = [ChoreOrder.agy, ChoreOrder.main, ChoreOrder.claude]
        state.riskyConnections = [ChoreOrder.claude]
        state.consent = Disclosure.Consent(accepted: Set(state.recipients(includeLive: false)))

        var ok = true
        for pane in SettingsView.Pane.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                app.appearance = appearance
                let view = SettingsView(state: state, initialPane: pane)
                    .environment(\.onboardingStatic, true)
                    .environment(\.colorScheme, scheme)
                let r = ImageRenderer(content: view)
                r.scale = 2
                var image: CGImage?
                (appearance ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance { image = r.cgImage }
                let file = out.appendingPathComponent("\(pane.rawValue.lowercased().replacingOccurrences(of: " & ", with: "-").replacingOccurrences(of: " ", with: "-"))-\(scheme == .dark ? "dark" : "light").png")
                guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
                      (try? png.write(to: file)) != nil else {
                    print("failed \(file.path)")
                    ok = false
                    continue
                }
                print(file.path)
            }
        }
        // The phone page at each point of its setup.
        for (name, phone) in PhonePane.samples {
            state.team.phone = phone
            for scheme in [ColorScheme.light, .dark] {
                let r = ImageRenderer(content: SettingsView(state: state, initialPane: .phone).environment(\.onboardingStatic, true).environment(\.colorScheme, scheme))
                r.scale = 2
                app.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                var image: CGImage?
                app.appearance?.performAsCurrentDrawingAppearance { image = r.cgImage }
                guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { ok = false; continue }
                try? png.write(to: out.appendingPathComponent("phone-\(name)-\(scheme == .dark ? "dark" : "light").png"))
            }
        }
        // Also render the extended top-bar Orb dialogue screen (light & dark)
        let samples: [(name: String, setup: (AppState) -> Void)] = [
            ("orb-dialogue-working", { s in
                s.overlay.model.confirm = nil
                s.overlay.model.decision = nil
                s.overlay.model.clarify = nil
                s.overlay.model.state = .working
                s.confirmRisky = true
                s.tasks = [TaskRecord(id: "t1", run: "s1/1", title: "Organize Desktop screenshots into folders", state: "active", started: Date().addingTimeInterval(-14), mode: "background", steps: [
                    Step(id: "c1", line: "open Desktop", text: "Opened Desktop", status: .done),
                    Step(id: "c2", line: "find screenshots", text: "Selected 12 screenshots", status: .done),
                    Step(id: "c3", line: "move folder", text: "Moving to Screenshots folder…", status: .active),
                ])]
            }),
            ("orb-dialogue-confirm", { s in
                s.overlay.model.decision = nil
                s.overlay.model.state = .waiting
                s.confirmRisky = true
                s.overlay.model.requestConfirm(id: "k1", summary: "Send drafted email to Alex about Friday's launch?", countdown: 30)
            }),
            ("orb-dialogue-decision", { s in
                s.overlay.model.confirm = nil
                s.overlay.model.state = .waiting
                s.confirmRisky = false
                s.overlay.model.requestDecision(id: "d1", prompt: "How should I organize your Desktop?", options: ["By file type", "By date", "Archive all"], countdown: 30)
            }),
        ]
        for sample in samples {
            for scheme in [ColorScheme.light, .dark] {
                let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                app.appearance = appearance
                sample.setup(state)
                let view = PopoverView(
                    state: state,
                    initialExpanded: false,
                    initialOrbStatus: state.overlay.model.state == .waiting ? .waiting : .working,
                    initialDialogueOpen: true,
                    includeShadowPadding: true
                )
                .background(scheme == .dark ? Color(nsColor: NSColor(hex: 0x161920)) : Color(nsColor: NSColor(hex: 0xE7ECF3)))
                .environment(\.onboardingStatic, true)
                .environment(\.colorScheme, scheme)
                let r = ImageRenderer(content: view)
                r.scale = 2
                var image: CGImage?
                (appearance ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance { image = r.cgImage }
                let file = out.appendingPathComponent("\(sample.name)-\(scheme == .dark ? "dark" : "light").png")
                guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]),
                      (try? png.write(to: file)) != nil else {
                    print("failed \(file.path)")
                    ok = false
                    continue
                }
                print(file.path)
            }
        }
        return ok
    }
}
