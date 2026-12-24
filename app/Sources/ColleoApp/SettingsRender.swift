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
        state.drawing = true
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

        let sample = #"{"colleagues": [{"id": "a", "name": "Mia", "role": "Design and front end", "engine": "agy", "model": "neon-high", "color": "coral", "spare": "claude", "spare_model": "sonnet"}, {"id": "b", "name": "Theo", "role": "Server", "engine": "claude", "model": "", "color": "teal", "spare": ""}], "engines": ["claude", "agy"], "models": {"agy": [{"id": "neon-low", "title": "Gemini Neon (Low)"}, {"id": "neon-medium", "title": "Gemini Neon (Medium)"}, {"id": "neon-high", "title": "Gemini Neon (High)"}, {"id": "helium-low", "title": "Gemini Helium (Low)"}, {"id": "helium-high", "title": "Gemini Helium (High)"}, {"id": "opus-high", "title": "Claude Opus 5.5 (High)"}], "claude": [{"id": "opus", "title": "Opus 5.6"}, {"id": "sonnet", "title": "Sonnet 5.6"}]}, "coordinator": {"care": "balanced", "engine": "claude", "model": "opus"}, "projects": [], "posts": [], "board": [], "others": []}"#
        state.team.now = try? JSONDecoder().decode(TeamUpdated.self, from: Data(sample.utf8))

        var ok = true
        for scheme in [ColorScheme.light, .dark] {
            let r = ImageRenderer(content: ModelChoiceList(state: state, sources: state.team.sources, source: "agy", model: "neon-high") { _, _, _ in }
                .environment(\.onboardingStatic, true).environment(\.colorScheme, scheme))
            r.scale = 2
            app.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            var image: CGImage?
            app.appearance?.performAsCurrentDrawingAppearance { image = r.cgImage }
            guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { ok = false; continue }
            try? png.write(to: out.appendingPathComponent("model-list-\(scheme == .dark ? "dark" : "light").png"))
        }
        let step = TeamProject.Finding(what: "The QR code opens the menu", result: "missing", how: "A scanner reads nothing from the picture"), met = TeamProject.Finding(what: "The form sends a message", result: "met", how: "Sent one and found it in the list")
        for scheme in [ColorScheme.light, .dark] {
            let r = ImageRenderer(content: VStack(alignment: .leading, spacing: 16) {
                TeamModelsCard(state: state, team: state.team)
                CoordinatorCard(state: state, team: state.team)
                FindingsList(found: [met, step], ready: true)
                HStack { ProofBadge(passed: true); ProofBadge(passed: false) }
            }.padding(20).frame(width: 540).background(OB.card).environment(\.onboardingStatic, true).environment(\.colorScheme, scheme))
            r.scale = 2
            app.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            var image: CGImage?
            app.appearance?.performAsCurrentDrawingAppearance { image = r.cgImage }
            guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { ok = false; continue }
            try? png.write(to: out.appendingPathComponent("models-team-\(scheme == .dark ? "dark" : "light").png"))
        }
        // A plan before and during the work: who does each step, and with which model.
        var plan = Shots.samplePlan("review")
        plan.steps[0].who = "a"; plan.steps[1].who = "b"; plan.steps[2].who = "a"; plan.steps[3].who = "b"
        plan.steps[1].engine = "claude"; plan.steps[1].model = "opus"
        let steps = #"{"project_id": "p1", "title": "Menu website", "summary": "", "folder": "", "state": "running", "progress": 0.4, "at": 0, "colleagues": [{"id": "a", "state": "idle", "doing": ""}, {"id": "b", "state": "working", "doing": "Adds the form", "step": "2"}], "steps": [{"id": "1", "title": "Design the menu page", "who": "a", "status": "done", "note": "", "details": []}, {"id": "2", "title": "Build the order form", "who": "b", "status": "working", "note": "", "details": [], "engine": "claude", "model": "opus"}, {"id": "3", "title": "Write the opening text", "who": "a", "status": "todo", "note": "", "details": [], "engine": "agy", "model": "helium-high"}, {"id": "4", "title": "Check it on a phone", "who": "b", "status": "todo", "note": "", "details": []}], "problems": [], "asks": []}"#
        do {
            let project = try JSONDecoder().decode(TeamProject.self, from: Data(steps.utf8))
            for scheme in [ColorScheme.light, .dark] {
                let r = ImageRenderer(content: HStack(alignment: .top, spacing: 30) {
                    PlanCardView(state: state, overlayModel: state.overlay.model, plan: plan).frame(width: PlanCardView.width)
                    PlanPath(team: state.team, project: project).frame(width: 640)
                }.padding(30).background(OB.card).environment(\.onboardingStatic, true).environment(\.colorScheme, scheme))
                r.scale = 2
                app.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                var image: CGImage?
                app.appearance?.performAsCurrentDrawingAppearance { image = r.cgImage }
                guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { ok = false; continue }
                try? png.write(to: out.appendingPathComponent("plan-steps-\(scheme == .dark ? "dark" : "light").png"))
            }
        } catch { print("plan sample: \(error)"); ok = false }
        let site = NSImage(size: NSSize(width: 1160, height: 725), flipped: true) { r in
            NSColor.white.setFill(); r.fill()
            NSColor.systemTeal.setFill(); NSRect(x: 0, y: 0, width: 1160, height: 90).fill()
            return true
        }
        let siteJPEG = site.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .jpeg, properties: [:])?.base64EncodedString() ?? ""
        for (name, place, asks) in [("stage-ask", "stage", "Please sign in to the print shop, then I order the menus."), ("stage-ardia", "ardia", "Please check the order in your Ardia."), ("stage-live", "stage", nil)] {
            state.stage.windowless = true
            state.stage.arrived(BrowserView(url: "https://www.print.example/login", title: "Sign in", jpeg: siteJPEG, who: "a", place: place, asks: asks))
            let ardia = place == "ardia"
            for scheme in [ColorScheme.light, .dark] {
                let r = ImageRenderer(content: StageCard(stage: state.stage, who: "a", onClose: {}).background(Theme.Palette.surface)
                    .frame(width: ardia ? 420 : 900, height: ardia ? 330 : 640).environment(\.onboardingStatic, true).environment(\.colorScheme, scheme))
                app.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                var image: CGImage?
                app.appearance?.performAsCurrentDrawingAppearance { image = r.cgImage }
                guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { ok = false; continue }
                try? png.write(to: out.appendingPathComponent("\(name)-\(scheme == .dark ? "dark" : "light").png"))
            }
        }
        state.browser.take(#"{"supported": true, "ready": true, "ardia": true, "update": false, "use": "own", "window": false, "size_mb": 0, "webkit": true, "chromium": true, "core": "chromium", "picks": true}"#)
        state.rooms.take(#"{"why_not": "", "ready": true, "size_mb": 0, "settings": {"level": "closed", "size": "small", "off": false, "idle_minutes": 10, "delete_after_days": 0}, "cores": 8, "memory_mb": 8192, "sizes": {"small": [2, 2048, 10], "medium": [4, 8192, 30]}, "rooms": [{"id": "r1", "name": "try-out", "owner": "ada", "level": "closed", "image": "debian", "cpus": 2, "memory_mb": 2048, "disk_gb": 10, "archived": 0, "used": 1.5, "disk_used": 414000000, "allowed": [], "on": true}, {"id": "r2", "name": "tax-2026", "owner": "you", "level": "local", "kind": "vm", "image": "ubuntu", "cpus": 4, "memory_mb": 4096, "disk_gb": 30, "archived": 1.5, "used": 1.5, "disk_used": 1200000000, "allowed": [], "on": false}]}"#)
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
        // The browser page: ready, choosing websites to copy, and its small live picture.
        let on = #"{"supported": true, "ready": true, "ardia": true, "update": false, "use": "own", "window": false, "size_mb": 224, "chromium": true, "webkit": true, "core": "chromium", "picks": true}"#
        let wizard = #"{"sources": [{"id": "chrome/Default", "name": "Google Chrome"}, {"id": "arc/Default", "name": "Arc"}]}"#
        let page = NSImage(size: NSSize(width: 640, height: 450), flipped: true) { r in
            NSColor.white.setFill(); r.fill()
            NSColor.systemTeal.setFill(); NSRect(x: 0, y: 0, width: 640, height: 60).fill()
            NSColor.lightGray.setFill(); for i in 0..<5 { NSRect(x: 40, y: 100 + i * 56, width: 420, height: 22).fill() }
            return true
        }
        for (name, line) in [("ready", on), ("browsers", wizard), ("websites", #"{"sites": [{"site": "github.com"}, {"site": "example.com"}, {"site": "shop.example"}]}"#)] {
            state.browser.take(line)
            if name == "websites" { state.browser.preview(source: 0, picked: ["github.com"]) }
            for scheme in [ColorScheme.light, .dark] {
                let end = "\(scheme == .dark ? "dark" : "light").png"
                app.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let card = BrowserPreviewCard(view: BrowserView(url: "https://www.example.com/a", title: "Example", jpeg: ""), picture: page, who: "Mia").padding(20)
                for (file, view) in [("browser-\(name)-", AnyView(SettingsView(state: state, initialPane: .browser).environment(\.onboardingStatic, true))), ("browser-live-", AnyView(card))] {
                    let r = ImageRenderer(content: view.environment(\.colorScheme, scheme))
                    r.scale = 2
                    var image: CGImage?
                    app.appearance?.performAsCurrentDrawingAppearance { image = r.cgImage }
                    guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { ok = false; continue }
                    try? png.write(to: out.appendingPathComponent(file + end))
                }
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
