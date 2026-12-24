import AppKit
import AVFoundation
import Combine
import ColleoClient
import ColleoCore
import Security

/// One executed line and its six clocks (ms), for the popover and History.
struct Step: Identifiable, Codable, Equatable {
    enum Status: String, Codable { case done, active, waiting, todo, failed }
    var id: String  // cmd_id
    var line: String
    var text: String  // plain words: "Typed \"Jev\""
    var status: Status
    var ok = true
    var via = ""
    var error: String?
    var see: Double?, send: Double?, think: Double?, act: Double?, app: Double?, check: Double?
    var waitedMs: Double?  // confirmation wait inside Act
    var totalMs: Double { [see, send, think, act, app, check].compactMap { $0 }.reduce(0, +) }
}

struct TaskRecord: Identifiable, Codable, Equatable {
    /// A UUID the app assigns when it first sees the task. Older history.json
    /// records kept the brain's task id here; they still load.
    var id: String
    /// "<brain session>/<task id>": the brain numbers tasks from 1 in every
    /// session, so the raw task id is not unique. Nil in older records.
    var run: String?
    var title: String
    var state: String  // active | queued | done | stopped
    var started: Date
    var ended: Date?
    var mode: String
    var notes: [String] = []
    var steps: [Step] = []
    var duration: Double { (ended ?? Date()).timeIntervalSince(started) }
    var landed: Bool { state == "done" }
}

/// A request waiting for the brain. A string literal is a typed request.
struct PendingText: Equatable, ExpressibleByStringLiteral {
    var text: String
    var replay = false
    init(text: String, replay: Bool = false) {
        self.text = text
        self.replay = replay
    }
    init(stringLiteral value: String) { self.init(text: value) }
}

/// History bookkeeping: brain events land on the record of their own run.
enum TaskBook {
    static func run(session: String?, task: String) -> String { "\(session ?? "")/\(task)" }

    /// Applies a task update; a task first seen gets a new record (fresh
    /// UUID, start time and mode) even when an older run had the same task id.
    static func update(_ t: TaskUpdated, session: String?, mode: String, in tasks: inout [TaskRecord], now: Date = Date()) {
        let key = run(session: session, task: t.task_id)
        if let i = tasks.firstIndex(where: { $0.run == key }) {
            tasks[i].state = t.state
            tasks[i].title = t.title
            if let n = t.notes { tasks[i].notes = n }
            if t.state == "done" || t.state == "stopped" { tasks[i].ended = tasks[i].ended ?? now }
        } else {
            let ended: Date? = t.state == "done" || t.state == "stopped" ? now : nil
            tasks.insert(TaskRecord(id: UUID().uuidString, run: key, title: t.title, state: t.state, started: now, ended: ended,
                                    mode: mode, notes: t.notes ?? []), at: 0)
        }
        tasks = retainingHistory(tasks, session: session)
    }

    /// Keep the newest 200 finished records and this session's unfinished
    /// runs. An unfinished record of an earlier session (the app or the brain
    /// quit mid-task) never finishes, so it counts toward the 200 like a
    /// finished one instead of staying forever.
    static func retainingHistory(_ tasks: [TaskRecord], session: String?) -> [TaskRecord] {
        let prefix = run(session: session, task: "")
        var kept = 0
        return tasks.filter { task in
            if task.state == "active" || task.state == "queued", task.run?.hasPrefix(prefix) ?? false { return true }
            kept += 1
            return kept <= 200
        }
    }

    /// The active task of this session (never a stale record from history).
    static func activeIndex(session: String?, in tasks: [TaskRecord]) -> Int? {
        let prefix = run(session: session, task: "")
        return tasks.firstIndex { $0.state == "active" && ($0.run?.hasPrefix(prefix) ?? false) }
    }

    /// Records a finished command as a step of the active task, matching
    /// command ids within that record only.
    static func record(_ step: Step, session: String?, in tasks: inout [TaskRecord]) {
        guard let i = activeIndex(session: session, in: tasks) else { return }
        if let j = tasks[i].steps.firstIndex(where: { $0.id == step.id }) { tasks[i].steps[j] = step } else { tasks[i].steps.append(step) }
    }

    /// The step a clock report belongs to: command ids restart with each
    /// brain session, so only this session's records are searched.
    static func stepIndex(cmd: String, session: String?, in tasks: [TaskRecord]) -> (Int, Int)? {
        let prefix = run(session: session, task: "")
        for i in tasks.indices where tasks[i].run?.hasPrefix(prefix) ?? false {
            if let j = tasks[i].steps.firstIndex(where: { $0.id == cmd }) { return (i, j) }
        }
        return nil
    }
}

enum ConnectionStatus: Equatable { case off, connecting, connected, unreachable(String) }

/// The brain uses Listening between tasks even when the client microphone is closed.
struct MenuBarActivity {
    let label: BuddyState
    let microphoneOpen: Bool

    var displayLabel: BuddyState {
        guard label == .idle || label == .listening else { return label }
        return microphoneOpen ? .listening : .idle
    }

    var isActive: Bool {
        microphoneOpen || label == .thinking || label == .working || label == .waiting
    }
}

/// App-wide state. Settings persist in UserDefaults, history in Application
/// Support, API keys in the Keychain (never in files).
final class AppState: ObservableObject {
    /// Where settings persist. `--self-test` swaps in a throwaway suite before
    /// `shared` is first touched, so a test never changes the user's settings.
    /// Only the app's entry points set it. Tests pass their own store to
    /// `init(store:)` instead: tests run in parallel, and one that swapped this
    /// global changed the settings another test's AppState read.
    static var store = UserDefaults.standard
    /// Where task memory lives; `--self-test` points it at its own folder.
    static var memoryDirectory = MemoryStore.defaultDirectory
    static let shared = AppState(memory: MemoryStore(directory: memoryDirectory))

    @Published var mode: InputMode {
        didSet {
            defaults.set(mode.rawValue, forKey: "mode")
            if mode != oldValue, let active = session {
                active.close()
                session = nil
                status = .off
                cancelFirstLook("Stopped: the mode changed.")
                // Come back at once in the new mode: the phone, colleagues and
                // other tools send requests too, and an open mic would stream
                // to nothing. The first look starts its own session.
                if live || disclosureAccepted { connect() }
            }
        }
    }
    @Published var brainURL: String { didSet { defaults.set(brainURL, forKey: "brainURL") } }
    @Published var provider: String {
        didSet {
            defaults.set(provider, forKey: "provider")
            if !pickingFirstModel { providerPickedForMe = false }  // the user chose: never picked again
        }
    }
    @Published var model: String {
        didSet {
            defaults.set(model, forKey: "model")
            if !pickingFirstModel { providerPickedForMe = false }  // a typed model is kept at the next launch too
        }
    }
    /// The provider came from `ModelChoice.firstWorking`, not from the user,
    /// so a better one found later (a Codex sign-in, a pulled Ollama model)
    /// may replace it. Any choice the user makes clears it.
    var providerPickedForMe: Bool {
        get { defaults.object(forKey: "providerPickedForMe") as? Bool ?? false }
        set { defaults.set(newValue, forKey: "providerPickedForMe") }
    }
    var pickingFirstModel = false
    @Published var driveConsent: Bool { didSet { defaults.set(driveConsent, forKey: "driveConsent"); if !driveConsent && mode == .drive { mode = .background } } }
    /// The user picked how Colleo works, in setup or Settings. Picking Drive is
    /// the consent to use the real pointer; there is no second switch to find.
    func chooseMode(_ m: InputMode) {
        if m == .drive && !driveConsent { driveConsent = true }
        if mode != m { mode = m }
    }
    /// Ask before sending, deleting, paying or entering credentials (default
    /// on). Off: Colleo asks only before quitting an app or closing a window
    /// or tab. Sent to the brain in session.create.
    @Published var confirmRisky: Bool { didSet { defaults.set(confirmRisky, forKey: "confirmRisky"); captureChanged(oldValue != confirmRisky) } }
    /// Seconds a question stays open; no answer means no.
    static func answerTime(_ s: Int) -> Int { min(120, max(30, s)) }
    @Published var countdown: Int {
        didSet {
            let clamped = Self.answerTime(countdown)
            if clamped != countdown {
                countdown = clamped
                return
            }
            defaults.set(countdown, forKey: "answerTime")
            session?.confirmCountdown = Double(countdown)
        }
    }
    /// The safety check asks the model on this Mac (StepJudge); off: word rules only, for a slower Mac.
    @Published var smartSafety: Bool { didSet { defaults.set(smartSafety, forKey: "smartSafety"); captureChanged(oldValue != smartSafety) } }
    @Published var showBuddy: Bool { didSet { defaults.set(showBuddy, forKey: "showBuddy"); overlay.model.visible = showBuddy } }
    @Published var followCursor: Bool { didSet { defaults.set(followCursor, forKey: "followCursor"); overlay.model.followPointer = followCursor } }
    /// Return focus to the app you were working in when submitting a typed command from the command box.
    @Published var dismissOnSubmit: Bool { didSet { defaults.set(dismissOnSubmit, forKey: "dismissOnSubmit") } }
    /// Incremented whenever the command box opens so the text field focuses immediately for typing.
    @Published var focusRequestID = 0
    /// Name of the app that was active right before the command box opened.
    @Published var targetAppContext: String?
    /// Closes the transient command box and restores focus to the previous app (wired by AppDelegate).
    var onDismissCommandBox: (() -> Void)?
    @Published var speed: Double { didSet { defaults.set(speed, forKey: "speed") } }
    @Published var letModelSeeColleo: Bool { didSet { defaults.set(letModelSeeColleo, forKey: "seeColleo") } }
    /// Drawings (Settings > General): the model may draw on screen, sees its
    /// own drawings in the frames (on by default, so it can check them), and
    /// the companion glides at this speed.
    @Published var drawingOn: Bool {
        didSet { defaults.set(drawingOn, forKey: "drawingOn"); overlay.drawing.store.setPaused(!drawingOn) }
    }
    @Published var drawingsVisible: Bool {
        didSet {
            defaults.set(drawingsVisible, forKey: "drawingsVisible")
            overlay.drawing.setVisibleToModel(drawingsVisible)
            captureChanged(oldValue != drawingsVisible)
        }
    }
    @Published var cursorSpeed: Theme.Buddy.Speed {
        didSet { defaults.set(cursorSpeed.rawValue, forKey: "cursorSpeed"); Theme.Buddy.speed = cursorSpeed }
    }
    @Published var onboarded: Bool { didSet { defaults.set(onboarded, forKey: "onboarded") } }
    /// `screen` (default): the whole display goes to the model. `app`: Private
    /// mode, only `privateApp`'s windows.
    @Published var captureMode: CaptureMode { didSet { defaults.set(captureMode.rawValue, forKey: "captureMode"); captureChanged(oldValue != captureMode) } }
    @Published var privateApp: String { didSet { defaults.set(privateApp, forKey: "privateApp"); captureChanged(oldValue != privateApp && captureMode == .app) } }
    /// The companies the user accepted in the disclosure (what Colleo
    /// sends, and to whom). Stored as a set, so turning Live on or switching
    /// the model to a company not in it asks again before any frame or audio
    /// goes there.
    @Published var consent: Disclosure.Consent {
        didSet { defaults.set(consent.stored, forKey: "disclosureRecipients") }
    }
    /// Live was asked for, but its company is not accepted yet: the
    /// disclosure names it, and accepting turns Live on.
    @Published var wantsLive = false
    /// Who receives data right now (with the Live model while Live is on or asked for).
    var shownRecipients: [String] { recipients(includeLive: live || wantsLive) }
    /// Accepted, and the acceptance covers everyone who would receive data now.
    /// No frame is sent before this (connect() waits for it).
    var disclosureAccepted: Bool { consent.covers(shownRecipients) }
    /// Set when something wanted to connect before the disclosure was accepted.
    @Published var needsDisclosure = false
    /// Shows the disclosure window (set by the app delegate).
    var showDisclosure: () -> Void = {}

    @Published var autoStartBrain: Bool { didSet { defaults.set(autoStartBrain, forKey: "autoStartBrain") } }
    /// Settings > Startup: check GitHub for a signed newer release once a day.
    /// Off by default: until it is on, or the user clicks "Check for Updates...",
    /// Colleo makes no update request. It only tells; it never downloads by itself.
    @Published var updateDaily: Bool { didSet { defaults.set(updateDaily, forKey: "updateDailyCheck") } }
    /// Set by the update controller: one line in the popover when the daily check found a release.
    @Published var updateNote: String?
    /// Told after each brain start (updates: two failures in a row offer the previous version).
    var brainHealth: (Bool) -> Void = { _ in }
    /// The popover's "Download…" on the update note (set by the app delegate).
    var openUpdate: () -> Void = {}
    /// "Voice stays on this Mac": speech-to-text on a local Whisper server (README: Voice that stays on your Mac).
    @Published var voiceLocal: Bool { didSet { defaults.set(voiceLocal, forKey: "voiceLocal") } }
    /// Spoken language, ISO 639-1 ("" = detect).
    @Published var voiceLanguage: String { didSet { defaults.set(voiceLanguage, forKey: "voiceLanguage") } }
    /// How much pointer motion counts as "you took control" in Drive and Dry-run.
    @Published var pointerTolerance: PointerTolerance {
        didSet {
            defaults.set(pointerTolerance.rawValue, forKey: "pointerTolerance")
            if pointerTolerance != oldValue, session != nil { connect() }  // the input tap reads it at session start
        }
    }

    // Spoken replies (Settings > Voice). Applied to the next session.
    @Published var voiceOn: Bool { didSet { defaults.set(voiceOn, forKey: "voiceOn"); speechChanged() } }
    @Published var voiceEngine: SpeechSettings.Engine { didSet { defaults.set(voiceEngine.rawValue, forKey: "voiceEngine"); speechChanged() } }
    @Published var voiceName: String { didSet { defaults.set(voiceName, forKey: "voiceName"); speechChanged() } }
    @Published var voiceRate: Double { didSet { defaults.set(voiceRate, forKey: "voiceRate"); speechChanged() } }

    /// The Live model's voice plays only with Speak replies on (opt-in, off by
    /// default) and never in a quiet session.
    var liveVoice: Bool { (voiceOn || inCall) && !quietSessions }

    var speechSettings: SpeechSettings {
        SpeechSettings(enabled: voiceOn || inCall, engine: voiceEngine, voice: voiceName.isEmpty ? nil : voiceName, rate: voiceRate)
    }

    /// The running session keeps its engine; swap it for the new settings.
    func speechChanged() {
        session?.speakLive = liveVoice
        session?.setSpeech(speechSettings, key: { KeychainStore.read(account: "OPENAI_API_KEY") })
    }

    /// "Play a test reply" (onboarding and Settings > Voice): one fixed line in
    /// the picked voice. No microphone, no brain. The cloud voice sends only
    /// this line to OpenAI, and only with its key saved; otherwise it plays on this Mac.
    static let testReplyText = "Hi, I'm Colleo. Hold the talk keys and tell me what to do."
    var testVoice: SpeechEngine?

    func playTestReply(_ text: String = AppState.testReplyText) {
        testVoice?.stop()
        var s = speechSettings
        s.enabled = true
        testVoice = Speech.make(s, openAIKey: { KeychainStore.read(account: "OPENAI_API_KEY") })
        testVoice?.speak(text)
    }

    /// Opens onboarding again (Settings > General). Set by the app delegate.
    var runOnboarding: () -> Void = {}
    var openHistory: () -> Void = {}
    /// The update's next step, as Settings shows it.
    struct UpdateLine: Equatable {
        var title = "Check for Updates…"
        var enabled = true
        var back: String?  // the version that can be restored
    }
    @Published var updateLine = UpdateLine()
    var updateStep: () -> Void = {}
    var updateBack: () -> Void = {}

    /// Shortcuts, microphone and memory (one JSON value in UserDefaults).
    @Published var companion: CompanionSettings {
        didSet {
            companion.save(to: defaults)
            if companion.talk != oldValue.talk || companion.stop != oldValue.stop || companion.open != oldValue.open {
                shortcutsChanged?()
            }
            if companion.memoryEnabled != oldValue.memoryEnabled {
                sendMemory()
                if status == .connected { team.send(TeamCommand("memory", ok: companion.memoryEnabled)) }
            }
            if companion.walkie != oldValue.walkie || companion.call != oldValue.call { shortcutsChanged?() }
        }
    }
    /// Set by the app delegate: re-register the global shortcuts.
    var shortcutsChanged: (() -> Void)?
    /// A shortcut another app or macOS already holds, in plain words.
    @Published var shortcutNote: String?
    /// Why the open shortcut does not work on this Mac (set when shortcuts
    /// are registered); nil when it works. Settings and onboarding show it.
    @Published var openShortcutNote: String?
    /// The open shortcut, only when it works on this Mac.
    var workingOpenShortcut: Shortcut? { openShortcutNote == nil ? companion.open : nil }
    /// Set on the launch where a saved ⌃Space was changed to ⌃⇧Space.
    @Published var talkMovedNote: String?
    /// The latest answer Colleo gave in words (Copy / Insert).
    @Published var answer: String?
    @Published var answerNote: String?
    /// The card holds what went wrong (an error, a lost connection), not an
    /// answer: it says so and offers no Insert.
    @Published var answerIsProblem = false
    /// Tries the brain again by itself after the connection drops.
    let reconnectPolicy = ReconnectPolicy()
    /// The try in progress after a drop; 0 when connected or not recovering.
    private(set) var reconnectAttempt = 0
    private var reconnectWork: DispatchWorkItem?
    let memory: MemoryStore
    let loginItem: LaunchAtLogin
    let microphones: AudioInputListing
    var pasteboard: PasteboardWriting = SystemPasteboard()

    @Published var status: ConnectionStatus = .off
    @Published var label: BuddyState = .idle
    @Published var tasks: [TaskRecord] = []
    @Published var draft = ""
    @Published var listening = false
    @Published var live = false
    @Published var liveDetail: String?
    /// Track tasks explicitly cancelled by the user so Stop doesn't trigger a failure banner.
    var userStoppedRuns: Set<String> = []
    /// True when the floating Orb is expanded into the 640×57 input bar.
    @Published var spotlightExpanded = false
    /// True when the status dialogue card is extended downward from the Orb.
    @Published var orbDialogueOpen = false
    /// Secondary background surfaces (PiP only renders when non-empty; normal
    /// tasks run directly on the main screen with background control).
    @Published var backgroundSurfaces: [PiPSurfaceSnapshot] = []
    /// True while the pointer hovers over the floating Orb or Spotlight menu.
    @Published var spotlightHovered = false
    /// Called when the user clicks the Orb or presses Esc/submits to expand or compact.
    var onExpandSpotlight: (() -> Void)?
    var onCollapseSpotlight: (() -> Void)?
    /// The model that transcribes on this Mac (LocalSpeechModel id); "" = in the cloud.
    @Published var speechModel: String {
        didSet {
            guard speechModel != oldValue else { return }
            defaults.set(speechModel, forKey: "speechModel")
            if !speechModel.isEmpty && live && voiceSource == .provider { endLive(notify: true) }
            brainSettingsChanged()
        }
    }
    /// Continuous voice: turned into text on this Mac, or sent to the model's company.
    enum VoiceSource: String, CaseIterable { case mac, provider }
    @Published var voiceSource: VoiceSource {
        didSet {
            guard voiceSource != oldValue else { return }
            defaults.set(voiceSource.rawValue, forKey: "voiceSource")
            if live { endLive(notify: true); setLive(true) }
        }
    }
    /// The running task: paused, or using the user's mouse.
    @Published var runState = RunState()
    /// The work plan being made or worked on (AppState+Plan.swift).
    @Published var plan: PlanUpdated?
    /// The Plan switch: plan the next request, whatever its size.
    @Published var planNext = false
    /// The plan card is open while the work runs.
    @Published var planOpen = false
    /// When the proposal starts by itself; nil waits for the user.
    @Published var planDeadline: Date?
    var planHeld: String?  // the plan whose countdown the user stopped
    var planTimer: Task<Void, Never>?
    @Published var planAutoAccept: Bool {
        didSet { defaults.set(planAutoAccept, forKey: "planAutoAccept"); if !planAutoAccept { holdPlan() } }
    }
    @Published var planAutoSeconds: Int { didSet { defaults.set(planAutoSeconds, forKey: "planAutoSeconds") } }
    @Published var showPlanNote: Bool { didSet { defaults.set(showPlanNote, forKey: "showPlanNote") } }
    /// The user turned takeover on and the brain has not confirmed it yet.
    @Published var takeoverWanted = false
    /// The live preview (PiPWindow): on, hidden for this task, and whether
    /// the user has the window now.
    @Published var showPreview: Bool { didSet { defaults.set(showPreview, forKey: "showPreview") } }
    @Published var previewDismissed = false
    @Published var previewHandsOn = false
    /// The app the agent last acted in during this task, and where.
    @Published var agentPID: pid_t?
    @Published var agentCursor: CGPoint?
    @Published var liveProvider: String { didSet { defaults.set(liveProvider, forKey: "liveProvider") } }
    /// One line about the brain: who runs it, or what went wrong, in plain words.
    @Published var brainNote: String?
    /// "Use my ChatGPT plan": is the user's Codex CLI there and signed in (category only).
    @Published var chatgptSignIn: ChatGPTPlan.SignIn = .unchecked
    /// "Use my Antigravity plan": is the user's Antigravity CLI (`agy`) there and signed in (category only).
    @Published var antigravitySignIn: AntigravityPlan.SignIn = .unchecked
    /// The coding tool being installed or signed in to, in Terminal.
    @Published var settingUp: AgentCLI?
    @Published var toolSetupProblem: String?
    /// Each service's own list of models, once its key is saved.
    @Published var modelLists: [String: [ModelInfo]] = [:]
    /// When the quick call began; nil when there is none.
    @Published var callSince: Date?
    @Published var callMuted = false
    var callWanted = false
    var micRestarts = 0
    /// Normalized remaining quota snapshot from `agy usage --output-format json` (percentages and reset times only).
    @Published var antigravityQuota: AntigravityPlan.Quota?
    @Published var antigravityQuotaRefreshing = false
    /// Onboarding's "Signed in on this Mac": each agent CLI's own status check (category only).
    @Published var agentAccounts: [AgentCLI: AgentAccount] = [:]
    /// Who takes a chore, first to last (`ChoreOrder` ids).
    @Published var choreOrder: [String] = [ChoreOrder.main] { didSet { defaults.set(choreOrder, forKey: ChoreOrder.setting) } }
    /// The model each helper uses for chores, by its id.
    @Published var choreModels: [String: String] = [:] { didSet { defaults.set(choreModels, forKey: ChoreOrder.modelsSetting) } }
    @Published var paidFallback = false { didSet { defaults.set(paidFallback, forKey: ChoreOrder.paySetting) } }
    /// Plans reached the RISKY way (`ChoreOrder` ids); the rest are STABLE.
    @Published var riskyConnections: Set<String> = [] { didSet { defaults.set(riskyConnections.sorted(), forKey: ChoreOrder.riskySetting) } }
    /// The onboarding page a first run left off on (`OnboardingStep.key`), so a
    /// relaunch (macOS asks to quit and reopen after Screen Recording) resumes there.
    var onboardingResumeStep: String? {
        get { defaults.string(forKey: "onboardingStep") }
        set { defaults.set(newValue, forKey: "onboardingStep") }
    }
    /// The first-run dry run: nil = not run, else what happened.
    @Published var demo: DemoState = .idle
    /// The first look (onboarding's agent page): running now. While it is,
    /// sessions capture nothing and the brain runs the Demo model with no key.
    var firstLook = false
    /// What the first look did, for the agent page.
    @Published var firstLookState: DemoState = .idle
    /// Milliseconds from the button to the task's end, shown on the agent page.
    @Published var firstLookMS: Int?
    var firstLookTaskID: String?
    var firstLookStarted: TimeInterval?

    enum DemoState: Equatable { case idle, running, done(planned: Int, said: String), failed(String) }

    let defaults: UserDefaults
    let overlay = OverlayController()
    lazy var team = TeamModel(state: self)
    let browser = BrowserPlugin()
    let rooms = RoomsModel()
    @MainActor lazy var stage = BrowserStage(state: self)
    lazy var screens = ScreenModel(defaults: defaults)
    let brain = BrainProcess()
    /// Keychain read for the brain we start; `--self-test` reads nothing.
    var brainKeys: ([String]) -> [String: String] = { KeychainStore.keys(for: $0) }
    /// The account names saved in the Keychain (no values); `--self-test` lists none.
    var savedKeyAccounts: () -> [String] = { KeychainStore.accounts() }
    /// Is a key saved for this account (existence only); `--shot` answers without the Keychain.
    var keyIsSaved: (String) -> Bool = { AppState.keyPresence.has($0) }
    /// Remembered for a few seconds: the popover's model card asks on every redraw.
    static let keyPresence = KeyPresence(lookup: { KeychainStore.has(account: $0) })
    /// This app's own grants, read without prompting; replaced in tests.
    var readPermissions: () -> InputReadiness.Permissions = { PermissionsModel.current }
    /// Models Ollama has pulled on this Mac (loopback only, no proxy); replaced in tests.
    lazy var listOllamaModels: (@escaping ([String]) -> Void) -> Void = { [unowned self] done in
        AppState.pulledOllamaModels(baseURL: self.localBaseURL, done: done)
    }
    /// `codex login status` into `chatgptSignIn`; replaced in tests (no process runs).
    lazy var checkCodexSignIn: (@escaping () -> Void) -> Void = { [unowned self] done in
        self.checkChatGPTPlan(then: done)
    }
    /// `agy login --status` into `antigravitySignIn`; replaced in tests (no process runs).
    lazy var checkAgySignIn: (@escaping () -> Void) -> Void = { [unowned self] done in
        self.checkAntigravityPlan(then: done)
    }
    /// "Sign in with ChatGPT": where `codex login` stands.
    @Published var chatgptSigningIn: ChatGPTPlan.SignInProgress = .idle
    var cancelChatGPTSignIn: (() -> Void)?
    /// "Sign in with Antigravity": where `agy login` stands.
    @Published var antigravitySigningIn: ChatGPTPlan.SignInProgress = .idle
    var cancelAntigravitySignIn: (() -> Void)?
    /// Runs `codex login`; replaced in tests (no process, no browser). Calls
    /// `page` with a sign-in link it printed and `done(exit code, timed out)`
    /// on the main queue; returns a cancel action.
    lazy var runCodexLogin: (CodexLaunch, @escaping (URL) -> Void, @escaping (Int32?, Bool) -> Void) -> () -> Void
        = { launch, page, done in AppState.codexLogin(launch, page: page, done: done) }
    /// Runs `agy login`; replaced in tests.
    lazy var runAgyLogin: (AgyLaunch, @escaping (URL) -> Void, @escaping (Int32?, Bool) -> Void) -> () -> Void
        = { launch, page, done in AppState.agyLogin(launch, page: page, done: done) }
    /// Where `codex` is and what it runs with; nil when it is not installed. Replaced in tests.
    lazy var findCodex: () -> CodexLaunch? = { AppState.codexLaunch() }
    /// Where `agy` is and what it runs with; nil when it is not installed. Replaced in tests.
    lazy var findAgy: () -> AgyLaunch? = { AppState.agyLaunch() }
    /// Restart our brain so its Codex app-server reads a new sign-in; replaced in tests.
    lazy var restartBrainForNewSignIn: () -> Void = { [unowned self] in
        DispatchQueue.global().async { [self] in
            brain.stop()
            DispatchQueue.main.async { self.connect() }  // connect() still waits for the disclosure
        }
    }
    /// Writes what the app found for `colleo-client doctor`; replaced in tests so no file is written.
    var recordReadiness: (InputReadiness.Status) -> Void = { InputReadiness.write($0) }
    /// `--self-test` sessions: no screen capture (plain gray frames instead),
    /// no input tap, no Drop flight and no voice, so its dry run asks for no
    /// permission, records nothing, draws nothing on screen and stays silent.
    var quietSessions = false
    var pendingText: [PendingText] = []
    var forcedMode: InputMode?
    var session: ClientSession?
    let mic: any MicrophoneStreaming
    var audioSeq: UInt32 = 0
    /// Monotonic clock for the microphone arrival watchdog; replaced in tests.
    var audioClock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Runs repeated audio arrival checks while capture is active; returns a
    /// cancel function. Replaced in tests so no timer runs.
    var startAudioWatch: (@escaping () -> Void) -> () -> Void = { tick in
        let timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in tick() }
        return { timer.invalidate() }
    }
    private var audioWatch = MicrophoneAudioWatch()
    private let audioWatchLock = NSLock()
    private var stopAudioWatch: (() -> Void)?
    private var audioGeneration = 0
    private var audioWarningShowing = false
    static let noAudioWarning = "No microphone audio"
    var confirmStarted: [String: Date] = [:]
    /// The brain session task and command ids belong to (set on connect).
    var brainSession: String?

    /// `store`: where settings persist (default: `AppState.store`, read once here).
    init(store: UserDefaults = AppState.store, memory: MemoryStore = MemoryStore(),
         loginItem: LaunchAtLogin = LaunchAtLogin(), microphones: AudioInputListing = CoreAudioInputs(),
         mic: any MicrophoneStreaming = MicStreamer()) {
        self.defaults = store
        self.memory = memory
        self.loginItem = loginItem
        self.microphones = microphones
        self.mic = mic
        let d = store
        // Not ⌃Space on a Mac where macOS switches the input source on it: the
        // default, and a saved ⌃Space once (the popover says so). Sample and
        // self-test settings keep the plain default.
        var talkMoved = false
        if d === UserDefaults.standard {
            let loaded = CompanionSettings.load(from: d, symbolicHotKeys: AppState.symbolicHotKeys,
                                                keyboardSources: AppState.keyboardSources)
            companion = loaded.settings
            talkMoved = loaded.moved
        } else {
            companion = CompanionSettings.load(from: d)
        }
        mode = InputMode(rawValue: d.string(forKey: "mode") ?? "") ?? .background
        brainURL = d.string(forKey: "brainURL") ?? Colleo.defaultBrainURL
        // The Antigravity plan counts only while its risky switch is on.
        AntigravityPlan.planner = d.bool(forKey: AntigravityPlan.plannerSetting)
        ColleoAI.ready = d.bool(forKey: ColleoAI.setting)
        if let saved = d.string(forKey: "provider"), saved != AntigravityPlan.providerName || AntigravityPlan.planner {
            provider = saved
            let kept = d.string(forKey: "model") ?? BrainLaunch.provider(named: saved).defaultModel
            model = saved == AntigravityPlan.providerName ? AntigravityPlan.named(kept) : kept
        } else if d.string(forKey: "provider") == nil, Self.existingInstall(d) {
            // An install from before the first-model pick saved the provider
            // only when it changed: its implicit choice was OpenAI. Keep it
            // (and save it), so the consent it gave names the same company.
            let kept = d.string(forKey: "model") ?? "gpt-6-luna"
            provider = "OpenAI"
            model = kept
            d.set("OpenAI", forKey: "provider")
            d.set(kept, forKey: "model")
        } else {
            // Never chosen: the first model that works with what is already on
            // this Mac (saved keys now; the Codex and Ollama checks refine it
            // in pickFirstModel). Nothing is sent before the disclosure names
            // this provider's company.
            let first = ModelChoice.firstWorking(keySaved: { AppState.keyPresence.has($0) }, chatgpt: .unchecked,
                                                 ollamaModels: [])
            provider = first.provider
            model = first.model
            // didSet does not run in init: save the pick, or the next launch
            // would see an existing install and fall back to OpenAI.
            d.set(first.provider, forKey: "provider")
            d.set(first.model, forKey: "model")
            d.set(true, forKey: "providerPickedForMe")
        }
        choreOrder = d.stringArray(forKey: ChoreOrder.setting) ?? [ChoreOrder.main]
        choreModels = d.dictionary(forKey: ChoreOrder.modelsSetting) as? [String: String] ?? [:]
        paidFallback = d.bool(forKey: ChoreOrder.paySetting)
        riskyConnections = Set(d.stringArray(forKey: ChoreOrder.riskySetting) ?? [])
        driveConsent = d.bool(forKey: "driveConsent")
        confirmRisky = d.object(forKey: "confirmRisky") as? Bool ?? false  // Auto mode
        // A new key: the old "countdown" gave 1 to 10 seconds to read and answer,
        // and no answer in time ended the task as refused.
        countdown = Self.answerTime(d.object(forKey: "answerTime") as? Int ?? 120)
        smartSafety = d.object(forKey: "smartSafety") as? Bool ?? true
        showBuddy = d.object(forKey: "showBuddy") as? Bool ?? true
        followCursor = d.object(forKey: "followCursor") as? Bool ?? true
        dismissOnSubmit = d.object(forKey: "dismissOnSubmit") as? Bool ?? true
        speed = d.object(forKey: "speed") as? Double ?? 0.5
        letModelSeeColleo = d.bool(forKey: "seeColleo")
        drawingOn = d.object(forKey: "drawingOn") as? Bool ?? true
        drawingsVisible = d.object(forKey: "drawingsVisible") as? Bool ?? true
        cursorSpeed = Theme.Buddy.Speed(rawValue: d.string(forKey: "cursorSpeed") ?? "") ?? .normal
        onboarded = d.bool(forKey: "onboarded")
        captureMode = CaptureMode(rawValue: d.string(forKey: "captureMode") ?? "") ?? .defaultMode
        privateApp = d.string(forKey: "privateApp") ?? ""
        consent = Disclosure.Consent()
        speechModel = LocalSpeechModel.named(d.string(forKey: "speechModel"))?.id ?? ""
        voiceSource = VoiceSource(rawValue: d.string(forKey: "voiceSource") ?? "") ?? .mac
        showPreview = d.object(forKey: "showPreview") as? Bool ?? true
        planAutoAccept = d.bool(forKey: "planAutoAccept")
        planAutoSeconds = min(120, max(3, d.object(forKey: "planAutoSeconds") as? Int ?? 10))
        showPlanNote = d.object(forKey: "showPlanNote") as? Bool ?? true
        liveProvider = LiveProviders.forApp(d.string(forKey: "liveProvider"))
        autoStartBrain = d.object(forKey: "autoStartBrain") as? Bool ?? true
        updateDaily = d.bool(forKey: "updateDailyCheck")  // off unless turned on
        voiceLocal = d.bool(forKey: "voiceLocal")
        voiceLanguage = d.string(forKey: "voiceLanguage") ?? ""
        // Answers are written on screen; speaking them is opt-in (off until turned on).
        voiceOn = d.object(forKey: "voiceOn") as? Bool ?? false
        voiceEngine = SpeechSettings.Engine(rawValue: d.string(forKey: "voiceEngine") ?? "") ?? .system  // cloud is opt-in
        voiceName = d.string(forKey: "voiceName") ?? ""
        voiceRate = d.object(forKey: "voiceRate") as? Double ?? 0.5
        pointerTolerance = PointerTolerance(rawValue: d.string(forKey: "pointerTolerance") ?? "") ?? .standard
        tasks = HistoryStore.load()
        // Before the set existed a plain flag was stored. An old `true`
        // counts as accepted for the current recipients (Live off): turning
        // Live on, or a new company, asks again.
        consent = Disclosure.Consent.load(stored: d.stringArray(forKey: "disclosureRecipients"),
                                          legacyAccepted: d.bool(forKey: "disclosureAccepted"),
                                          legacyRecipients: { self.recipients(includeLive: false) })
        if d.object(forKey: "disclosureAccepted") != nil {
            d.set(consent.stored, forKey: "disclosureRecipients")
            d.removeObject(forKey: "disclosureAccepted")
        }
        if talkMoved { talkMovedNote = SystemShortcuts.movedNote() }
        Theme.Buddy.speed = cursorSpeed  // didSet does not run in init
        overlay.drawing.setVisibleToModel(drawingsVisible)
        if !drawingOn { overlay.drawing.store.setPaused(true) }
    }

    /// macOS's own shortcut table and enabled keyboards (read-only preferences).
    static var symbolicHotKeys: [String: Any]? {
        UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
    }
    static var keyboardSources: Int {
        SystemShortcuts.keyboardSources(
            UserDefaults(suiteName: "com.apple.HIToolbox")?.array(forKey: "AppleEnabledInputSources") as? [[String: Any]])
    }

    var providerSpec: String { BrainLaunch.spec(provider: provider, model: model) }

    /// Voice flags for the brain we start (a brain someone else runs keeps its own).
    /// The voice is set to stay on this Mac: the Whisper server or a speech
    /// model downloaded in Settings > Voice. Live, which streams the mic, stays off.
    var voiceKeptLocal: Bool { voiceLocal || !speechModel.isEmpty }
    var brainArguments: [String] { BrainLaunch.Voice(local: voiceLocal, language: voiceLanguage, model: speechModel).serveArguments }

    /// What the connected brain says about its speech-to-text
    /// (`session.created.voice_local`); nil before it says so or for an older brain.
    @Published var brainReportsVoiceLocal: Bool?
    /// The planner, safety check and speech-to-text the connected brain
    /// reported (`session.created`; speech-to-text only when it leaves the
    /// Mac). A brain the app did not start can use other companies than the
    /// settings say, so the disclosure names these too (public #1250).
    @Published var brainReportsSpecs: [String] = []

    /// True only when the connected brain reported that the voice stays on
    /// this Mac: what the disclosure says, and what drops the Live model's
    /// company from the recipients. The setting alone never counts.
    var voiceStaysLocal: Bool { BrainLaunch.Voice.staysLocal(brainReported: brainReportsVoiceLocal) }

    /// "Voice stays on this Mac" turned on or off: Live streams the microphone
    /// to its model, so turning it on ends Live; then restart our brain.
    func setVoiceLocal(_ on: Bool) {
        voiceLocal = on
        if on && live && voiceSource == .provider { endLive(notify: true) }
        brainSettingsChanged()
    }

    // MARK: - What leaves the Mac

    /// Live backend resolved automatically for Antigravity-only subscribers.
    var effectiveLiveProvider: String {
        if voiceSource == .mac { return LiveProviders.onThisMac }
        // A real voice model when one is picked and its key is saved, else the
        // planner's company hears the recording.
        let spec = LiveProviders.forApp(liveProvider)
        let account = spec.hasPrefix("gemini") ? "GEMINI_API_KEY" : "OPENAI_API_KEY"
        if !useAntigravityPlan, !LiveProviders.isAntigravity(spec), KeychainStore.has(account: account) { return spec }
        return LiveProviders.throughProvider
    }

    /// Who receives data: the model's company, the Live model's (only while
    /// Live is on), OpenAI when its key is saved (speech-to-text and the
    /// safety check), and whoever the connected brain reported it uses.
    func recipients(includeLive: Bool) -> [String] {
        Disclosure.recipients(provider: provider, model: model, liveProvider: includeLive ? effectiveLiveProvider : nil,
                              openAIKey: KeychainStore.has(account: "OPENAI_API_KEY"), localBaseURL: localBaseURL,
                              voiceLocal: voiceStaysLocal, decider: deciderSpec,
                              brainSpecs: brainReportsSpecs + ChoreOrder.recipientSpecs(choreList),
                              baseURL: { self.brainBaseURL(vendor: $0) })
    }

    /// Where the Local (Ollama) model runs, as the brain will read it.
    var localBaseURL: String? { brainBaseURL(vendor: "ollama") }

    /// What the connected brain says its safety checker is
    /// (`session.created.decider`); nil before it says so.
    @Published var brainReportsDecider: String?

    /// The safety checker: what the connected brain reported, else what the
    /// brain the app starts will read (environment, then its config file).
    var deciderSpec: String? {
        if let reported = brainReportsDecider { return reported }
        return Disclosure.deciderSpec(env: ProcessInfo.processInfo.environment, configText: brainConfigText)
    }

    var brainConfigText: String? {
        let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/colleo/config.toml")
        return try? String(contentsOf: config, encoding: .utf8)
    }

    /// A vendor's custom base URL as the brain will read it (environment, then
    /// its config file); nil for the company's own API. The onboarding key
    /// check sends the key there, as the brain will.
    func brainBaseURL(vendor: String) -> String? {
        Disclosure.baseURL(vendor: vendor, env: ProcessInfo.processInfo.environment, configText: brainConfigText)
    }

    /// Who receives per-app notes (the planner only), named like the disclosure.
    var notesRecipient: String? {
        Disclosure.notesRecipient(provider: provider, model: model, localBaseURL: localBaseURL)
    }

    var disclosureText: String {
        Disclosure.firstRun(recipients: shownRecipients, voiceLocal: voiceStaysLocal, memoryOn: companion.memoryEnabled)
    }

    /// The app Private mode shares, nil when none is picked.
    var sharedApp: String? { privateApp.isEmpty ? nil : privateApp }

    var menuBarActivity: MenuBarActivity {
        MenuBarActivity(label: status == .connected ? label : .idle, microphoneOpen: listening || live)
    }

    /// The streaming indicator line, while connected.
    var sendingText: String {
        Disclosure.indicator(capture: captureMode, targetApp: sharedApp, recipients: recipients(includeLive: live),
                             active: menuBarActivity.isActive, voiceLocal: voiceStaysLocal)
    }

    /// Apps Private mode can share: running apps with a Dock icon, not Colleo.
    static func shareableApps() -> [String] {
        let own = ProcessInfo.processInfo.processIdentifier
        let names = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own }
            .compactMap(\.localizedName)
        return Array(Set(names)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// A capture change takes effect on a fresh session.
    func captureChanged(_ changed: Bool) {
        guard changed, session != nil else { return }
        connect()
    }

    func acceptDisclosure() {
        let wanted = needsDisclosure  // something tried to connect before
        let liveWanted = wantsLive
        consent.accept(shownRecipients)
        needsDisclosure = false
        wantsLive = false
        if liveWanted {
            if callWanted { callWanted = false; startCall() } else { setLive(true) }  // connects too when needed
        } else if wanted || !pendingText.isEmpty || demo == .running {
            connect()
        }
    }

    /// Shown under the disclosure when it comes back: the companies added
    /// since the user last agreed (nil on the first run).
    var disclosureNewLine: String? {
        consent.accepted == nil ? nil : Disclosure.newRecipientsLine(consent.unaccepted(shownRecipients))
    }

    var menuBarTitle: String {
        Disclosure.menuBarTitle(capture: captureMode, targetApp: sharedApp, recipients: recipients(includeLive: live),
                                active: menuBarActivity.isActive)
    }

    /// What the session gets: Demo forces dry run whatever the mode switch says.
    var effectiveMode: InputMode {
        BrainLaunch.effectiveMode(requested: forcedMode ?? mode, provider: provider, driveConsent: driveConsent)
    }

    /// Keychain accounts handed to the brain we start, as environment variables
    /// of that process only: the selected provider's, the Live model's, and
    /// OpenAI's (speech-to-text, safety checker). Read only for our own brain.
    var keyAccountsForBrain: [String] {
        updateChoreEnvironment()
        let own = BrainLaunch.brainKeyAccounts(provider: provider, liveProvider: LiveProviders.forApp(liveProvider))
        let others = choreList.compactMap { e in e.id == ChoreOrder.main || !e.paid ? nil : BrainLaunch.provider(named: e.id).keyAccount }
        return own + others.filter { !own.contains($0) }
    }

    /// What to say when the app uses a brain it did not start.
    var externalBrainNote: String {
        let account = BrainLaunch.provider(named: provider).keyAccount
        return BrainLaunch.externalBrainNote(brainURL: brainURL, provider: provider,
                                             keySaved: account.map { KeychainStore.has(account: $0) } ?? false)
    }

    /// Checks this app's own permissions for a request, records what it found
    /// for `colleo-client doctor`, and returns the problem that stops the request.
    /// `--self-test` sessions use gray frames and ask for nothing, so nothing stops them.
    func checkReadiness(for input: InputReadiness.Input) -> InputReadiness.Problem? {
        let permissions = currentPermissions()
        recordStatus(permissions)
        guard !quietSessions else { return nil }
        return InputReadiness.blocking(permissions, for: input)
    }

    /// The grants macOS reports, plus whether this session's capture just
    /// delivered a real frame: the Screen Recording preflight can say no
    /// while capture works, and a frame is the better evidence.
    func currentPermissions(now: Date = Date()) -> InputReadiness.Permissions {
        var p = readPermissions()
        // Resting: no picture is asked for, and the last one still proves that it works.
        let last = session?.lastScreenFrameAt
        p.screenFramesSeen = InputReadiness.framesSeen(lastFrame: session?.screenResting == true && last != nil ? now : last, now: now)
        return p
    }

    /// Writes the status file `colleo-client doctor` reads (no keys, no text).
    func recordStatus(_ permissions: InputReadiness.Permissions? = nil) {
        let account = BrainLaunch.provider(named: provider).keyAccount
        let key = account.map { keyIsSaved($0) ? "saved" : "missing" } ?? "not-needed"
        recordReadiness(InputReadiness.Status(checkedAt: Date(), appPath: Bundle.main.bundlePath,
                                              permissions: permissions ?? currentPermissions(), provider: provider,
                                              modelKey: key, talkShortcutProblem: shortcutNote))
    }

    /// Plain-words check before a real run: does the picked provider have a key?
    var missingKey: String? {
        let p = BrainLaunch.provider(named: provider)
        guard let account = p.keyAccount, !KeychainStore.has(account: account) else {
            // Only the user chooses a model, so without a choice there is nothing to ask.
            return BrainLaunch.spec(provider: provider, model: model).hasSuffix(":") ? "Choose a model for \(p.name) in Settings > Models." : nil
        }
        return "\(p.name) needs a key. Paste it in Settings > Models."
    }

    /// The task that runs now, not one an earlier session left unfinished.
    var current: TaskRecord? { TaskBook.activeIndex(session: brainSession, in: tasks).map { tasks[$0] } }
    var recent: [TaskRecord] { Array(tasks.filter { $0.state != "active" }.prefix(3)) }

    // MARK: - Session

    private var connectionAttempt = UUID()

    /// Pictures of the windows are being drawn (`--render-settings` and the like):
    /// no brain is started and nothing connects.
    var drawing = false

    /// Start the local brain if needed (and allowed), then open the session.
    func connect() {
        guard !drawing else { return }
        reconnectWork?.cancel()  // a connect now replaces a scheduled retry
        reconnectWork = nil
        let attempt = UUID()
        connectionAttempt = attempt
        session?.close()
        session = nil
        brainReportsVoiceLocal = nil  // the next brain says for itself
        brainReportsSpecs = []
        brainReportsDecider = nil
        // Nothing is captured or sent before the user accepted the disclosure.
        // The first look is the one exception: it captures nothing, its brain
        // runs the Demo model with no keys on this Mac (OnboardingFlow.firstLookAllowed).
        guard disclosureAccepted || firstLook else {
            status = .off
            needsDisclosure = true
            showDisclosure()
            return
        }
        guard let url = BrainLaunch.sessionURL(brainURL) else {
            let why = "Enter a valid ws:// or wss:// address in Settings > Brain."
            status = .unreachable(why)
            brainNote = why
            failPending(why)
            endLiveWithoutSession()
            return
        }
        if firstLook, !OnboardingFlow.firstLookAllowed(autoStartBrain: autoStartBrain, brainURL: url.absoluteString,
                                                       sessionOpen: false) {
            status = .off
            failPending("The first look needs Colleo to start its own brain on this Mac (Settings > Brain).")
            return
        }
        status = .connecting
        guard autoStartBrain, BrainLaunch.localEndpoint(url.absoluteString) != nil else {
            brainNote = brain.running ? nil : externalBrainNote  // keys are never pushed to a brain we did not start
            openSession(at: url)
            return
        }
        brainNote = brain.running ? nil : "Starting the brain"
        ensureBrain(url.absoluteString) { [weak self] outcome in
            // A newer connect() owns the session now; this completion is stale.
            guard let self, self.connectionAttempt == attempt else { return }
            if case .failed = outcome { self.brainHealth(false) } else if outcome == .started { self.brainHealth(true) }
            switch outcome {
            case .started:
                self.brainNote = self.brain.movedNote  // nil unless another program held the port
                self.openSession(at: url)
            case .alreadyRunning where !self.brain.running:
                // Something this app did not start holds the brain's port: it
                // could be another user's process or a sandboxed app, so it
                // gets no session. A brain the user runs
                // on purpose works with "Start the brain automatically" off.
                let why = BrainLaunch.foreignListenerNote(url: url.absoluteString)
                self.brainNote = why
                self.status = .unreachable(why)
                self.failPending(why)
                self.endLiveWithoutSession()
            case .alreadyRunning:
                self.brainNote = nil
                self.openSession(at: url)
            case .failed(let why):
                self.brainNote = why
                self.status = .unreachable(why)
                self.failPending(why)
                self.endLiveWithoutSession()
                if self.reconnectAttempt > 0 { self.recover(after: why) }  // a retry that failed: the next one
            }
        }
    }

    /// Starts the brain we own (or finds one running), then calls `done` on
    /// the main queue; replaced in tests so no real brain starts.
    lazy var ensureBrain: (String, @escaping (BrainProcess.Outcome) -> Void) -> Void = { [unowned self] url, done in
        let accounts = self.brainAccounts
        let read = self.brainKeys
        self.brain.ensure(brainURL: url, providerSpec: self.brainProviderSpec, arguments: self.brainArguments,
                          keys: { read(accounts) }, done: done)
    }

    /// No session can open (the brain did not start, for example after a
    /// mode change reconnected Live): Live turns off and closes the mic
    /// instead of showing Listening with audio going nowhere.
    private func endLiveWithoutSession() {
        guard live else { return }
        endLive(notify: false)
        overlay.model.showError("No brain to talk to: Live is off")
    }

    /// A key or the model changed: restart the brain we started so it picks them up.
    func brainSettingsChanged() {
        // Before the consent (a brain left from the first look), never connect:
        // connect() would ask for the disclosure, and accepting it would start
        // a capturing session before the permissions page. Stop the brain; the
        // first connect after the consent starts it with the chosen model.
        if !disclosureAccepted && !firstLook {
            if brainIsRunning() { stopOwnBrain() }
            return
        }
        switch BrainLaunch.settingsChange(brainRunning: brainIsRunning(), sessionOpen: session != nil) {
        case .nothing:
            return
        case .reconnect:
            connect()  // re-apply the effective mode (Demo = dry run)
        case .restart:
            DispatchQueue.global().async { [self] in
                brain.stop()
                DispatchQueue.main.async { self.connect() }
            }
        }
    }

    /// Is the brain this app started running; replaced in tests.
    lazy var brainIsRunning: () -> Bool = { [unowned self] in self.brain.running }
    /// Stops the brain this app started, off the main thread; replaced in tests.
    lazy var stopOwnBrain: () -> Void = { [unowned self] in
        DispatchQueue.global().async { self.brain.stop() }
    }

    /// Applies a provider or model change; replaced in tests to count calls.
    lazy var applyBrainSettings: () -> Void = { [unowned self] in self.brainSettingsChanged() }

    /// Onboarding's model cards. On Run onboarding again while connected, the
    /// running brain and session switch to the new model at once, so frames
    /// never keep going to the old company while the menu bar names the new
    /// one; on a first run nothing is connected yet and nothing else happens.
    /// ChatGPT plan restarts through `setUseChatGPTPlan`.
    func chooseModel(_ name: String) {
        providerPickedForMe = false  // the user chose, even the card the app had picked
        if name == ChatGPTPlan.providerName { setUseChatGPTPlan(true); return }
        if name == AntigravityPlan.providerName { setUseAntigravityPlan(true); return }
        guard provider != name else { return }
        if name == "Demo" {
            useDemoModel()
        } else {
            provider = name
            model = ModelChoice.preselectedModel(provider: name)
        }
        applyBrainSettings()
    }

    func failPending(_ why: String) {
        pendingText.removeAll()
        if firstLook {
            firstLookState = .failed(why)
            endFirstLook()
            return
        }
        if demo == .running {
            demo = .failed(why)
            forcedMode = nil  // the next session uses the mode the user picked
        }
    }

    func openSession(at url: URL) {
        session?.close()
        session = nil
        var cfg = SessionConfig()
        if let own = brain.ownerConnection(for: url) {
            // Only the brain this app started, at the address it bound.
            cfg.brainURL = own.url
            cfg.ownerToken = own.token
        } else if autoStartBrain, BrainLaunch.localEndpoint(url.absoluteString) != nil {
            // Auto-start on and a local address, but no brain of ours to prove
            // itself (it exited, or never started): never fall back to a
            // session without the proof.
            let why = BrainLaunch.ownBrainMissingNote
            brainNote = why
            status = .unreachable(why)
            failPending(why)
            endLiveWithoutSession()
            if reconnectAttempt > 0 { recover(after: why) }
            return
        } else {
            cfg.brainURL = url
        }
        cfg.mode = effectiveMode
        cfg.driveConsent = driveConsent
        cfg.captureMode = captureMode
        cfg.targetApp = captureMode == .app ? sharedApp : nil  // Private mode: input and capture stay in that app
        cfg.confirmations = confirmRisky
        cfg.confirmCountdown = Double(countdown)
        cfg.captureEnabled = disclosureAccepted
        cfg.pointerTolerance = pointerTolerance
        cfg.capture.includeOwnWindows = letModelSeeColleo
        overlay.setVisibleToCapture(letModelSeeColleo)
        cfg.drawingsVisible = drawingsVisible
        cfg.workPlans = forcedMode == nil && !quietSessions && !firstLook
        cfg.team = cfg.workPlans
        overlay.drawing.setVisibleToModel(drawingsVisible)
        cfg.speakLive = liveVoice
        cfg.speech = speechSettings
        // Read only when the cloud voice is picked; it stays in this process.
        cfg.speechKey = { KeychainStore.read(account: "OPENAI_API_KEY") }
        // Push to talk's last path: Apple's speech, on this Mac only.
        let apple = AppleOnDeviceSpeech(detect: voiceLanguage.isEmpty), spoken = SpeechFallback.locale(voiceLanguage: voiceLanguage)
        cfg.onDeviceSpeech = apple
        cfg.speechLocale = spoken
        if speechModel == LocalSpeechModel.apple.id { Task { await apple.prepare(spoken) } }
        if smartSafety, confirmRisky, !quietSessions, !firstLook, StepJudge.unavailable == nil {
            cfg.judge = { await StepJudge.judge(step: $0, task: $1) }
            StepJudge.warm()
        }
        if quietSessions || firstLook {
            cfg = Self.withoutCapture(cfg, drawOnScreen: !quietSessions)
        }
        let s = ClientSession(config: cfg, overlay: overlay)
        wire(s)
        status = .connecting
        session = s
        s.start()
    }

    /// What the app does with a session's events. Separate from opening it,
    /// so tests can drive a session that never connects anywhere.
    func wire(_ s: ClientSession) {
        s.events.connected = { [weak self, weak s] created in
            guard let self, let s, self.session === s else { return }
            self.status = .connected
            self.brainSession = created.session
            self.brainReportsVoiceLocal = created.voice_local
            self.brainReportsDecider = created.decider
            // An older brain reports its planner and checker but not `stt`:
            // its speech-to-text is named as unknown unless the voice stays here.
            let reportsJobs = created.provider != nil || created.decider != nil
            let stt = created.voice_local == true
                ? nil : created.stt ?? (reportsJobs ? Disclosure.unknownSpeechSpec : nil)
            self.brainReportsSpecs = [created.provider, created.decider, stt].compactMap { $0 }
            // The brain sends screen, text or audio to a company the user
            // has not accepted (a hand-started brain with a key in its shell,
            // or a safety checker set outside the config file the app reads):
            // close before anything is sent, and ask with that company named.
            // Queued requests wait for the answer.
            guard self.disclosureAccepted else {
                s.close()
                self.session = nil
                self.status = .off
                if self.live { self.endLive(notify: false) }
                self.needsDisclosure = true
                self.showDisclosure()
                return
            }
            self.rememberedTaskIDs.removeAll()
            if !self.firstLook { self.sendMemory() }  // before any queued request, so its plan gets it
            let queued = self.pendingText
            self.pendingText.removeAll()
            if self.takeoverWanted { s.setTakeover(true) }
            if self.planNext { s.setPlanNext(true) }
            if s.config.team { self.team.connected(s) }
            s.colleagueOnScreen = { [weak self] in self?.team.screenAllowedHere == true }
            queued.forEach { self.session?.sendText($0.text, replay: $0.replay) }
            if self.reconnectAttempt > 0 {  // back after a drop: say so
                self.reconnectAttempt = 0
                self.notify(.reconnected, state: .done)
            }
            // A reconnect keeps Live on, unless the voice now stays on this Mac.
            if self.live && (self.voiceSource == .mac || (!self.voiceKeptLocal && !self.voiceStaysLocal)) {
                s.startLive(provider: self.effectiveLiveProvider, call: self.inCall)
            } else if self.live {
                self.endLive(notify: false)
            } else if self.callWanted {
                self.callWanted = false
                self.startCall()
            }
        }
        s.events.disconnected = { [weak self, weak s] why in
            // A session we closed on purpose (reconnect, demo) reports late; ignore it.
            guard let self, let s, self.session === s else { return }
            self.overlay.model.jobEnded()
            // Only a connection that was up, or a retry, recovers by itself:
            // a session refused before it opened (Drive without Input
            // Monitoring) would only fail again.
            self.runChanged(RunState())
            self.dropPlan()
            self.team.lost()
            let lost = self.status == .connected || self.reconnectAttempt > 0
            self.status = .unreachable(why)
            self.failPending(why)
            let inCall = self.inCall
            if self.live { self.endLive(notify: false) }
            if lost { self.recover(after: why) }
            self.callWanted = inCall && lost  // the call goes on when the connection is back
        }
        s.events.liveState = { [weak self, weak s] l in
            guard let self, let s, self.session === s else { return }
            self.liveDetail = l.error ?? l.provider.map { "\($0.split(separator: ":").last ?? "") · \(Int((l.fps ?? 1).rounded())) fps" }
            if !l.on && self.live { self.endLive(notify: false) }
        }
        s.events.say = { [weak self] text in
            self?.demoSaid = text
            self?.showAnswer(text)
        }
        s.events.label = { [weak self] l in
            guard let self else { return }
            let shown = ClientSession.shownLabel(l.label, microphoneOpen: self.listening || self.live)
            let told = BuddyState(label: shown)
            self.label = told == .paused ? .idle : told  // the pill shows a pause while it lasts
        }
        // The companion shows the brain's resting Listening only while the
        // mic is open; the stall stop (`checkMicrophoneAudio`) closes it too.
        s.microphoneOpen = { [weak self] in self.map { $0.listening || $0.live } ?? false }
        s.events.runState = { [weak self] r in self?.runChanged(r) }
        s.events.plan = { [weak self] p in self?.planChanged(p) }
        team.wire(s)
        s.events.browser = { [weak self] v in MainActor.assumeIsolated { self?.stage.arrived(v) } }
        s.events.voiceRouted = { [weak self] r in self?.voiceRouted(r) }
        s.events.task = { [weak self] t in
            self?.taskUpdated(t)
            if t.state == "done" || t.state == "stopped" { self?.previewTaskEnded() }
        }
        s.events.commandDone = { [weak self] c, out in
            if c.line.hasPrefix("type ") { self?.insertFinished(ok: out.ok, dryRun: c.mode == InputMode.dryRun.rawValue) }
            self?.commandDone(c, out)
            self?.previewSaw(out)
        }
        s.events.error = { [weak self] e in
            if e.code == "team" { self?.team.problem = e.message }
            if e.code == "insert" || e.code == "bad_event" { self?.insertFinished(ok: false, dryRun: false) }
            // Always surface the real error/failure reason in the Dialogue window
            // instead of silently dropping short messages.
            let n = CompanionNotice.error(code: e.code, message: e.message)
            self?.showProblem(n.full.isEmpty ? e.message : n.full)
        }
        s.events.clock = { [weak self] c in self?.clock(c) }
        s.events.log = { NSLog("Colleo: %@", $0) }
    }

    /// `replay`: History's "Replay in Dry-run". The title may have been written
    /// by the model or the Live model, so the brain starts it as a model task
    /// (origin "model") and it never becomes a remembered task or preference.
    @discardableResult
    func ask(_ text: String, replay: Bool = false) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        // Name a missing permission now, instead of sending a request no frame can follow.
        if let problem = checkReadiness(for: .typed) {
            notify(CompanionNotice(short: problem.short, full: problem.full), state: .error)
            return false  // the draft stays, so the request can be sent again once it is fixed
        }
        if let session, status == .connected, disclosureAccepted {
            session.sendText(t, replay: replay)  // also resumes input after a stop
        } else {
            // Sent once the session is up (the brain may take a few seconds to start).
            pendingText.append(PendingText(text: t, replay: replay))
            if status != .connecting { connect() }
        }
        draft = ""
        return true
    }

    /// Recent unique user-typed or spoken task titles (newest first) for ↑/↓ recall in the ask field.
    var recentPrompts: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for t in tasks {
            let clean = t.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty && seen.insert(clean).inserted {
                out.append(clean)
                if out.count >= 25 { break }
            }
        }
        return out
    }

    func requestAskFocus() {
        focusRequestID &+= 1
    }

    func dismissCommandBox() {
        onDismissCommandBox?()
    }

    // MARK: - First-run dry run

    var demoSaid = ""
    var demoTaskID: String?

    /// Onboarding's "Use the Demo model": the scripted model, no key, no network.
    func useDemoModel() {
        provider = "Demo"
        model = BrainLaunch.provider(named: "Demo").defaultModel
    }

    /// A safe first run: a dry-run session (nothing is posted to any app) with
    /// the picked model, or the scripted Demo model when no key is set.
    func runDemo() {
        if let missing = missingKey {
            demo = .failed(missing + " Or go back and pick the Demo model.")
            return
        }
        demo = .running
        demoInstant = false
        demoSaid = ""
        demoTaskID = nil
        forcedMode = .dryRun
        pendingText = ["Find the most obvious button on screen and say what it does. Dry run: do not change anything."]
        connect()
    }

    /// The first value moment, before any key: an instant command in a dry
    /// run. The brain matches "scroll down" before any model call, so it
    /// works with no model key and makes no network call.
    var demoInstant = false
    static let instantDemoText = "scroll down"

    func runInstantDemo() {
        demo = .running
        demoInstant = true
        demoSaid = ""
        demoTaskID = nil
        forcedMode = .dryRun
        pendingText = [PendingText(text: Self.instantDemoText)]
        connect()
    }

    // MARK: - First look (agent page, before the disclosure)

    /// Offered when the app can start its own brain on this Mac and nothing is connected.
    var firstLookAvailable: Bool {
        OnboardingFlow.firstLookAllowed(autoStartBrain: autoStartBrain, brainURL: brainURL, sessionOpen: session != nil)
    }

    /// Keychain accounts read for the brain we start: none during the first look.
    var brainAccounts: [String] { firstLook ? [] : keyAccountsForBrain }

    /// The model spec the brain we start gets: the Demo model during the first look.
    var brainProviderSpec: String {
        firstLook ? BrainLaunch.spec(provider: OnboardingFlow.firstLookProvider, model: "") : providerSpec
    }

    /// A session that captures nothing: plain gray frames, no input tap, no
    /// voice and no Keychain read. `drawOnScreen`: the companion may still
    /// show where it would act (the first look); the self-test draws nothing.
    static func withoutCapture(_ base: SessionConfig, drawOnScreen: Bool) -> SessionConfig {
        var cfg = base
        cfg.captureEnabled = false
        cfg.blankFrames = true
        cfg.inputTap = false
        cfg.flyToTargets = drawOnScreen && base.flyToTargets
        cfg.speakLive = false
        cfg.speech = nil  // silent: no spoken `say`, no Keychain read for a cloud voice
        cfg.speechKey = { nil }
        cfg.onDeviceSpeech = nil
        return cfg
    }

    /// "See it work first": "scroll down" as a dry run, before any key,
    /// consent or permission. The brain matches it before any model call.
    func runFirstLook() {
        guard firstLookAvailable, !firstLook else { return }
        firstLook = true
        firstLookState = .running
        firstLookMS = nil
        firstLookTaskID = nil
        firstLookStarted = audioClock()
        forcedMode = .dryRun
        pendingText = [PendingText(text: Self.instantDemoText)]
        connect()
    }

    /// Closes the first look's session, and stops its brain while the consent
    /// is not given. After the consent the next connect restarts the brain
    /// with the chosen model and its keys (BrainProcess.ensure restarts on a
    /// new model spec or new keys).
    func endFirstLook() {
        firstLook = false
        forcedMode = nil
        pendingText.removeAll()
        session?.close()
        session = nil
        status = .off
        // No Demo brain stays behind before the consent; after it, the next
        // connect restarts the brain with the chosen model anyway.
        if !disclosureAccepted && brainIsRunning() { stopOwnBrain() }
    }

    /// Called from task updates; finishes the demo and returns to the chosen mode.
    func demoProgress(_ t: TaskUpdated) {
        if firstLook {
            if firstLookTaskID == nil { firstLookTaskID = t.task_id }
            guard t.task_id == firstLookTaskID, t.state == "done" || t.state == "stopped" else { return }
            firstLookMS = firstLookStarted.map { Int(((audioClock() - $0) * 1000).rounded()) }
            firstLookState = t.state == "done" ? .done(planned: 0, said: "")
                : .failed(t.notes?.last ?? "The first look stopped before it finished.")
            endFirstLook()
            return
        }
        guard demo == .running else { return }
        if demoTaskID == nil { demoTaskID = t.task_id }
        guard t.task_id == demoTaskID, t.state == "done" || t.state == "stopped" else { return }
        let key = TaskBook.run(session: brainSession, task: t.task_id)
        let planned = tasks.first { $0.run == key }?.steps.count ?? 0
        demo = t.state == "done" ? .done(planned: planned, said: demoSaid)
            : .failed(t.notes?.last ?? "The dry run stopped before it finished.")
        forcedMode = nil
        connect()
    }

    func stop() {
        pendingText.removeAll()  // a request still waiting for the brain is dropped too
        if listening { stopListening() }
        if live { endLive(notify: true) }
        if overlay.model.confirm != nil { overlay.model.answerConfirm(false, source: .click) }
        if overlay.model.decision != nil { overlay.model.answerDecision(nil, source: .click) }
        if overlay.model.clarify != nil { overlay.model.answerClarify(nil, source: .click) }
        session?.userStop()
        for idx in tasks.indices where tasks[idx].state == "active" || tasks[idx].state == "queued" {
            if let run = tasks[idx].run { userStoppedRuns.insert(run) }
            tasks[idx].state = "stopped"
            tasks[idx].ended = Date()
        }
        label = .idle
        overlay.model.jobEnded()
        overlay.model.set(state: .idle, text: "Stopped")
        answer = "Stopped"
        answerIsProblem = false
        cancelFirstLook("Stopped before it finished.")
    }

    /// Ends a first look that did not finish (Stop, a mode change).
    func cancelFirstLook(_ why: String) {
        guard firstLook else { return }
        firstLookState = .failed(why)
        endFirstLook()
    }

    // MARK: - Microphone audio arrival

    /// Starts the watchdog for one capture run and wires the mic callbacks to
    /// that run's generation, so a late callback from an earlier run is ignored.
    private func beginAudioCapture(requiresLive: Bool) {
        audioWarningShowing = false
        audioWatchLock.lock()
        audioGeneration &+= 1
        let gen = audioGeneration
        audioWatch.start(now: audioClock())
        audioWatchLock.unlock()
        mic.onLevel = { [weak self] lv in
            DispatchQueue.main.async {
                guard let self, self.audioGeneration == gen else { return }
                self.overlay.model.setMicLevel(lv)
            }
        }
        mic.onChunk = { [weak self] c in
            guard let self else { return }
            self.audioWatchLock.lock()
            let current = self.audioGeneration
            self.audioWatchLock.unlock()
            guard current == gen else { return }
            if requiresLive && !self.live { return }
            let c = self.callMuted ? Data(count: c.count) : c  // muted: silence, so the line stays open
            self.audioSeq &+= 1
            self.session?.sendAudio(c, seq: self.audioSeq)
            self.noteAudio(gen, at: self.audioClock())
        }
        stopAudioWatch?()
        stopAudioWatch = startAudioWatch { [weak self] in self?.checkMicrophoneAudio() }
    }

    private func endAudioCapture() {
        stopAudioWatch?()
        stopAudioWatch = nil
        audioWarningShowing = false
        audioWatchLock.lock()
        audioGeneration &+= 1
        audioWatch.stop()
        audioWatchLock.unlock()
    }

    private func noteAudio(_ gen: Int, at t: TimeInterval) {
        audioWatchLock.lock()
        let recovered = gen == audioGeneration ? audioWatch.pcm(now: t) : false
        audioWatchLock.unlock()
        guard recovered else { return }
        if Thread.isMainThread {
            clearAudioWarning()
        } else {
            DispatchQueue.main.async { [weak self] in self?.clearAudioWarning() }
        }
    }

    /// The pill may show the warning, or Idle once the overlay's 4 s error
    /// reset ran, or Listening: in any of these the mic is the news.
    /// Never over a pending confirmation (leaving Waiting answers it no) or
    /// the agent's own Thinking or Working.
    private var pillShowsMicState: Bool {
        let m = overlay.model
        return m.state == .idle || m.state == .listening || (m.state == .error && m.labelText == Self.noAudioWarning)
    }

    private func clearAudioWarning() {
        guard audioWarningShowing else { return }
        audioWarningShowing = false
        if listening || live, pillShowsMicState {
            overlay.model.set(state: .listening)
        }
    }

    /// No PCM for this long (the warning came at `MicrophoneAudioWatch`'s
    /// 2 s, then 10 s more): the capture is stopped, with a clear message.
    static let micStopAfter: TimeInterval = MicrophoneAudioWatch.defaultTimeout + 10
    static let liveMicStopped = "Microphone stopped: Live is off"
    static let talkMicStopped = "Microphone stopped: no sound"

    /// Called while capture is active: warns once no PCM arrived for the
    /// watchdog's timeout, keeps the warning on the pill while the stall goes
    /// on (the overlay clears errors after 4 s), and after `micStopAfter`
    /// without PCM stops: Live ends, push to talk stops listening. Quiet
    /// audio still delivers PCM, so it stays healthy.
    func checkMicrophoneAudio() {
        guard listening || live else { return }
        let now = audioClock()
        audioWatchLock.lock()
        let stalled = audioWatch.check(now: now)
        let stalledFor = audioWatch.stalledFor(now: now)
        audioWatchLock.unlock()
        if stalled, inCall, micRestarts < 5 {  // a call stays open: open the microphone again
            micRestarts += 1
            mic.stop()
            endAudioCapture()
            beginAudioCapture(requiresLive: true)
            if (try? mic.start()) != nil { return }
        }
        if let stalledFor, stalledFor >= Self.micStopAfter {
            if live {
                endLive(notify: true)
                overlay.model.showError(Self.liveMicStopped)
            } else {
                stopListening()
                overlay.model.showError(Self.talkMicStopped)
            }
            return
        }
        // The first warning too waits for a free pill: over Waiting it would
        // answer the pending confirmation no. Once the pill is free, the next
        // check shows it (audioWarningShowing is set either way).
        if stalled { audioWarningShowing = true }
        if audioWarningShowing, stalledFor != nil, pillShowsMicState, overlay.model.labelText != Self.noAudioWarning {
            overlay.model.showError(Self.noAudioWarning)
        }
    }

    // MARK: - Live

    /// Live on: the mic streams continuously to the live model, which watches
    /// the screen and acts through the same safety gate and modes.
    func setLive(_ on: Bool) {
        if on == live { return }
        if !on { wantsLive = false; endLive(notify: true); return }
        // Sending the voice to a company: refused while it stays on this Mac.
        if voiceSource == .provider && (voiceKeptLocal || voiceStaysLocal) {
            wantsLive = false
            notify(.liveRefused(model: LocalSpeechModel.named(speechModel), whisperServer: voiceLocal), state: .error)
            return
        }
        // The Live model's company must be in what the user accepted; if it
        // is new, ask first (accepting turns Live on). No audio or frame before.
        guard consent.covers(recipients(includeLive: true)) else {
            wantsLive = true
            needsDisclosure = true
            showDisclosure()
            return
        }
        if let problem = checkReadiness(for: .spoken) {
            notify(CompanionNotice(short: problem.short, full: problem.full), state: .error)
            return
        }
        if listening { stopListening() }
        mic.deviceID = chosenMicrophone
        beginAudioCapture(requiresLive: true)
        do { try mic.start() } catch {
            endAudioCapture()
            overlay.model.showError("Microphone unavailable")
            return
        }
        live = true
        liveDetail = "Starting"
        if let session, status == .connected { session.startLive(provider: effectiveLiveProvider, call: inCall) } else if status != .connecting { connect() }
        overlay.model.hear()
    }

    func endLive(notify: Bool) {
        guard live else { return }
        live = false
        liveDetail = nil
        callEnded()
        mic.stop()
        endAudioCapture()
        if notify { session?.stopLive() }
        overlay.model.setMicLevel(0)
        // Only the microphone closed: a task or a prompt goes on.
        if overlay.model.state == .listening || overlay.model.state == .error { overlay.model.set(state: .idle) }
    }

    // MARK: - Pause, mouse takeover and the live preview

    func runChanged(_ r: RunState) {
        if runState.takeover != r.takeover { takeoverWanted = false }
        if !r.paused { previewHandsOn = false }
        if r.paused, !runState.paused { orbDialogueOpen = false }  // out of the way, see dialogueWanted
        runState = r
    }

    /// Whether the words under the orb show. Not for a pause: the orb's pause
    /// sign says it, and a click on the orb opens Stop and Resume.
    var dialogueWanted: Bool {
        let m = overlay.model
        if m.decision != nil || m.confirm != nil { return false }  // the bar at the top has it
        if orbDialogueOpen || planCardShown { return true }
        if answerIsProblem && answer != nil { return true }
        if m.clarify != nil || listening || live { return true }
        switch m.state {
        case .listening, .thinking, .working, .waiting, .error: return !runState.paused || m.state == .error
        default: return false
        }
    }

    private func voiceRouted(_ r: VoiceRouted) {
        switch r.route {
        case "queue": overlay.model.say("Next: \(r.text)")
        case "steer": overlay.model.say("Got it: \(r.text)")
        default: break
        }
    }

    func pauseTask() { session?.pauseTask() }
    func resumeTask() { session?.resumeTask() }

    var takeoverOn: Bool { runState.takeover || takeoverWanted }

    /// Let Colleo use the real mouse and keyboard for this task (or the
    /// next one), or take them back.
    func setTakeover(_ on: Bool) {
        guard on else {
            takeoverWanted = false
            session?.setTakeover(false)
            return
        }
        guard effectiveMode == .background else {
            notify(CompanionNotice(short: "Takeover works in Background mode",
                                   full: effectiveMode == .drive ? "Drive mode uses your mouse already."
                                       : "Switch to Background mode first: this mode never acts."), state: .error)
            return
        }
        if let session, status == .connected {
            guard session.canTakeOver else {
                notify(CompanionNotice(short: "Allow Input Monitoring first",
                                       full: "Mouse takeover needs Input Monitoring, so touching the mouse can pause Colleo. "
                                           + "Turn it on in System Settings > Privacy & Security, then try again."), state: .error)
                return
            }
            session.setTakeover(true)
        } else if status != .connecting {
            connect()
        }
        takeoverWanted = true
    }

    private func previewSaw(_ out: ExecOutcome) {
        guard out.ok, ["overlay", "noop", "none", "dry-run"].allSatisfy({ $0 != out.via }) else { return }
        if let pid = session?.workingPID, pid != agentPID { agentPID = pid }
        if let c = out.cursor { agentCursor = c }
    }

    private func previewTaskEnded() {
        agentPID = nil
        agentCursor = nil
        previewDismissed = false
        previewHandsOn = false
    }

    /// The preview's Take over: the agent waits, its window comes forward.
    func takePreviewWindow() {
        guard let pid = agentPID, let app = NSRunningApplication(processIdentifier: pid) else { return }
        previewHandsOn = true
        pauseTask()
        if app.isHidden { app.unhide() }
        app.activate()
    }

    func handBack() {
        previewHandsOn = false
        resumeTask()
    }

    /// Push to talk: hold ⌃Space. In Live mode the mic is already open.
    func startListening() {
        session?.stopSpeaking()  // the talk shortcut silences Colleo at once
        guard !listening, !live else { return }
        guard disclosureAccepted else { needsDisclosure = true; showDisclosure(); return }
        // A denied microphone records silence: say so instead of showing Listening.
        if let problem = checkReadiness(for: .spoken) {
            notify(CompanionNotice(short: problem.short, full: problem.full), state: .error)
            return
        }
        if session == nil || status != .connected { connect() }
        session?.resumeInput()
        mic.deviceID = chosenMicrophone
        session?.beginTalk()
        beginAudioCapture(requiresLive: false)
        do {
            try mic.start()
            listening = true
            overlay.model.hear()
        } catch {
            endAudioCapture()
            overlay.model.showError("Microphone unavailable")
        }
    }

    func stopListening() {
        guard listening, !live else { return }
        mic.stop()
        endAudioCapture()
        listening = false
        session?.endAudio()
        if overlay.model.promptID == nil, overlay.model.clarify == nil { overlay.model.set(state: .thinking) }
    }

    // MARK: - Companion: microphone, answer, memory

    /// The saved microphone when it is connected; nil = system default.
    var chosenMicrophone: UInt32? {
        guard companion.microphoneUID != nil else { return nil }
        return MicrophoneChoice.resolve(uid: companion.microphoneUID, in: microphones.inputDevices())?.id
    }

    func showAnswer(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, forcedMode == nil else { return }  // the first-run dry run shows its own result
        answer = t
        answerNote = nil
        answerIsProblem = false
    }

    /// What went wrong, in full, in the dialogue window and answer card.
    func showProblem(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        answer = t
        answerNote = nil
        answerIsProblem = true
        overlay.model.set(state: .error, text: t)
        orbDialogueOpen = true
    }

    /// The companion says it in a few words (40 characters at most), the
    /// bubble next to it and the card say it in full.
    func notify(_ n: CompanionNotice, state: BuddyState) {
        showProblem(n.full)  // the whole reason, on the card
        overlay.model.set(state: state, text: n.short)
        overlay.model.say(n.full)
    }

    /// The connection dropped: say so, and try again by itself on the
    /// policy's schedule. After the last try it says it gave up, and the
    /// next request (or Settings) tries again.
    func recover(after why: String) {
        guard disclosureAccepted else {
            reconnectAttempt = 0
            return
        }
        reconnectAttempt += 1
        guard let delay = reconnectPolicy.delay(before: reconnectAttempt) else {
            reconnectAttempt = 0
            notify(.gaveUp(reason: why, tries: reconnectPolicy.tries), state: .error)
            return
        }
        notify(.reconnecting(reason: why, attempt: reconnectAttempt, of: reconnectPolicy.tries), state: .error)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.reconnectAttempt > 0 else { return }
            self.connect()
        }
        reconnectWork = work
        scheduleReconnect(delay, work)
    }

    /// Runs a retry after its delay; replaced in tests so it runs at once.
    lazy var scheduleReconnect: (Double, DispatchWorkItem) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func copyAnswer() {
        guard let answer else { return }
        answerNote = AnswerActions.copy(answer, to: pasteboard) ? "Copied" : "Could not copy"
    }

    /// Type the answer into the focused field of the app the user was in.
    /// The brain runs it as a `type` command through the safety gate, in the
    /// current mode (Dry run only shows it). The popover closes first so
    /// focus goes back to that app.
    func insertAnswer(after delay: TimeInterval = 0.35) {
        guard let answer else { return }
        guard let session, status == .connected else {
            answerNote = "Not connected to the brain."
            return
        }
        NSApp.deactivate()
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.session === session else { return }
            self.insertPending = session.insertAnswer(answer)
            self.answerNote = self.insertPending ? "Inserting" : "Nothing to insert"
        }
    }

    /// An Insert waits for its `type` command or for the brain's error.
    var insertPending = false

    func insertFinished(ok: Bool, dryRun: Bool) {
        guard insertPending else { return }
        insertPending = false
        answerNote = !ok ? "Insert did not run" : dryRun ? "Dry run: planned, nothing typed" : "Inserted"
    }

    /// Task ids of this session already in memory (ids restart per brain session).
    var rememberedTaskIDs = Set<String>()

    func remember(task: String) {
        memory.record(task: task)
        sendMemory()
    }

    /// The planner context for the brain: the memory when on, else "".
    var memoryContext: String { companion.memoryEnabled ? memory.context() : "" }

    func sendMemory() {
        guard status == .connected else { return }
        session?.setMemory(memoryContext)
    }

    func clearMemory() {
        try? memory.clear()
        sendMemory()
        objectWillChange.send()
    }

    // MARK: - Task bookkeeping

    func taskUpdated(_ t: TaskUpdated) {
        let runKey = TaskBook.run(session: brainSession, task: t.task_id)
        let previousState = tasks.first { $0.run == runKey }?.state
        TaskBook.update(t, session: brainSession, mode: effectiveMode.rawValue, in: &tasks)
        if t.state == "active", previousState != "active" { planNext = false }  // the switch covers one request
        // Task ids restart with each brain session; this set is cleared on connect.
        if MemoryPolicy.remembers(t, memoryOn: companion.memoryEnabled, firstRun: forcedMode != nil),
           rememberedTaskIDs.insert(t.task_id).inserted {
            remember(task: t.title)
        }
        HistoryStore.save(tasks, session: brainSession)
        // Always report task failure, give-up, or completion clearly in the Dialogue window.
        if previousState != t.state && forcedMode == nil {
            if t.state == "stopped" || t.state == "failed" {
                if userStoppedRuns.remove(runKey) == nil {
                    let note = t.notes?.last?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let reason = (note?.isEmpty == false ? note! : nil)
                        ?? (answerIsProblem ? answer : nil)
                        ?? "The task stopped before it could finish."
                    showProblem(reason)
                }
            } else if t.state == "done" {
                if let summary = t.notes?.last?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                    showAnswer(summary)
                }
            }
        }
        demoProgress(t)
    }

    func commandDone(_ c: WireCommand, _ out: ExecOutcome) {
        let baseText = Step.words(for: c.line)
        let text = out.ok ? baseText : "Failed: \(baseText)"
        var s = Step(id: c.cmd_id, line: c.line, text: text, status: out.ok ? .done : .failed, ok: out.ok, via: out.via, error: out.error)
        if let w = confirmStarted.removeValue(forKey: c.cmd_id) { s.waitedMs = Date().timeIntervalSince(w) * 1000 }
        TaskBook.record(s, session: brainSession, in: &tasks)
    }

    func clock(_ c: ClockReport) {
        guard let (i, j) = TaskBook.stepIndex(cmd: c.cmd_id, session: brainSession, in: tasks) else { return }
        tasks[i].steps[j].see = c.obs
        tasks[i].steps[j].send = c.net
        tasks[i].steps[j].think = c.inf
        tasks[i].steps[j].act = c.disp
        tasks[i].steps[j].app = c.app
        tasks[i].steps[j].check = c.fb
        HistoryStore.save(tasks, session: brainSession)
    }
}

extension Step {
    /// Plain words for a command line ("click 712 116" -> "Clicked").
    static func words(for line: String) -> String {
        guard let c = CommandParser.parse(line)?.command else { return line }
        switch c {
        case .type(let t): return "Typed \"\(t)\""
        case .click: return "Clicked"
        case .double: return "Double-clicked"
        case .press(let k): return "Pressed \(k.joined(separator: "+"))"
        case .scroll: return "Scrolled"
        case .drag: return "Dragged"
        case .stroke(let s): return s.points.count > 2 ? "Drew a stroke" : "Dragged"
        case .react(let s): return "Played by itself for up to \(s.seconds) s"
        case .move: return "Moved"
        case .wait(let ms): return "Waited \(ms) ms"
        case .say(let t): return "Said \"\(t)\""
        case .done(let t): return t.isEmpty ? "Done" : t
        case .inspect: return "Looked closer"
        case .pressElement: return "Pressed"
        case .typeElement(_, let t): return "Typed \"\(t)\""
        case .focusElement: return "Focused"
        case .open(let name): return "Opened \(name)"
        case .pointAt(_, _, let l), .pointElement(_, let l): return l.isEmpty ? "Pointed" : "Pointed at \"\(l)\""
        case .draw(let d): return DrawWords.done(d)
        case .clearInk: return "Cleared the drawings"
        default: return line
        }
    }
}

enum HistoryStore {
    /// Off for `--self-test`: its dry run never reads or joins the user's history.
    static var enabled = true
    static var url: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Colleo")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }
    static func load() -> [TaskRecord] {
        guard enabled, let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([TaskRecord].self, from: d)) ?? []
    }
    static func save(_ t: [TaskRecord], session: String?) {
        guard enabled else { return }
        if let d = try? JSONEncoder().encode(TaskBook.retainingHistory(t, session: session)) { try? d.write(to: url, options: .atomic) }
    }
}

/// Permission checks; none of these prompt.
final class PermissionsModel: ObservableObject {
    @Published var screen = CGPreflightScreenCaptureAccess()
    @Published var accessibility = AXIsProcessTrusted()
    // Microphone state lives in MicrophonePermission (ColleoClient/Audio.swift).
    private var timer: Timer?

    func poll() {
        stopPolling()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func stopPolling() {
        timer?.invalidate()
        timer = nil
    }
    func refresh() {
        screen = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
    }
    /// This app's grants as `InputReadiness` reads them (no prompt).
    static var current: InputReadiness.Permissions {
        let mic: InputReadiness.Microphone = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .allowed
        case .denied: .denied
        case .restricted: .restricted
        default: .notAsked
        }
        return InputReadiness.Permissions(screenRecording: CGPreflightScreenCaptureAccess(),
                                          accessibility: AXIsProcessTrusted(), microphone: mic)
    }
    /// Accessibility, Screen Recording and Microphone are all allowed (no prompt).
    static var allGranted: Bool {
        AXIsProcessTrusted() && CGPreflightScreenCaptureAccess()
            && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
    static func open(_ pane: String) {
        // macOS lists an app under a privacy setting only after the app has asked for it.
        switch pane {
        case "Privacy_Microphone":
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
                return
            }
        case "Privacy_ScreenCapture":
            if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        case "Privacy_Accessibility":
            if !AXIsProcessTrusted() {
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
        default: break
        }
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(u) }
    }
}
