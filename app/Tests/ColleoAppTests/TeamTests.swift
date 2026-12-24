import AppKit
import ColleoCore
import Foundation
import Testing
@testable import ColleoApp
@testable import ColleoClient

/// The colleagues in the app: news, questions, faces, the note and screens.
@MainActor
@Suite(.serialized) struct TeamTests {
    func ready() -> (AppState, TeamModel) {
        let s = onboardingState()
        s.team.secondsSinceInput = { 0 }
        return (s, s.team)
    }

    @Test func theOldestQuestionStaysUntilAnsweredOrPutAside() {
        let (_, t) = ready()
        t.changed(Shots.sampleTeam())
        #expect(t.pendingAsk?.id == "a1")
        #expect(t.mood("ines") == .stuck && t.mood("mia") == .thinking && t.mood("theo") == .calm)
        t.putAside.insert("a1")
        #expect(t.pendingAsk == nil)
        var next = Shots.sampleTeam()
        next.project?.asks = []
        t.changed(next)
        #expect(t.putAside.isEmpty)  // the same id asked again would show again
    }

    @Test func aQuestionUsesTheChoiceMenuAndGoesWhenItIsAnsweredElsewhere() {
        let (s, t) = ready()
        t.changed(Shots.sampleTeam())
        t.answer(t.pendingAsk!)
        #expect(s.overlay.model.decision?.options.map(\.label) == ["Yes, always", "No, optional"])
        var next = Shots.sampleTeam()
        next.project?.asks = []
        t.changed(next)
        #expect(s.overlay.model.decision == nil)
    }

    @Test func newsQueuesOneAtATimeAndAQuestionIsNoNews() {
        let (_, t) = ready()
        t.arrived(TeamNews(who: "mia", kind: "ask", text: "?"))
        #expect(t.news == nil)
        t.arrived(TeamNews(who: "mia", kind: "done", text: "one"))
        t.arrived(TeamNews(who: "theo", kind: "done", text: "two"))
        #expect(t.news?.text == "one")
    }

    @Test func aSpokenNamePicksTheColleague() {
        let (_, t) = ready()
        t.changed(Shots.sampleTeam())
        #expect(t.spokenTo("Mia, use the blue version") == "mia")
        #expect(t.spokenTo("Hey Theo how is it going") == "theo")
        #expect(t.spokenTo("Use the blue version") == nil)
    }

    @Test func theNoteKeepsTheCurrentStepInViewOnALongPlan() {
        let one = Shots.sampleProject().steps[0]
        let steps = (0..<15).map { i in
            var x = one
            x.id = "\(i)"
            x.status = i < 9 ? "done" : "todo"
            return x
        }
        let w = ProjectNoteView.window(steps)
        #expect(w.shown.count == ProjectNoteView.rows && w.shown.contains { $0.id == "9" } && w.before + w.after + w.shown.count == 15)
        #expect(ProjectNoteView.window(Array(steps.prefix(3))).shown.count == 3)
    }

    @Test func colleaguesAreSetUpOneByOne() {
        let first = TeamSetup.suggestion(taken: [], engines: ["claude", "codex"])
        #expect(first.name == "Mia" && first.engine == "claude")
        let second = TeamSetup.suggestion(taken: [first], engines: ["claude", "codex"])
        #expect(second.name == "Theo" && second.engine == "codex")
        #expect(TeamSetup.hurdle(second, taken: [first]) == nil)
        for bad in ["", "Two words", "everyone", "mia", "9lives", String(repeating: "a", count: 21)] {
            #expect(TeamSetup.hurdle(TeamColleague(name: bad), taken: [first]) != nil, "\(bad)")
        }
    }

    @Test func colleaguesSetUpBeforeTheBrainIsThereAreKept() {
        let (s, t) = ready()
        s.status = .off
        t.hire(TeamColleague(name: "Mia", engine: "claude"))
        #expect(t.drafts.map(\.name) == ["Mia"])
        #expect(TeamModel(state: s).drafts.map(\.name) == ["Mia"])  // also after a relaunch
        t.drafts = []
    }

    @Test func aMessageBecomesABubbleAndOtherNewsGoesToTheIsland() {
        let (_, t) = ready()
        t.changed(Shots.sampleTeam())
        t.arrived(TeamNews(who: "mia", kind: "mention", text: "Mia: Blue?", project: "p1"))
        #expect(t.bubbles.map(\.text) == ["Blue?"] && t.news == nil)
        for i in 0..<4 { t.arrived(TeamNews(who: "mia", kind: "mention", text: "\(i)", project: "p1")) }
        #expect(t.bubbles.map(\.text) == ["1", "2", "3"])
        t.bubbles = []
        t.chatOnScreen = { true }
        t.arrived(TeamNews(who: "mia", kind: "mention", text: "seen in the chat", project: "p1"))
        #expect(t.bubbles.isEmpty)
        t.arrived(TeamNews(who: "noah", kind: "mention", text: "elsewhere", project: "p2"))
        #expect(t.bubbles.count == 1)
    }

    @Test func theIslandFollowsTheProjectThatNeedsTheUser() {
        let (_, t) = ready()
        var now = Shots.sampleTeam()
        now.others[0].asks = now.project!.asks
        now.others[0].asks[0].id = "b1"
        now.project!.asks = []
        t.changed(now)
        #expect(t.pendingAsk?.id == "b1" && t.followed?.id == "p2")
        t.putAside.insert("b1")
        #expect(t.followed?.id == "p1")
    }

    @Test func onlyWhatCameSinceIsNew() {
        let (_, t) = ready()
        var now = Shots.sampleTeam()
        t.changed(now)
        #expect(t.newPosts == 0 && t.newPins == 0)
        var p = now.board[0]
        p.id = 99
        now.board.insert(p, at: 0)
        t.changed(now)
        #expect(t.newPins == 1)
        t.sawBoard()
        #expect(t.newPins == 0)
    }

    @Test func theStageShowsTheChosenElseWhoIsLive() {
        #expect(ShowcaseView.stage(chosen: nil, people: ["a", "b"], live: ["b"], shows: [3]) == "b")
        #expect(ShowcaseView.stage(chosen: nil, people: ["a"], live: [], shows: [3]) == "pin:3")
        #expect(ShowcaseView.stage(chosen: "pin:2", people: ["a"], live: ["a"], shows: [3, 2]) == "pin:2")
        #expect(ShowcaseView.stage(chosen: "gone", people: ["a"], live: [], shows: []) == "a")
        #expect(ShowcaseView.stage(chosen: nil, people: [], live: [], shows: []) == nil)
    }

    @Test func theHeadlineSaysWhatMatters() {
        #expect(DashboardView.headline(underWay: 0, asks: 0, ready: 0) == "Nothing under way")
        #expect(DashboardView.headline(underWay: 1, asks: 1, ready: 0) == "One project, and it needs you")
        #expect(DashboardView.headline(underWay: 3, asks: 1, ready: 1) == "Three projects, one needs you")
        #expect(DashboardView.headline(underWay: 3, asks: 2, ready: 0) == "Three projects, two need you")
        #expect(DashboardView.headline(underWay: 2, asks: 0, ready: 1) == "Two projects, one ready for you")
        #expect(DashboardView.headline(underWay: 12, asks: 0, ready: 0) == "12 projects going well")
    }

    @Test func everyoneStandsOnTheirOwnStep() {
        let p = Shots.sampleTeam().project!
        let s = PlanTrack.stands(p)
        #expect(s.map(\.who) == ["mia", "ines"])  // Theo is free
        #expect(Set(s.map(\.step)).count == s.count)
        #expect(s.first { $0.who == "ines" }?.says == "I need a decision")
        #expect(p.steps[s[0].step].title == "Connect the form")
    }

    @Test func theBarPlansWorkOnlyWhereNobodyWorks() {
        var p = Shots.sampleTeam().project!
        #expect(!TeamBar.plans(p))
        for s in ["new", "stopped"] { p.state = s; #expect(TeamBar.plans(p)) }
        p.state = "merged"  // a merge closes nothing
        #expect(!TeamBar.plans(p) && p.open && !p.underWay)
        #expect(TeamBar.names("ok @mia go", ["Mia"]) && TeamBar.names("@everyone hi", []) && !TeamBar.names("mia", ["Mia"]))
        #expect(AskRow.fits(["Yes, always", "No, optional"]) && !AskRow.fits(["One"]) && !AskRow.fits([String(repeating: "x", count: 30), String(repeating: "y", count: 30)]))
    }

    @Test func aModelIsShownByTheToolsOwnName() {
        let t = TeamModel(state: AppState())
        t.now = Shots.sampleTeam()
        #expect(t.modelName(TeamColleague(name: "Theo", engine: "agy", model: "gemini-4-neon-high")) == "Gemini Neon (High)")
        #expect(t.modelName(TeamColleague(name: "Theo", engine: "agy", model: "")) == "AGY")
        #expect(t.modelName(TeamColleague(name: "Theo", engine: "codex", model: "new-one")) == "New One")
    }

    @Test func theBoardDealsPinsFromLeftToRight() {
        let pins = Shots.sampleTeam().board
        let c = BoardView.columns(pins, 3)
        #expect(c.count == 3 && c.flatMap { $0 }.count == pins.count && c[1].first?.id == pins[1].id)
        #expect(BoardView.columns(pins, 0).count == 1)
    }

    @Test func onlyWebAddressesOfAPinOpen() {
        var p = Shots.sampleTeam().board[2]
        #expect(p.url != nil)
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "colleo://x", ""] { p.link = bad; #expect(p.url == nil) }
    }

    @Test func theMenuHasFiveLinesAndOneMoreWhenSomethingMatters() {
        func does(_ setUp: Bool = true, _ q: String? = nil, _ run: Bool = false, _ pause: Bool = false, _ up: String? = nil) -> [AppDelegate.MenuLine.Does] {
            AppDelegate.menuLines(setUp: setUp, question: q, running: run, paused: pause, update: up).map(\.does)
        }
        let always: [AppDelegate.MenuLine.Does] = [.ask, .call, .team, .settings, .quit]
        #expect(does() == always)
        #expect(does(false, "Ines", true) == [.finishSetup] + always)
        #expect(does(true, "Ines", true, false, "Restart") == [.answer] + always)
        #expect(does(true, nil, true, true) == [.resume] + always)
        #expect(does(true, nil, true) == [.pause] + always)
        #expect(does(true, nil, false, false, "Restart") == [.installUpdate] + always)
        let line = AppDelegate.menuLines(setUp: true, question: nil, running: false, paused: false, update: nil, inCall: true)[1]
        #expect(line.title == "Hang up" && line.does == .call)
    }

    @Test func theCallShortcutIsSavedAndCanBeTurnedOff() throws {
        var c = CompanionSettings()
        #expect(c.call?.keyCode == 8)
        #expect(try JSONDecoder().decode(CompanionSettings.self, from: Data("{}".utf8)).call == c.call)
        c.call = nil
        #expect(try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(c)).call == nil)
        c.call = c.talk  // never the same as another
        #expect(try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(c)).call == nil)
    }

    @Test func screenChoicesAreSavedAndReservedForTheAgents() {
        defer { Displays.reserved = []; Displays.shared = nil }
        let store = UserDefaults(suiteName: "colleo.tests.screens")!
        store.removePersistentDomain(forName: "colleo.tests.screens")
        let m = ScreenModel(defaults: store)
        let two: [ScreenModel.Info] = [.init(id: 91, key: "a", name: "A", frame: .zero), .init(id: 92, key: "b", name: "B", frame: .zero)]
        m.show(two)
        m.set(.mine, for: "b")
        #expect(Displays.reserved == [92] && Displays.shared == 91)
        #expect(ScreenModel(defaults: store).chosen == ["b": .mine])
        m.show([two[1]])  // the other one unplugged
        #expect(Displays.reserved.isEmpty && Displays.shared == 92)
        m.set(.none, for: "b")
        #expect(ScreenModel(defaults: store).chosen.isEmpty)
    }

    @Test func theWalkieShortcutCanBeTurnedOffAndStaysOff() throws {
        var c = CompanionSettings()
        #expect(c.walkie?.keyCode == 17)
        c.walkie = nil
        #expect(try JSONDecoder().decode(CompanionSettings.self, from: JSONEncoder().encode(c)).walkie == nil)
        #expect(try JSONDecoder().decode(CompanionSettings.self, from: Data("{}".utf8)).walkie != nil)
    }
}

/// Capture and the user's own screen.
@MainActor
@Suite(.serialized) struct OwnScreenTests {
    @Test func framesStopWhenTheSharedAppMovesToTheUsersScreen() throws {
        defer { Displays.reserved = [] }
        let one = DisplayGeometry(id: 71, x: 0, y: 0, widthPt: 1000, heightPt: 800, scale: 1)
        let two = DisplayGeometry(id: 72, x: 1000, y: 0, widthPt: 1000, heightPt: 800, scale: 1)
        let c = ScreenCapturer(options: CaptureOptions(), clock: SessionClock()) { _ in }
        c.fullDisplay = one
        c.displays = { [one, two] }
        c.appWindows = { _ in [(x: 1100, y: 100, w: 300, h: 200)] }
        var moves = 0
        c.retarget = { _, _, _ in moves += 1 }
        let id = try #require(ProcessIdentity.of(ProcessInfo.processInfo.processIdentifier))
        Displays.reserved = [72]
        #expect(c.followDisplay(id) && moves == 0)  // held, and never pointed at that screen
        Displays.reserved = []
        #expect(c.followDisplay(id) && moves == 1)
    }
}

extension TeamTests {
    /// The iPad app inside the Mac app: a real web view, the real page, no server.
    @Test func theIPadAppRunsInsideTheMacApp() async throws {
        let (s, t) = ready()
        defer { withExtendedLifetime(s) {} }  // the model only borrows it
        ControlCenter.folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../src/colleo/phone/worker").standardizedFileURL
        defer { ControlCenter.folder = nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("colleo-ipad-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let picture = String(repeating: "a", count: 32) + ".png", secret = dir.appendingPathComponent("secret.txt")
        try Data("x".utf8).write(to: secret)
        try FileManager.default.copyItem(at: #require(ControlCenter.resource("icon.png")), to: dir.appendingPathComponent(picture))

        let c = ControlCenter(team: t)
        defer { c.close() }
        c.page.frame = CGRect(x: 0, y: 0, width: 1194, height: 834)
        func js(_ code: String) async -> String { (try? await c.page.evaluateJavaScript(code)).map { "\($0)" } ?? "" }
        func wait(_ code: String) async -> Bool {
            for _ in 0..<100 { if await js(code) == "1" { return true }; try? await Task.sleep(for: .milliseconds(50)) }
            return false
        }
        #expect(await wait("window.fromMac ? 1 : 0"))
        let hello = """
        {"t": "hello", "id": "sidecar", "mac": true, "inbox": "\(dir.appendingPathComponent("in").path)", "files": {"\(picture)": "\(dir.appendingPathComponent(picture).path)"},
         "docs": {"team": {"projects": [{"id": "p1", "title": "Summer shop", "state": "running", "done": 1, "total": 2, "asks": 0}], "colleagues": [], "desks": [], "asks": []},
                  "project:p1": {"id": "p1", "title": "Summer shop", "state": "running", "members": [], "steps": [], "asks": []}, "chat:p1": [], "mac": {},
                  "board:p1": [{"id": 1, "who": "you", "kind": "image", "title": "Poster", "text": "", "file": "\(picture)", "at": 1}]}}
        """
        c.pass(try JSONDecoder().decode([String: JSONValue].self, from: Data(hello.utf8)))
        #expect(await wait("document.body.innerText.includes('Summer shop') ? 1 : 0"))
        #expect(await wait("[...document.images].some((i) => i.src.includes('/file/') && i.naturalWidth > 0) ? 1 : 0"))

        // Only named files, and no network.
        #expect(c.file(for: URL(string: "colleo://app/file/secret.txt")!) == nil && c.file(for: URL(string: "colleo://app/../secret.txt")!) == nil)
        #expect(await wait("(window.net ??= (fetch('https://example.com').then(() => window.net = 2, () => window.net = 1), 0)) === 1 ? 1 : 0"))

        // A drawing lands in the inbox; a made-up path does not.
        let name = String(repeating: "b", count: 32) + ".png"
        _ = await js("webkit.messageHandlers.colleo.postMessage({t: 'file', name: '../evil.png', data: btoa('no')}); webkit.messageHandlers.colleo.postMessage({t: 'file', name: '\(name)', data: btoa('ink')}); 1")
        let f = dir.appendingPathComponent("in/\(name)")
        for _ in 0..<60 where !FileManager.default.fileExists(atPath: f.path) { try? await Task.sleep(for: .milliseconds(50)) }
        #expect(try Data(contentsOf: f) == Data("ink".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("in").path) == [name])
    }
}
