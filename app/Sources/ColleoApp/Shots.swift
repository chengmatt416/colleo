import AppKit
import ColleoClient
import ColleoCore
import SwiftUI

/// `ColleoApp --shot NAME`: render one window with sample data so the
/// design can be checked against the mock. No brain, no microphone, no prompts.
enum Shots {
    static var keep: [AnyObject] = []
    static let suite = "ai.colleo.app.shots"

    /// Sample settings go to a throwaway suite. They used to go to the user's
    /// own settings: a shot of the dry-run page left the real install on the
    /// Demo model, which plans and never acts.
    static func isolateSettings(store given: UserDefaults? = nil) {
        guard let store = given ?? UserDefaults(suiteName: suite) else { exit(2) }
        if given == nil { store.removePersistentDomain(forName: suite) }
        AppState.store = store
        HistoryStore.enabled = false
    }

    static func run(name: String, argv: [String]) {
        isolateSettings()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if let i = argv.firstIndex(of: "--theme"), i + 1 < argv.count {
            app.appearance = NSAppearance(named: argv[i + 1] == "dark" ? .darkAqua : .aqua)
        }
        let state = sample()
        let w: NSWindow
        switch name {
        case "pip-card", "pip-multi":
            let s1 = PiPSurfaceSnapshot(
                id: "surf_1",
                appName: "Safari",
                state: "RUNNING_BG",
                intentText: "Filling login form…",
                ghostCursorNormalized: CGPoint(x: 0.62, y: 0.44),
                targetRectNormalized: CGRect(x: 0.48, y: 0.36, width: 0.28, height: 0.14),
                diffRectsNormalized: [CGRect(x: 0.10, y: 0.18, width: 0.34, height: 0.12)],
                redactionRectsNormalized: [CGRect(x: 0.48, y: 0.56, width: 0.30, height: 0.13)]
            )
            let s2 = PiPSurfaceSnapshot(
                id: "surf_2",
                appName: "Figma",
                state: "AWAITING_LOCKDOWN",
                intentText: "Canvas drag across layers",
                ghostCursorNormalized: CGPoint(x: 0.34, y: 0.52),
                pendingBanner: "Lock screen for canvas drag (max 15s)?",
                countdownRemainingMs: nil
            )
            let cluster = PiPSupervisionClusterView(surfaces: name == "pip-multi" ? [s1, s2] : [s1])
                .padding(36)
            let host = NSHostingView(rootView: cluster)
            let size = host.fittingSize
            host.setFrameSize(size)
            w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.contentView = host
        case "plan-review", "plan-long", "plan-running", "plan-note", "plan-note-fix", "plan-note-zh":
            state.tasks = []
            state.answer = nil
            state.overlay.model.confirm = nil
            state.overlay.model.decision = nil
            state.overlay.model.clarify = nil
            let view: AnyView
            if name.hasPrefix("plan-note") {
                var p = samplePlan(name == "plan-note-fix" ? "fixing" : "running")
                if name == "plan-note-zh" {
                    p.title = "比較三台筆電"
                    for (i, t) in ["收集三台筆電的資料", "製作比較表", "在 Pages 寫一頁報告", "核對報告與表格"].enumerated() { p.steps[i].title = t }
                    p.steps[1].details = [.init(text: "建立新的試算表", done: true), .init(text: "每台筆電填一列")]
                }
                view = AnyView(PlanNoteView(plan: p))
            } else {
                state.plan = samplePlan(name == "plan-review" ? "review" : "running")
                if name == "plan-long", var p = state.plan {
                    for i in 5...14 { p.steps.append(PlanStep(id: "s\(i)", title: "One more step, number \(i)")) }
                    state.plan = p
                }
                state.planOpen = true
                if name == "plan-review" { state.planDeadline = Date().addingTimeInterval(9) }
                view = AnyView(IndependentDialogueHostView(state: state, overlayModel: state.overlay.model)
                    .environment(\.onboardingStatic, true))
            }
            let host = NSHostingView(rootView: view)
            let size = host.fittingSize
            host.setFrameSize(size)
            w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.contentView = host
        case "popover", "popover-demo",
             "spotlight", "spotlight-confirm", "spotlight-decision",
             "spotlight-voice", "spotlight-voice-confirm", "spotlight-voice-decision",
             "spotlight-orb", "spotlight-orb-working", "spotlight-orb-thinking",
             "spotlight-orb-listening", "spotlight-orb-done", "spotlight-orb-error",
             "spotlight-clarify", "spotlight-call", "spotlight-long-decision":
            let isVoice = name.hasPrefix("spotlight-voice")
            let isOrb = name.hasPrefix("spotlight-orb")
            state.overlay.model.confirm = nil
            state.overlay.model.decision = nil
            state.overlay.model.clarify = nil
            state.tasks = []
            state.answer = nil
            var orbStatus: SpotlightOrbStatus? = nil
            if name == "popover-demo" {
                state.provider = "Demo"
                state.model = "demo"
                state.status = .off
                state.chatgptSignIn = .chatgpt
                state.keyIsSaved = { _ in false }
            } else if name.hasSuffix("-confirm") {
                state.overlay.model.requestConfirm(id: "c1", summary: "Send email to Alex?", countdown: 30)
            } else if name == "spotlight-long-decision" {
                state.overlay.model.requestDecision(
                    id: "q", prompt: "1 of 3: What will the laptop mainly be used for? I can compare different things for each.",
                    options: ["Everyday work and travel", "Creative work or coding", "Basic browsing and study", "Something else…"], countdown: 300)
                state.overlay.model.takeKeys()
            } else if name.hasSuffix("-decision") {
                state.overlay.model.requestDecision(
                    id: "d1",
                    prompt: "Where should I save this?",
                    options: ["Work", "Personal", "Archive", "Desktop"],
                    countdown: 30
                )
            } else if name == "spotlight-clarify" {
                state.overlay.model.requestClarify(id: "q1", prompt: "What should the email subject say?", countdown: 120)
            } else if isOrb {
                switch name {
                case "spotlight-orb-working": orbStatus = .working
                case "spotlight-orb-thinking": orbStatus = .thinking
                case "spotlight-orb-listening": orbStatus = .listening; state.overlay.model.setMicLevel(0.65)
                case "spotlight-orb-done": orbStatus = .done
                case "spotlight-orb-error": orbStatus = .error
                default: orbStatus = .idle
                }
            }
            if name == "spotlight-call" { state.callSince = Date().addingTimeInterval(-83); state.overlay.model.setMicLevel(0.65) }
            if isVoice {
                state.overlay.model.setMicLevel(0.65)
            }
            let pad = SpotlightMetrics.shadowPadding
            let view = PopoverView(state: state, initialVoiceMode: isVoice,
                                   initialExpanded: !isOrb, initialOrbStatus: orbStatus,
                                   includeShadowPadding: true)
            let host = NSHostingView(rootView: view)
            let size = CGSize(
                width: SpotlightMetrics.totalWidth + pad.leading + pad.trailing,
                height: (state.overlay.model.decision.map { SpotlightMetrics.menuHeight(options: $0.options.count) }
                    ?? SpotlightMetrics.height) + pad.top + pad.bottom
            )
            host.setFrameSize(size)
            w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.contentView = host
        case _ where name.hasPrefix("team-"):
            w = teamWindow(String(name.dropFirst(5)), state)
        case _ where name == "onboarding" || name.hasPrefix("onboarding-"):
            // onboarding (agent), onboarding-share, -permissions, -voice, -practice (old names still work)
            let step = OnboardingRender.step(named: String(name.dropFirst("onboarding".count).drop { $0 == "-" }))
            w = AppWindows.make("onboarding", state: state)
            w.contentViewController = NSHostingController(rootView: OnboardingView(state: state, flow: .walked(to: step)))
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
        default:
            w = AppWindows.make(name, state: state)
        }
        w.level = .floating
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.center()
        w.orderFrontRegardless()
        keep.append(w)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            let mainH = CGDisplayBounds(CGMainDisplayID()).height
            let f = w.frame
            let s = String(format: "%.0f,%.0f,%.0f,%.0f", f.minX, mainH - f.maxY, f.width, f.height)
            // Window id for `screencapture -l` (captures only this window).
            if let i = argv.firstIndex(of: "--frame-file"), i + 1 < argv.count {
                try? String(w.windowNumber).write(toFile: argv[i + 1], atomically: true, encoding: .utf8)
            }
            print("window \(w.windowNumber) \(s)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (name.hasPrefix("team-tour") ? 60 : 4)) { exit(0) }
        app.run()
    }

    static func samplePlan(_ state: String) -> PlanUpdated {
        let begun = state != "review"
        var steps = [
            PlanStep(id: "s1", title: "Collect facts on three laptops", status: begun ? "done" : "pending",
                     details: [.init(text: "Open two reviews for each", done: begun), .init(text: "Note price, weight and battery", done: begun)]),
            PlanStep(id: "s2", title: "Build the comparison table", status: begun ? "active" : "pending",
                     details: [.init(text: "Create a sheet in Numbers", done: begun), .init(text: "Fill in one row per laptop"), .init(text: "Sort by price")]),
            PlanStep(id: "s3", title: "Write a one-page report in Pages",
                     details: [.init(text: "Add the table"), .init(text: "Recommend one and say why")]),
            PlanStep(id: "s4", title: "Check the report against the table", details: [.init(text: "Compare every number")]),
        ]
        if state == "fixing" {
            steps[1].status = "failed"
            steps.insert(PlanStep(id: "s5", title: "Build the table in Pages instead", status: "active", origin: "fix",
                                  details: [.init(text: "Insert a table with four columns", done: true), .init(text: "Copy the facts in")]), at: 2)
            steps.append(PlanStep(id: "s6", title: "Email it to Dana", origin: "added"))
        }
        return PlanUpdated(planID: "p", taskID: "1", rev: 1, state: state == "fixing" ? "running" : state,
                           title: "Compare three laptops",
                           summary: "Read reviews, put the facts in one table, then write a short recommendation.",
                           assumptions: ["Prices in US dollars", "The report stays on this Mac"], steps: steps,
                           note: state == "fixing" ? "Numbers would not open, so the table goes into Pages." : nil)
    }

    /// Sample tasks shaped like the design mock. Never saved to disk.
    /// Sample screens of the virtual colleagues: team-dashboard, -start, -ready, -meeting, -summary,
    /// -island, -island-news, -island-ask, -island-open, -note, -walkie, -frame, -wall, -plan, -settings, -memory, -screens.
    static func teamWindow(_ name: String, _ state: AppState) -> NSWindow {
        let team = state.team
        state.tasks = []
        state.answer = nil
        state.overlay.model.confirm = nil
        var now = sampleTeam()
        if name == "ready" { now.project = sampleProject(ready: true) }
        if name == "meeting" || name == "summary" {
            now.meeting = decode("""
            {"project": "p1", "members": ["mia", "theo", "ines"], "speaking": "theo", "open": ["Who writes the privacy text?"], "state": "\(name == "meeting" ? "live" : "summary")",
             "decisions": [{"who": "mia", "text": "Make the form button blue"}, {"who": "theo", "text": "Keep messages for 90 days"}]}
            """)
            if name == "meeting" {
                team.speaking = "theo"
                team.caption = "Messages are saved now. I would keep them for ninety days, then delete them."
            }
        }
        if name == "start" { now.colleagues = []; now.project = nil }
        team.tab = name == "board" ? .board : name == "showcase" ? .showcase : .progress
        team.home = ["dashboard", "start", "new"].contains(name)
        if name == "new" { team.creating = true }
        if name == "mention" { team.draft = "Looks good. @" }
        if name.hasPrefix("island"), name != "island-ask" { now.project?.asks = [] }
        team.now = now
        func plain(_ v: some View, _ size: CGSize? = nil) -> NSWindow {
            let host = NSHostingView(rootView: v)
            let size = size ?? host.fittingSize
            host.setFrameSize(size)
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.contentView = host
            return w
        }
        if name == "live" {  // prints where the real windows go; no private content is captured
            state.screens.start()
            team.walkie = .init(who: "mia", text: "On it.", mine: false)
            MainActor.assumeIsolated {
                let windows = TeamWindows(state: state)
                keep.append(windows)
                windows.update()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                for w in NSApp.windows where w.isVisible { print("live \(w.windowNumber) \(w.accessibilityLabel() ?? "") \(w.frame) level \(w.level.rawValue) clicks \(!w.ignoresMouseEvents)") }
                fflush(stdout)
            }
        }
        if name.hasPrefix("tour") {  // moves through the dashboard; tour-slow at a tenth of the speed
            TeamMotion.pace = ["tour", "tour-live-fast"].contains(name) ? 1 : 0.1
            team.home = true
            let gap = ["tour", "tour-live-fast"].contains(name) ? 1.5 : 6.0
            var frames: [Double] = []
            TeamMotion.frame = { frames.append($0 * 1000) }
            if name.hasPrefix("tour-live") {
                MainActor.assumeIsolated { PiPFeed.anySpace = true }  // as if two colleagues worked in the app with SAMPLE_PID
                team.desks = ["mia", "ines"].map { TeamModel.Desk(id: $0, app: "Sample", session: ClientSession(config: SessionConfig())) }
                for d in team.desks { d.pid = ProcessInfo.processInfo.environment["SAMPLE_PID"].flatMap { pid_t($0) } ?? getpid() }
                team.desks[0].cursor = CGPoint(x: 1050, y: 600)
            }
            let live: [(String, () -> Void)] = [("plan", { team.show("p1") }), ("stage", { team.onStage = "mia"; team.tab = .showcase }), ("swap", { team.onStage = "ines" }), ("end", {})]
            let acts: [(String, () -> Void)] = name.hasPrefix("tour-live") ? live : [
                ("plan", { team.show("p1") }), ("board", { team.tab = .board }), ("pin", {
                    var pin = team.now!.board[0]
                    pin.id = 99; pin.kind = "text"; pin.who = "ines"; pin.title = sampleWords["Works on the small phone too"] ?? "Works on the small phone too"; pin.text = sampleWords["The button is large enough for a thumb."] ?? "The button is large enough for a thumb."
                    team.now?.board.insert(pin, at: 0)
                }), ("stage", { team.tab = .showcase }), ("home", { team.home = true }), ("step", {
                    team.now?.project?.steps[2].status = "done"; team.now?.project?.steps[4].status = "working"; team.now?.project?.steps[4].who = "mia"
                }), ("ready", { team.now?.project = sampleProject(ready: true) }), ("end", {}),
            ]
            for (i, a) in acts.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3 + Double(i) * gap) {
                    let f = frames.dropFirst().sorted()
                    if !f.isEmpty { print("frames \(f.count) middle \(Int(f[f.count / 2])) ms, 95% \(Int(f[f.count * 95 / 100])) ms, worst \(Int(f.last!)) ms") }
                    frames = []
                    print("act \(a.0)")
                    fflush(stdout)
                    a.1()
                }
            }
            return AppWindows.make("dashboard", state: state)
        }
        switch name {
        case "live": return plain(Color.clear, CGSize(width: 10, height: 10))
        case "bubbles":
            team.bubbles = [.init(who: "mia", text: "Is the blue on the button what you had in mind?", project: "p1"), .init(who: "noah", text: "The old app has 14 screens. I would drop three of them.", project: "p2")]
            return plain(BubblesView(team: team))
        case "dashboard", "start", "ready", "board", "showcase", "new", "mention", "plan-path": return AppWindows.make("dashboard", state: state)
        case "chat": return AppWindows.make("chat", state: state)
        case "meeting", "summary": return AppWindows.make("meeting", state: state)
        case "settings": return AppWindows.make("settings", state: state, pane: .colleagues)
        case "screens":
            state.screens.show([.init(id: 1, key: "a", name: "Built-in Display", frame: CGRect(x: 0, y: 0, width: 1512, height: 982)),
                                .init(id: 2, key: "b", name: "Studio Display", frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440)),
                                .init(id: 3, key: "c", name: "DELL U2723", frame: CGRect(x: 4072, y: 0, width: 1920, height: 1080))])
            state.screens.set(.mine, for: "a")
            state.screens.set(.dashboard, for: "c")
            return AppWindows.make("settings", state: state, pane: .screens)
        case "memory":
            team.facts = decode("""
            [{"id": 1, "path": "style/answers", "kind": "preference", "value": "Short answers, in German", "evidence": "From now on, answer in German", "source": "told", "updated": 0},
             {"id": 2, "path": "tools/browser", "kind": "fact", "value": "Safari", "evidence": "I always use Safari", "source": "told", "updated": 0},
             {"id": 3, "path": "work/deploy day", "kind": "fact", "value": "Deploys on Thursdays", "evidence": "we deploy on Thursdays", "source": "told", "updated": 0}]
            """)
            return AppWindows.make("settings", state: state, pane: .memory)
        case "note": return plain(ProjectNoteView(team: team, project: now.project!))
        case "walkie":
            team.walkie = .init(who: "mia", text: "Sure. The form uses the blue from your logo now.", mine: false)
            return plain(WalkieView(team: team, overlayModel: state.overlay.model))
        case "frame": return plain(ScreenFrameView(who: now.colleague("ines")), CGSize(width: 1000, height: 600))
        case "wall": return plain(WallView(team: team, state: state), CGSize(width: 1200, height: 720))
        case "plan":
            var p = samplePlan("review")
            for (i, who) in ["mia", "theo", "ines"].enumerated() where i < p.steps.count { p.steps[i].who = who }
            if p.steps.count > 3 { p.steps[3].who = "ines" }
            state.plan = p
            state.planOpen = true
            return plain(IndependentDialogueHostView(state: state, overlayModel: state.overlay.model).environment(\.onboardingStatic, true))
        default:
            let look: IslandView.Look = name == "island-news" ? .news(TeamNews(who: "theo", kind: "done", text: "Theo finished “Save each message on the server”. Mia goes on with the form."))
                : name == "island-ask" ? .ask(now.project!.asks[0]) : name == "island-open" ? .open : .resting
            return plain(IslandView(team: team, notch: 185, bar: 38, forced: look), IslandView.room)
        }
    }

    private static func decode<T: Decodable>(_ json: String) -> T {
        let said = sampleWords.reduce(json) { $0.replacingOccurrences(of: "\"\($1.key)\"", with: "\"\($1.value)\"") }
        do { return try JSONDecoder().decode(T.self, from: Data(said.utf8)) } catch { fatalError("sample data: \(error)") }
    }

    /// `--sample-words FILE`: a JSON object from the sample project's English texts to another language, for films and pictures.
    private static let sampleWords: [String: String] = {
        let argv = CommandLine.arguments
        guard let i = argv.firstIndex(of: "--sample-words"), i + 1 < argv.count, let d = FileManager.default.contents(atPath: argv[i + 1]) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: d)) ?? [:]
    }()

    /// A drawn picture for the sample board.
    static let samplePicture: String = {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("colleo-sample-form.png")
        let i = NSImage(size: NSSize(width: 480, height: 300), flipped: true) { r in
            NSColor(hex: 0xE9EEF9).setFill(); r.fill()
            NSColor.white.setFill(); NSBezierPath(roundedRect: NSRect(x: 150, y: 24, width: 180, height: 300), xRadius: 22, yRadius: 22).fill()
            NSColor(hex: 0xD5DCEB).setFill()
            for y in [60, 106, 152] { NSBezierPath(roundedRect: NSRect(x: 172, y: y, width: 136, height: 30), xRadius: 8, yRadius: 8).fill() }
            NSColor(hex: 0x2F6BFF).setFill(); NSBezierPath(roundedRect: NSRect(x: 172, y: 210, width: 136, height: 34), xRadius: 17, yRadius: 17).fill()
            return true
        }
        if let t = i.tiffRepresentation, let b = NSBitmapImageRep(data: t) { try? b.representation(using: .png, properties: [:])?.write(to: u) }
        return u.path
    }()

    static func sampleTeam() -> TeamUpdated {
        let at = Int(Date().timeIntervalSince1970)
        var t: TeamUpdated = decode("""
        {"colleagues": [
          {"id": "mia", "name": "Mia", "role": "Design and front end", "engine": "claude", "color": "coral", "screen": "ask"},
          {"id": "theo", "name": "Theo", "role": "Server and data", "engine": "agy", "model": "gemini-4-neon-high", "color": "blue", "screen": "ask"},
          {"id": "ines", "name": "Ines", "role": "Testing and review", "engine": "codex", "color": "green", "screen": "ask"},
          {"id": "noah", "name": "Noah", "role": "Research and writing", "engine": "claude", "color": "violet", "screen": "ask"},
          {"id": "lena", "name": "Lena", "role": "Apps for phones", "engine": "codex", "color": "amber", "screen": "ask"}],
         "engines": ["claude", "agy", "codex"],
         "models": {"claude": [{"id": "opus", "title": "Opus 5.6"}, {"id": "sonnet", "title": "Sonnet 5.6"}], "agy": [{"id": "gemini-4-neon-high", "title": "Gemini Neon (High)"}], "codex": [{"id": "gpt-6-luna", "title": "GPT-6-Luna"}]},
         "projects": [{"id": "p1", "title": "Contact form for the website", "state": "running", "folder": "website", "progress": 0.5, "members": ["mia", "theo", "ines"]},
           {"id": "p2", "title": "Phone app", "state": "running", "folder": "app", "progress": 0.2, "members": ["noah", "lena"]},
           {"id": "p3", "title": "Price calculator", "state": "merged", "folder": "prices", "progress": 1, "members": ["theo"]}],
         "others": [{"project_id": "p2", "title": "Phone app", "summary": "", "folder": "app", "state": "running", "progress": 0.2, "at": 0, "problems": [], "asks": [],
           "colleagues": [{"id": "noah", "state": "working", "doing": "Reading the old app"}, {"id": "lena", "state": "idle", "doing": ""}],
           "steps": [{"id": "q1", "title": "List every screen", "who": "noah", "status": "working", "note": "", "details": []}, {"id": "q2", "title": "Build the start screen", "who": "lena", "status": "todo", "note": "", "details": []}]}],
         "board": [
          {"id": 5, "who": "ines", "kind": "slides", "title": "What the tests found", "text": "", "link": "", "file": "", "at": \(at - 60),
           "slides": [{"title": "The form works on phone and computer", "points": ["Messages arrive within a second", "The button is large enough for a thumb", "Two tests wait for your answer about the phone number"], "text": "", "image": "", "say": "The form works."},
                      {"title": "Next", "points": [], "text": "One decision from you.", "image": "", "say": ""}]},
          {"id": 4, "who": "mia", "kind": "image", "title": "The form on a phone", "text": "With the blue from your logo. @You is this what you had in mind?", "link": "", "file": "\(samplePicture)", "slides": [], "at": \(at - 300)},
          {"id": 3, "who": "theo", "kind": "link", "title": "How long messages may be kept", "text": "Ninety days is common for contact forms.", "link": "https://example.com/privacy", "file": "", "slides": [], "at": \(at - 1200)},
          {"id": 2, "who": "you", "kind": "text", "title": "Tone", "text": "Friendly and short. No exclamation marks.", "link": "", "file": "", "slides": [], "at": \(at - 4000)}],
         "posts": [
          {"id": 1, "who": "theo", "kind": "progress", "text": "The server keeps each message now. @Mia the address is /contact.", "at": \(at - 900)},
          {"id": 2, "who": "mia", "kind": "chat", "text": "Thanks, I am connecting the form to it.", "at": \(at - 840)},
          {"id": 3, "who": "you", "kind": "chat", "text": "@Mia please use the blue from the logo.", "at": \(at - 400)},
          {"id": 4, "who": "mia", "kind": "chat", "text": "Done. The button and the links use it.", "at": \(at - 340)},
          {"id": 5, "who": "ines", "kind": "error", "text": "Two tests fail because the test data has no phone number.", "at": \(at - 90)}]}
        """)
        t.project = sampleProject()
        return t
    }

    static func sampleProject(ready: Bool = false) -> TeamProject {
        var p: TeamProject = decode("""
        {"project_id": "p1", "title": "Contact form for the website", "summary": "", "folder": "website", "state": "running", "progress": 0.5, "at": 0,
         "colleagues": [
          {"id": "mia", "state": "working", "doing": "Connecting the form to the server"},
          {"id": "theo", "state": "idle", "doing": ""},
          {"id": "ines", "state": "stuck", "doing": "Waits for your answer"}],
         "steps": [
          {"id": "s0", "title": "Design the contact form", "who": "mia", "status": "done", "note": "", "details": []},
          {"id": "s1", "title": "Save each message on the server", "who": "theo", "status": "done", "note": "", "details": []},
          {"id": "s2", "title": "Connect the form", "who": "mia", "status": "working", "note": "",
           "details": [{"text": "Send the form to /contact", "done": true}, {"text": "Show a thank-you message", "done": false}]},
          {"id": "s3", "title": "Test on phone and computer", "who": "ines", "status": "todo", "note": "", "details": []},
          {"id": "s4", "title": "Write a short guide", "who": "theo", "status": "todo", "note": "", "details": []}],
         "problems": [{"id": "x1", "who": "ines", "text": "Two tests fail because the test data has no phone number", "open": true}],
         "asks": [{"id": "a1", "who": "ines", "prompt": "Should the phone number be required?", "options": ["Yes, always", "No, optional"], "kind": "question"}]}
        """)
        guard ready else { return p }
        p.state = "ready"
        p.progress = 1
        p.asks = []
        p.problems = []
        for i in p.steps.indices { p.steps[i].status = "done" }
        for i in p.colleagues.indices { p.colleagues[i].state = "idle" }
        p.changes = decode("""
        {"files": 6, "added": 214, "removed": 12, "names": ["contact.html", "server/messages.py", "tests/test_contact.py"], "patch": "/tmp/x.diff"}
        """)
        return p
    }

    static func sample() -> AppState {
        let s = AppState.shared
        s.drawing = true
        s.keyIsSaved = { _ in true }  // the sample has a working model: no Keychain read, no offer
        s.chatgptSignIn = .missing  // and the Codex CLI is never run for a shot
        s.antigravitySignIn = .missing  // and the Antigravity CLI is never run for a shot
        s.status = .connected
        s.label = .waiting
        s.mode = .background
        let now = Date()
        func step(_ id: String, _ line: String, _ text: String, _ st: Step.Status, _ c: [Double], waited: Double? = nil) -> Step {
            var x = Step(id: id, line: line, text: text, status: st)
            if c.count == 6 { (x.see, x.send, x.think, x.act, x.app, x.check) = (c[0], c[1], c[2], c[3], c[4], c[5]) }
            x.waitedMs = waited
            return x
        }
        var current = TaskRecord(id: "9", title: "Search for Jev", state: "active", started: now.addingTimeInterval(-6), mode: "background")
        current.steps = [
            step("c1", "say \"search for Jev\"", "Heard \"search for Jev\"", .done, [120, 60, 520, 40, 80, 80]),
            step("c2", "click 712 116", "Clicked the search field", .done, [90, 40, 610, 60, 210, 130]),
            step("c3", "type \"Jev\"", "Typed \"Jev\"", .done, [80, 40, 430, 90, 120, 80]),
            step("c4", "click 852 116", "Press Search", .waiting, []),
            step("c5", "done \"Check the results\"", "Check the results", .todo, []),
        ]
        var t1 = TaskRecord(id: "8", title: "Search for Jev", state: "done", started: now.addingTimeInterval(-600), ended: now.addingTimeInterval(-591.6), mode: "background",
                            notes: ["Typed Jev in Directory and pressed Search after the 3 s confirm. One result, Jev Lindqvist."])
        t1.steps = [
            step("a1", "click 712 116", "Clicked the search field", .done, [90, 40, 610, 120, 180, 100]),
            step("a2", "type \"Jev\"", "Typed into the field", .done, [80, 40, 430, 90, 120, 80]),
            step("a3", "click 852 116", "Pressed Search", .done, [90, 40, 410, 3260, 120, 100], waited: 3000),
            step("a4", "check \"Results for Jev\"", "Confirmed one result", .done, [60, 30, 300, 0, 0, 70]),
        ]
        let t2 = TaskRecord(id: "7", title: "Rename the Q4 deck in Finder", state: "done", started: now.addingTimeInterval(-7200), ended: now.addingTimeInterval(-7186), mode: "background")
        let t3 = TaskRecord(id: "6", title: "Find the Kitehouse invoice in Mail", state: "done", started: now.addingTimeInterval(-14400), ended: now.addingTimeInterval(-14378), mode: "dry-run")
        let t4 = TaskRecord(id: "5", title: "Book Thursday 3 pm with Sam", state: "stopped", started: now.addingTimeInterval(-90000), ended: now.addingTimeInterval(-89991), mode: "background")
        s.tasks = [current, t1, t2, t3, t4]
        return s
    }
}

struct VisualEffect: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}
