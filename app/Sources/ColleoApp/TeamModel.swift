import AppKit
import Combine
import ColleoClient
import ColleoCore
import UserNotifications

/// The virtual colleagues in the app. The brain owns the team and its work;
/// this holds what is on screen, the microphone for meetings and the
/// walkie-talkie, voices, and one session per app a colleague works in.
final class TeamModel: ObservableObject {
    struct Walkie: Equatable {
        var who: String?
        var text: String
        var mine: Bool
    }

    final class Desk: ObservableObject, Identifiable {
        let id: String  // the colleague
        let app: String
        let session: ClientSession
        @Published var pid: pid_t?
        @Published var cursor: CGPoint?
        @Published var handsOn = false
        @Published var hidden = false
        init(id: String, app: String, session: ClientSession) {
            self.id = id
            self.app = app
            self.session = session
        }
    }

    private struct Question {
        var id: String
        var prompt: String
        var options: [String]
        var seconds: Double
        var answer: (_ pick: Int?, _ text: String?) -> Void
    }

    /// Words of a colleague for the user, floating until read or answered.
    struct Bubble: Identifiable, Equatable {
        let id = UUID()
        var who: String
        var text: String
        var project: String?
    }

    enum Tab: String, CaseIterable { case progress = "Plan", board = "Board", showcase = "Stage" }

    static let islandKey = "showIsland"
    static let draftsKey = "teamDrafts"
    static let feelKey = "dashboardMotion"
    static let soundsKey = "dashboardSounds"
    static let orderKey = "boardOrder"
    static let bubbleSeconds: Double = 12
    static let awayAfter: Double = 180

    unowned let state: AppState
    @Published var now: TeamUpdated?
    @Published var news: TeamNews?
    @Published var putAside: Set<String> = []
    @Published var facts: [TeamMemory.Fact] = []
    let handsPill = HandsPill()
    @Published var phone: TeamPhone?
    /// The iPad app on a second screen, when it is open.
    var toPage: ((PhoneLocal) -> Void)?
    var reloadPage: (() -> Void)?
    @Published var walkie: Walkie?
    @Published var speaking: String?
    @Published var caption = ""
    @Published var muted = false
    @Published var hearing = false
    @Published var desks: [Desk] = []
    @Published var problem: String?
    @Published var showIsland: Bool { didSet { state.defaults.set(showIsland, forKey: Self.islandKey) } }
    /// How much the dashboard moves.
    @Published var feel: MotionFeel { didSet { state.defaults.set(feel.rawValue, forKey: Self.feelKey) } }
    /// A soft sound when a project is finished or somebody needs the user.
    @Published var teamSounds: Bool { didSet { state.defaults.set(teamSounds, forKey: Self.soundsKey) } }
    var playSound: (String) -> Void = TeamSound.play
    /// How the user arranged each project's board, by the pins' numbers.
    @Published var boardOrder: [String: [Int]] { didSet { state.defaults.set(boardOrder, forKey: Self.orderKey) } }
    /// Asked for, and not yet sent by the brain.
    private var arriving: (key: String, tab: Tab)?
    @Published var bubbles: [Bubble] = []
    /// Colleagues set up before the brain was there; they join once it is.
    @Published var drafts: [TeamColleague] {
        didSet { state.defaults.set(try? JSONEncoder().encode(drafts), forKey: Self.draftsKey) }
    }
    @Published var tab = Tab.progress
    /// Every project at a glance, instead of one project's page.
    @Published var home = true
    /// Set up a project instead of showing one; `editing`: the shown one.
    @Published var creating = false
    @Published var editing = false
    /// What the showcase shows: a colleague's id or "pin:<number>".
    @Published var onStage: String?
    /// The text in the dashboard's bar, so a click elsewhere can start a message.
    @Published var draft = ""
    /// The newest chat and board entries seen, per project.
    @Published private var seenPost: [String: Int] = [:]
    @Published private var seenPin: [String: Int] = [:]
    /// The shown project's chat is on screen.
    var chatOnScreen: () -> Bool = { false }
    /// Open a window by name ("dashboard", "meeting"); set by the app delegate.
    var open: (String) -> Void = { _ in }
    var secondsSinceInput: () -> Double = {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
    }
    var recognizer: OnDeviceRecognizer?  // tests; nil: Apple's, in the language set in Settings
    let voice = ColleagueVoice()

    private var newsQueue: [TeamNews] = []
    private var newsTimer: DispatchWorkItem?
    private var walkieTimer: DispatchWorkItem?
    private var questions: [Question] = []
    private var asked: Question?
    private var recording = Data()
    private var holding = false
    private var gate = UtteranceGate()
    private var meetingMic = false
    private var awayTimer: Timer?
    private var wasAway = false
    private var promptWatch: AnyCancellable?
    private var settingsWatch: AnyCancellable?
    private var settingsSent: [JSONValue] = []

    init(state: AppState) {
        self.state = state
        showIsland = state.defaults.object(forKey: Self.islandKey) as? Bool ?? true
        feel = state.defaults.string(forKey: Self.feelKey).flatMap(MotionFeel.init) ?? .showy
        teamSounds = state.defaults.bool(forKey: Self.soundsKey)
        let store = state.defaults
        screenYes = ScreenYes(always: Set(store.stringArray(forKey: ScreenYes.key) ?? [])) { store.set($0.sorted(), forKey: ScreenYes.key) }
        boardOrder = state.defaults.dictionary(forKey: Self.orderKey) as? [String: [Int]] ?? [:]
        drafts = state.defaults.data(forKey: Self.draftsKey).flatMap { try? JSONDecoder().decode([TeamColleague].self, from: $0) } ?? []
        voice.speaking = { [weak self] line in
            self?.speaking = line?.who
            if let line { self?.caption = line.text }
        }
    }

    // MARK: What there is

    var project: TeamProject? { now?.project }
    var colleagues: [TeamColleague] { now?.colleagues ?? [] }
    var underWay: [TeamProject] { now?.underWay ?? [] }
    /// The coding tools on this Mac: what the brain found, else what the app did.
    var engines: [String] {
        if let e = now?.engines { return e }
        let key: [AgentCLI: String] = [.claude: "claude", .antigravity: "agy", .codex: "codex"]
        return [AgentCLI.claude, .antigravity, .codex].filter { ToolSetup.need(state.agentAccounts[$0]) == .nothing }.compactMap { key[$0] }
    }
    /// Of those, the ones that are signed in as well.
    var readyEngines: [String] {
        let tool: [String: AgentCLI] = ["claude": .claude, "agy": .antigravity, "codex": .codex]
        guard !state.agentAccounts.isEmpty else { return engines }
        return ["claude", "agy", "codex"].filter { ToolSetup.need(state.agentAccounts[tool[$0]!]) == .nothing }
    }
    /// The project the island and the note follow: the one with a question or
    /// news, else the shown one, else any other under way.
    var followed: TeamProject? {
        let key = pendingAsk.flatMap { a in underWay.first { $0.asks.contains(a) }?.id } ?? news?.project
        return underWay.first { $0.id == key } ?? underWay.first
    }
    /// Who can be named in the shown project's chat.
    var members: [TeamColleague] {
        guard let p = project else { return colleagues }
        let ids = Set(p.colleagues.map(\.id))
        return colleagues.filter { ids.contains($0.key) }
    }
    func desk(of id: String, in p: TeamProject?) -> TeamProject.Desk? { p?.colleagues.first { $0.id == id } }
    func colleague(_ id: String?) -> TeamColleague? { now?.colleague(id) }
    func name(_ id: String) -> String { now?.name(id) ?? "Colleo" }

    // MARK: Tools and models

    func models(of engine: String?) -> [TeamUpdated.Model] { now?.models?[engine ?? ""] ?? [] }
    /// "Gemini Neon (High)", or the tool's name while it chooses itself.
    func modelName(_ c: TeamColleague) -> String {
        modelName(c.engine, c.model)
    }
    func modelName(_ engine: String?, _ model: String?) -> String {
        guard let m = model, !m.isEmpty else { return TeamPane.engineName(engine ?? "") }
        return models(of: engine).first { $0.id == m }?.title ?? ModelFamily.readable(m)
    }
    /// Who does one step, and with what; an empty tool is the colleague's own. It holds at once.
    func assign(_ s: TeamProject.Step, in project: String, to who: String, _ engine: String, _ model: String) {
        guard let c = colleague(who), who != s.who || engine != s.engine ?? "" || model != s.model ?? "" else { return }
        send(TeamCommand("step.assign", id: s.id, colleague: TeamColleague(id: who, name: c.name, engine: engine, model: model), project: project))
    }
    /// It holds at once, also in the middle of a step.
    func work(_ c: TeamColleague, with engine: String, _ model: String) {
        guard engine != c.engine || model != c.model ?? "" else { return }
        send(TeamCommand("colleague.save", colleague: TeamColleague(id: c.id, name: c.name, engine: engine, model: model)))
    }
    /// The question the island holds: the oldest one not put aside.
    var pendingAsk: TeamProject.Ask? { underWay.lazy.flatMap(\.asks).first { !self.putAside.contains($0.id) } }

    func mood(_ id: String) -> ColleagueOrb.Mood {
        if speaking == id { return .talking }
        let all = underWay
        if all.contains(where: { $0.asks.contains { $0.who == id } }) { return .stuck }
        let states = all.compactMap { desk(of: id, in: $0)?.state }
        return states.contains("stuck") ? .stuck : states.contains("working") ? .thinking : .calm
    }

    // MARK: Several projects

    /// Show a project's page; looking never starts or stops work.
    func show(_ key: String?, _ tab: Tab = .progress) {
        arriving = nil
        if let key, key != project?.id {
            send(TeamCommand("open", id: key))
            // Its page opens once it is here, so the page never shows another project first.
            if problem == nil { arriving = (key, tab) }
        }
        if arriving == nil { turn(to: tab) }
        open("dashboard")
    }

    private func turn(to tab: Tab) {
        self.tab = tab
        creating = false
        editing = false
        home = false
        onStage = nil
    }

    func opened(_ n: TeamNews) {
        show(n.project, n.kind == "present" ? .showcase : .progress)
    }

    /// The chat has its own window, so it can stay open next to anything.
    func showChat(_ key: String? = nil) {
        if let key, key != project?.id { send(TeamCommand("open", id: key)) }
        open("chat")
    }

    var newPosts: Int { unread(now?.posts.filter { $0.who != "you" }.map(\.id), seenPost) }
    var newPins: Int { unread(now?.board.filter { $0.who != "you" }.map(\.id), seenPin) }
    private func unread(_ ids: [Int]?, _ seen: [String: Int]) -> Int {
        guard let ids, let last = project.flatMap({ seen[$0.id] }) else { return 0 }
        return ids.filter { $0 > last }.count
    }
    func sawChat() { if let p = project, let id = now?.posts.last?.id, seenPost[p.id] != id { seenPost[p.id] = id } }
    func sawBoard() { if let p = project { let id = now?.board.first?.id ?? 0; if seenPin[p.id] != id { seenPin[p.id] = id } } }

    /// Begin a message to someone.
    func mention(_ name: String, about: String? = nil) {
        draft = (draft.isEmpty ? "" : draft.trimmingCharacters(in: .whitespaces) + " ") + "@\(name) " + (about.map { "about “\($0)”: " } ?? "")
    }

    /// A new colleague: at once when the brain is there, else as soon as it is.
    func hire(_ c: TeamColleague) {
        if now != nil, state.status == .connected { send(TeamCommand("colleague.save", colleague: c)) } else { drafts.append(c) }
    }

    func send(_ c: TeamCommand) {
        problem = nil
        guard let s = state.session, state.status == .connected else {
            problem = "Colleo is not connected yet. Try again in a moment."
            state.connect()
            return
        }
        screenYes.note(c, asks: underWay.flatMap(\.asks))
        if c.action == "decide", let text = c.text, underWay.contains(where: { $0.asks.contains { $0.id == c.id && Self.letsAct($0, text) } }) {
            s.resumeInput()  // the user wants it to happen, also after an earlier Stop
        }
        s.team(c)
    }
    /// Who may use the front screen, as the user said here.
    private(set) var screenYes: ScreenYes
    var screenAllowedHere: Bool { screenYes.allows(now?.screen) }
    /// The answer gives a colleague the screen now: not "later", not "no".
    static func letsAct(_ a: TeamProject.Ask, _ answer: String) -> Bool { a.kind == "screen" && a.options.prefix(2).contains(answer) }

    // MARK: From the brain

    func wire(_ s: ClientSession) {
        s.events.team = { [weak self] t in self?.changed(t) }
        s.events.teamNews = { [weak self] n in self?.arrived(n) }
        s.events.teamVoice = { [weak self] v in self?.say(v) }
        s.events.teamDesk = { [weak self] d in self?.desk(d) }
        s.events.teamMemory = { [weak self] m in self?.facts = m.facts }
        s.events.teamPhone = { [weak self] p in
            guard let self else { return }
            if let ai = p.ai, ColleoAI.warn(before: self.phone?.ai?.left, now: ai.left) {
                self.banner("Included AI", ColleoAI.summary(left: ai.left, next: ai.next) { $0.formatted(.dateTime.locale(Words.shared.locale).day().month()) }
                    + (ai.left <= 0 ? " Until then, choose your ChatGPT plan or your own key in Settings." : ""))
            }
            // Without a connection nothing is known about the account: keep what was.
            if p.ai != nil || p.state != "on" || p.hosted != true {
                ColleoAI.ready = p.ai != nil
                UserDefaults.standard.set(p.ai != nil, forKey: ColleoAI.setting)
            }
            self.phone = p
        }
        s.events.phoneLocal = { [weak self] m in self?.toPage?(m) }
        s.events.hands = { [weak self, weak s] name in MainActor.assumeIsolated { self?.handsPill.show(name) { s?.stopHands() } } }
        s.events.setting = { [weak self] v in self?.state.applyFromPhone(v) }
        s.events.ownAnswer = { [weak self] id, text in self?.answered(id, text) ?? false }
        s.events.pickFolder = { prompt, answer in Self.pickFolder(prompt, answer) }
    }

    /// A paired phone shows and changes some settings: it always has the current ones.
    func sendSettings(always: Bool = false) {
        if settingsWatch == nil {
            settingsWatch = state.objectWillChange.merge(with: objectWillChange)
                .debounce(for: .milliseconds(400), scheduler: DispatchQueue.main).sink { [weak self] _ in self?.sendSettings() }
        }
        guard let s = state.session, state.status == .connected else { return }
        let items = state.settingsForPhone
        guard always || items != settingsSent else { return }
        settingsSent = items
        s.settings(items)
    }

    func connected(_ s: ClientSession) {
        s.team(TeamCommand("memory", ok: state.companion.memoryEnabled))
        sendSettings(always: true)
        reloadPage?()
    }

    func lost() {
        desks.forEach { $0.session.close() }
        desks = []
        stopMeetingMic()
        voice.stop()
    }

    func changed(_ t: TeamUpdated) {
        let before = now
        screenYes.screen(t.screen)
        now = t
        if let a = arriving, t.project?.id == a.key { arriving = nil; turn(to: a.tab) }
        if teamSounds, let s = TeamSound.name(for: TeamHappening.between(before, t)) { playSound(s) }
        for p in [t.project].compactMap({ $0 }) where seenPost[p.id] == nil {  // what was there before is not new
            seenPost[p.id] = t.posts.last?.id ?? 0
            seenPin[p.id] = t.board.first?.id ?? 0
        }
        if !drafts.isEmpty, state.session != nil, state.status == .connected {
            let known = Set(t.colleagues.map { $0.name.lowercased() }), waiting = drafts
            drafts = []
            waiting.filter { !known.contains($0.name.lowercased()) }.forEach { send(TeamCommand("colleague.save", colleague: $0)) }
        }
        let live = Set(t.underWay.flatMap(\.asks).map(\.id))
        putAside.formIntersection(live)
        // Answered elsewhere, or no longer needed: the menu goes.
        if let a = asked, a.id.hasPrefix("team:"), !live.contains(String(a.id.dropFirst(5))) { withdraw(a.id) }
        if t.meeting != nil, before?.meeting == nil {
            caption = ""
            open("meeting")
            startMeetingMic()
        } else if t.meeting?.state != "live" {
            stopMeetingMic()
        }
        watchAway(!t.underWay.isEmpty)
    }

    static func pickFolder(_ prompt: String, _ answer: @escaping (String?) -> Void) {
        let p = NSOpenPanel()
        p.message = prompt
        p.prompt = "Use this folder"
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        p.canChooseFiles = false
        p.level = .modalPanel
        NSApp.activate(ignoringOtherApps: true)
        p.begin { r in answer(r == .OK ? p.url?.path : nil) }
    }

    // MARK: News: the island first, a notification when nobody would see it

    func arrived(_ n: TeamNews) {
        let away = secondsSinceInput() > Self.awayAfter
        if away || !showIsland { notify(n) }
        guard n.kind != "ask" else { return }  // the question itself stays in the island
        if n.kind == "mention" {  // a message, not news: a bubble, unless the chat is in front of them
            if !(chatOnScreen() && n.project == project?.id) { bubble(n) }
            return
        }
        newsQueue.append(n)
        if news == nil { nextNews() }
    }

    private func bubble(_ n: TeamNews) {
        let own = name(n.who) + ": "
        let b = Bubble(who: n.who, text: n.text.hasPrefix(own) ? String(n.text.dropFirst(own.count)) : n.text, project: n.project)
        bubbles = Array((bubbles + [b]).suffix(3))
        fade(b.id)
    }

    /// A bubble leaves by itself, but not while the pointer or an answer is on it.
    var held: Set<UUID> = []
    func fade(_ id: UUID) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.bubbleSeconds) { [weak self] in
            guard let self, self.bubbles.contains(where: { $0.id == id }) else { return }
            if self.held.contains(id) { self.fade(id) } else { self.dismiss(id) }
        }
    }
    func dismiss(_ id: UUID) {
        held.remove(id)
        bubbles.removeAll { $0.id == id }
    }
    func reply(_ b: Bubble, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        send(TeamCommand("say", text: "@\(name(b.who)) \(t)", project: b.project))
        if problem == nil { dismiss(b.id) }
    }

    private func nextNews() {
        newsTimer?.cancel()
        news = newsQueue.isEmpty ? nil : newsQueue.removeFirst()
        guard news != nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.nextNews() }
        newsTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    private func notify(_ n: TeamNews) {
        banner(n.kind == "ask" ? "Your team needs you" : n.kind == "error" ? "A problem in your project" : "Your team", n.text,
               sound: n.kind == "ask" || n.kind == "ready")
    }

    private func banner(_ title: String, _ text: String, sound: Bool = false) {
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundlePath.hasSuffix(".app") else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { ok, _ in
            guard ok else { return }
            let c = UNMutableNotificationContent()
            c.title = tr(title)
            c.body = tr(text)
            if sound { c.sound = .default }
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }

    // MARK: Away

    private func watchAway(_ on: Bool) {
        if !on { awayTimer?.invalidate(); awayTimer = nil; wasAway = false; return }
        guard awayTimer == nil else { return }
        awayTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.checkAway() }
    }

    func checkAway() {
        let away = secondsSinceInput() > Self.awayAfter
        if away, !wasAway { send(TeamCommand("away")) }
        wasAway = away
    }

    // MARK: Questions in the big choice menu

    func answer(_ a: TeamProject.Ask) {
        let text = "\(a.prompt)"
        put(Question(id: "team:\(a.id)", prompt: text, options: a.options, seconds: 600) { [weak self] _, words in
            guard let self else { return }
            if let words { self.send(TeamCommand("decide", id: a.id, text: words)) } else { self.putAside.insert(a.id) }
        })
    }

    private func put(_ q: Question) {
        guard asked?.id != q.id, !questions.contains(where: { $0.id == q.id }) else { return }
        questions.append(q)
        nextQuestion()
    }

    private func nextQuestion() {
        let m = state.overlay.model
        guard asked == nil, !questions.isEmpty else { return }
        guard m.confirm == nil, m.decision == nil, m.clarify == nil else {
            // Colleo's own question goes first.
            promptWatch = m.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
                guard let self, m.confirm == nil, m.decision == nil, m.clarify == nil else { return }
                self.promptWatch = nil
                self.nextQuestion()
            }
            return
        }
        let q = questions.removeFirst()
        asked = q
        if q.options.count >= 2 {
            m.requestDecision(id: q.id, prompt: q.prompt, options: q.options, countdown: q.seconds)
        } else {
            m.requestClarify(id: q.id, prompt: q.prompt, countdown: q.seconds)
        }
    }

    private func answered(_ id: String, _ text: String?) -> Bool {
        guard let q = asked, q.id == id else { return false }
        asked = nil
        let pick = text.flatMap { t in q.options.firstIndex(of: t).map { $0 + 1 } }
        q.answer(pick, text)
        if state.overlay.model.state == .waiting { state.overlay.model.set(state: .idle) }
        DispatchQueue.main.async { [weak self] in self?.nextQuestion() }
        return true
    }

    private func withdraw(_ id: String) {
        guard var q = asked, q.id == id else { return }
        q.answer = { _, _ in }
        asked = q
        let m = state.overlay.model
        if m.decision?.id == id { m.answerDecision(nil) }
        if m.clarify?.id == id { m.answerClarify(nil, source: .program) }
    }

    // MARK: One session per app a colleague works in

    private func desk(_ d: TeamDesk) {
        if let old = desks.first(where: { $0.id == d.who }) {
            guard !d.open || old.app.caseInsensitiveCompare(d.app) != .orderedSame else { return }
            old.session.close()
            desks.removeAll { $0.id == d.who }
        }
        guard d.open, let main = state.session, main.config.mode == .background else { return }
        var cfg = main.config
        cfg.captureMode = .app
        cfg.targetApp = d.app
        cfg.colleague = d.who
        cfg.team = false
        cfg.workPlans = false
        cfg.speech = nil
        cfg.speakLive = false
        cfg.sendsMicrophone = false
        cfg.flyToTargets = false
        let s = ClientSession(config: cfg)
        let desk = Desk(id: d.who, app: d.app, session: s)
        s.events.askElsewhere = { [weak self] prompt, options, seconds, answer in
            guard let self else { return answer(nil) }
            self.put(Question(id: "desk:\(UUID().uuidString)", prompt: "\(self.name(d.who)): \(prompt)", options: options, seconds: seconds) { pick, _ in answer(pick) })
        }
        s.events.commandDone = { [weak desk] _, out in
            guard let desk else { return }
            if let pid = desk.session.workingPID, pid != desk.pid { desk.pid = pid }
            if let c = out.cursor { desk.cursor = c }
        }
        s.events.disconnected = { [weak self, weak s] _ in
            self?.desks.removeAll { $0.session === s }
        }
        s.events.log = { NSLog("Colleo (%@): %@", d.app, $0) }
        desks.append(desk)
        s.start()
    }

    func takeOver(_ d: Desk) {
        guard let pid = d.pid, let app = NSRunningApplication(processIdentifier: pid) else { return }
        d.handsOn = true
        d.session.pauseTask()
        if app.isHidden { app.unhide() }
        app.activate()
    }

    func handBack(_ d: Desk) {
        d.handsOn = false
        d.session.resumeTask()
    }

    // MARK: Voices

    private func say(_ v: TeamVoice) {
        let seat = colleagues.firstIndex { $0.id == v.who } ?? 0
        voice.say(v.text, who: v.who, voice: colleague(v.who)?.voice, seat: seat)
        if v.kind == "walkie" { show(Walkie(who: v.who, text: v.text, mine: false), for: max(5, Double(v.text.count) / 13)) }
    }

    private func show(_ w: Walkie, for seconds: Double?) {
        walkieTimer?.cancel()
        walkie = w
        guard let seconds else { return }
        let work = DispatchWorkItem { [weak self] in self?.walkie = nil }
        walkieTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: Walkie-talkie: hold, speak, let go

    func startWalkie() {
        guard !holding, !state.listening, !state.live, !meetingMic else { return }
        guard project != nil else {
            state.showProblem("There is no project yet. Give your team some work first, then talk to them here.")
            return
        }
        voice.stop()
        recording = Data()
        guard openMic({ [weak self] c in
            guard let self, self.holding, self.recording.count < SpeechFallback.maxBytes else { return }
            self.recording.append(c)
        }) else { return }
        holding = true
        show(Walkie(who: nil, text: "Say a name, then your message", mine: true), for: nil)
    }

    func stopWalkie() {
        guard holding else { return }
        holding = false
        state.mic.stop()
        let pcm = recording
        recording = Data()
        guard pcm.count > 24_000 / 2 else { walkie = nil; return }  // a tap, not words
        hear(pcm) { [weak self] text in
            guard let self else { return }
            guard let text else { return self.show(Walkie(who: nil, text: "I could not hear that", mine: true), for: 3) }
            self.show(Walkie(who: self.spokenTo(text), text: text, mine: true), for: 20)
            self.send(TeamCommand("walkie", text: text))
        }
    }

    func spokenTo(_ text: String) -> String? {
        let first = text.split(whereSeparator: { !$0.isLetter && $0 != "-" }).prefix(2).map { $0.lowercased() }
        return colleagues.first { first.contains($0.name.lowercased()) }?.id
    }

    private func openMic(_ chunk: @escaping (Data) -> Void) -> Bool {
        if let p = state.checkReadiness(for: .spoken) {
            state.notify(CompanionNotice(short: p.short, full: p.full), state: .error)
            return false
        }
        state.mic.deviceID = state.chosenMicrophone
        state.mic.onLevel = { [weak self] lv in DispatchQueue.main.async { self?.state.overlay.model.setMicLevel(lv) } }
        state.mic.onChunk = { c in DispatchQueue.main.async { chunk(c) } }
        do { try state.mic.start(); return true } catch {
            state.showProblem("The microphone is not available.")
            return false
        }
    }

    /// Speech to text on this Mac only.
    private func hear(_ pcm: Data, _ done: @escaping (String?) -> Void) {
        let r = recognizer ?? AppleOnDeviceSpeech(detect: state.voiceLanguage.isEmpty), locale = SpeechFallback.locale(voiceLanguage: state.voiceLanguage)
        Task {
            var text: String?
            if r.supportsOnDevice(locale), await r.authorize() { text = try? await r.transcribe(pcm, locale: locale) }
            let heard = text?.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { done(heard?.isEmpty == false ? heard : nil) }
        }
    }

    // MARK: Meeting: the microphone stays open while nobody else speaks

    private func startMeetingMic() {
        guard !meetingMic else { return }
        if state.live { state.setLive(false) }
        gate.reset()
        meetingMic = openMic { [weak self] c in self?.meetingHeard(c) }
    }

    private func stopMeetingMic() {
        guard meetingMic else { return }
        meetingMic = false
        hearing = false
        state.mic.stop()
    }

    private func meetingHeard(_ pcm: Data) {
        guard meetingMic else { return }
        // Their own voices from the loudspeaker are not the user's words.
        guard !muted, !voice.busy, now?.meeting?.speaking == nil else {
            gate.reset()
            if hearing { hearing = false }
            return
        }
        let said = gate.feed(pcm)
        if hearing != gate.speaking { hearing = gate.speaking }
        guard let said else { return }
        hear(said) { [weak self] text in if let text { self?.sayInMeeting(text) } }
    }

    func sayInMeeting(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        caption = "You: \(t)"
        send(TeamCommand("meeting.say", text: t))
    }
}
