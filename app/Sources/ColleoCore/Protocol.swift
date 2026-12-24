import Foundation

/// Client <-> brain wire contract (protocol v1).
public enum EventType {
    // client -> brain
    public static let sessionCreate = "session.create"
    public static let inputTextAppend = "input.text.append"
    public static let inputAudioEnd = "input.audio.end"
    public static let commandResults = "computer.command.results"
    public static let inputNack = "computer.input.nack"
    public static let taskActivate = "task.activate"
    public static let taskDismiss = "task.dismiss"
    public static let taskFinish = "task.finish"
    public static let confirmReply = "confirm.reply"
    public static let decisionReply = "decision.reply"
    public static let clarifyReply = "clarify.reply"
    public static let clientState = "client.state"
    public static let takeoverReply = "takeover.reply"
    public static let takeoverSet = "takeover.set"
    public static let browserInput = "browser.input"
    public static let planSet = "plan.set"
    public static let planReply = "plan.reply"
    public static let teamCommand = "team.command"
    public static let taskPause = "task.pause"
    public static let taskResume = "task.resume"
    public static let speechResult = "speech.result"
    public static let decideReply = "decide.reply"
    public static let judgeReply = "judge.reply"
    public static let settingsState = "settings.state"
    public static let mediaFrameMeta = "media.frame.meta"
    public static let liveStart = "live.start"
    public static let liveStop = "live.stop"
    public static let axResult = "ax.result"
    public static let axElements = "ax.elements"
    /// The user's local memory as short planner context ("" = none).
    public static let memorySet = "memory.set"
    public static let routinesSet = "routines.set"
    /// Type an answer into the focused field (safety gate and mode apply).
    public static let answerInsert = "answer.insert"
    /// The user cleared, dismissed or paused drawings, or one moved (docs/draw.md).
    public static let drawEvent = "draw.event"
    // brain -> client
    public static let liveState = "live.state"
    public static let liveTranscript = "live.transcript"
    public static let liveActivity = "live.activity"
    public static let axQuery = "ax.query"
    public static let sessionCreated = "session.created"
    public static let labelUpdated = "computer.label.updated"
    public static let browserView = "browser.view"
    public static let commands = "computer.commands"
    public static let safetyStarted = "computer.safety.started"
    public static let safetyFinished = "computer.safety.finished"
    public static let confirmRequest = "confirm.request"
    public static let decisionRequest = "decision.request"
    public static let clarifyRequest = "clarify.request"
    public static let takeoverRequest = "takeover.request"
    public static let runState = "run.state"
    public static let screenNeed = "screen.need"
    public static let voiceRouted = "voice.routed"
    public static let planUpdated = "plan.updated"
    public static let teamUpdated = "team.updated"
    public static let teamNews = "team.news"
    public static let teamVoice = "team.voice"
    public static let teamDesk = "team.desk"
    public static let teamMemory = "team.memory"
    public static let teamPhone = "team.phone"
    public static let phoneLocal = "phone.local"
    public static let phoneHands = "phone.hands"
    public static let phoneFilm = "phone.film"
    public static let requestClosed = "request.closed"
    public static let speechRequest = "speech.request"
    public static let decideRequest = "decide.request"
    public static let judgeRequest = "judge.request"
    public static let settingsSet = "settings.set"
    public static let inkDraw = "ink.draw"
    public static let say = "say"
    public static let taskUpdated = "task.updated"
    public static let clockReport = "clock.report"
    public static let error = "error"
}

/// `{"type", "id", "session", "ts", "data"}`.
public struct Envelope: Codable, Equatable, Sendable {
    public var type: String
    public var id: String
    public var session: String?
    public var ts: Double
    public var data: JSONValue

    public init(type: String, id: String = Envelope.newID(), session: String? = nil, ts: Double, data: JSONValue = [:]) {
        self.type = type
        self.id = id
        self.session = session
        self.ts = ts
        self.data = data
    }

    public static func newID() -> String {
        "evt_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(20).lowercased()
    }

    public func encoded() throws -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try enc.encode(self), as: UTF8.self)
    }

    public static func decode(_ text: String) throws -> Envelope {
        try JSONDecoder().decode(Envelope.self, from: Data(text.utf8))
    }

    /// Decode `data` into a typed payload.
    public func payload<T: Decodable>(_ type: T.Type) throws -> T { try data.decode(type) }
}

// MARK: - Typed payloads (client -> brain)

public struct DisplayInfo: Codable, Equatable, Sendable {
    public var id: UInt32
    public var width_pt: Double
    public var height_pt: Double
    public var scale: Double
    public var origin: [Double]  // [x, y] in Quartz global points (top-left origin)

    public init(id: UInt32, widthPt: Double, heightPt: Double, scale: Double, originX: Double, originY: Double) {
        self.id = id
        self.width_pt = widthPt
        self.height_pt = heightPt
        self.scale = scale
        self.origin = [originX, originY]
    }
}

public enum InputMode: String, Codable, CaseIterable, Sendable {
    case dryRun = "dry-run"
    case background
    case drive
    /// Explain, point and draw; never act. The executor refuses every acting
    /// command in this mode (Command.isGuideSafe) and posts no OS event.
    case guide
}

public struct SessionCreate: Codable, Equatable, Sendable {
    public var client: String
    public var displays: [DisplayInfo]
    public var modes: [String]
    public var mode: String
    public var input_backend: String
    public var target_app: String?
    /// "screen" (whole display) or "app" (Private mode: only target_app's windows).
    public var capture: String?
    /// false: the user turned confirmations off; the brain asks only before
    /// quitting an app or closing a window or tab.
    public var confirmations: Bool?
    /// Optional features this client implements: "ax.query", "live", "voice.out",
    /// "draw" (shapes, ink and the answer card), "draw.visible" (drawings are in the frames).
    public var capabilities: [String]?
    /// A second session for one colleague's work in target_app (team.desk).
    public var colleague: String?

    public init(client: String = Colleo.clientName, displays: [DisplayInfo], mode: InputMode, inputBackend: String, targetApp: String? = nil,
                capture: CaptureMode = .defaultMode, confirmations: Bool = true,
                capabilities: [String]? = Colleo.capabilities, colleague: String? = nil) {
        self.colleague = colleague
        self.client = client
        self.displays = displays
        self.modes = mode == .dryRun ? ["dry-run"] : ["dry-run", mode.rawValue]
        self.mode = mode.rawValue
        self.input_backend = inputBackend
        self.target_app = targetApp
        self.capture = capture.rawValue
        self.confirmations = confirmations ? nil : false
        self.capabilities = capabilities
    }
}

// MARK: - Live mode (README: Live mode)

/// Live backends the app may start. Untested ones (the Qwen Omni stub) and
/// the offline fake stay reachable from `colleo-client` for development only.
public enum LiveProviders {
    public static let appDefault = "gemini-live:gemini-live-1"
    public static let antigravityDefault = "antigravity-live:auto"
    public static let appVendors: Set<String> = [
        "gemini-live", "gemini", "gemini-duplex",
        "openai-realtime", "realtime", "openai",
        "antigravity-live", "agy-live", "antigravity", "agy",
    ]

    /// Continuous voice for every model (src/colleo/server/voice.py).
    public static let onThisMac = "voice:mac"
    public static let throughProvider = "voice:provider"

    /// `spec` when the app may use it, else the default.
    public static func forApp(_ spec: String?) -> String {
        guard let s = spec, let vendor = s.split(separator: ":").first.map(String.init),
              appVendors.contains(vendor.lowercased()), AntigravityPlan.planner || !isAntigravity(s) else { return appDefault }
        return s
    }

    /// True when the Live backend uses the user's Antigravity subscription (`agy`) with no API key.
    public static func isAntigravity(_ spec: String?) -> Bool {
        guard let vendor = spec?.split(separator: ":").first?.lowercased() else { return false }
        return ["antigravity-live", "agy-live", "antigravity", "agy"].contains(vendor)
    }
}

/// A speech model the brain can run on this Mac (src/colleo/audio/local_speech.py).
public struct LocalSpeechModel: Equatable, Sendable, Identifiable {
    public let id: String  // the brain's --stt spec
    public let name: String
    public let size: String
    public let note: String

    public static let all: [LocalSpeechModel] = [
        .init(id: "parakeet:v3", name: "Parakeet v3", size: "670 MB",
              note: "Accurate and quick, 25 European languages."),
        .init(id: "canary:180m-flash", name: "Canary 180M Flash", size: "580 MB",
              note: "Fastest, but misses more words. English, French, German or Spanish. Uses your Mac's language by default."),
        .init(id: "whisper:small", name: "Whisper Small", size: "250 MB",
              note: "Smallest, 99 languages. About 2 s a sentence on an Intel Mac; weak on single words."),
        .init(id: "whisper:turbo", name: "Whisper Turbo", size: "1.1 GB",
              note: "Accurate, 99 languages. Slow without a recent Mac: about 10 s a sentence on Intel. Uses up to 4 GB of memory."),
    ]

    /// Apple's speech recognition: part of macOS, so nothing to download or remove.
    public static let apple = LocalSpeechModel(id: "apple", name: "Apple Speech", size: "Built in",
                                               note: "Part of macOS, light on any Mac. Your language and English, no key.")

    /// Suggested for this Mac: the built-in one below 16 GB of memory.
    public static func suggested(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> String {
        memory < 16 << 30 ? apple.id : defaultID
    }

    /// The saved choice, or nil (cloud) when it names no model here.
    public static func named(_ id: String?) -> LocalSpeechModel? { ([apple] + all).first { $0.id == id } }

    /// `speech-model status` lines: "<spec> ready" or "<spec> missing".
    public static func status(line: String) -> (id: String, state: SpeechModelState)? {
        let parts = line.split(separator: " ").map(String.init)
        guard parts.count == 2, named(parts[0]) != nil, let s = SpeechModelState(line: parts[1]) else { return nil }
        return (parts[0], s)
    }
}

/// One line of `colleo speech-model install` output.
public enum SpeechModelState: Equatable, Sendable {
    case checking, unavailable, missing, ready
    case downloading(Double)
    case failed(String)

    public init?(line: String) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts.first {
        case "unavailable": self = .unavailable
        case "missing": self = .missing
        case "ready": self = .ready
        case "progress":
            guard parts.count == 2, let p = Double(parts[1]) else { return nil }
            self = .downloading(min(1, max(0, p)))
        case "error": self = .failed(parts.count == 2 ? parts[1] : "The speech model could not be installed.")
        default: return nil
        }
    }

    /// Why `colleo speech-model remove` failed, or nil when it removed the
    /// model (exit status 0). The tool prints `error <reason>` and exits 1
    /// when files stay behind; without such a line the reason is a general one.
    public static func removalError(succeeded: Bool, output: [String]) -> String? {
        if succeeded { return nil }
        for line in output.reversed() where line.hasPrefix("error ") {
            if case .failed(let why)? = SpeechModelState(line: line), !why.isEmpty { return why }
        }
        return "The speech model could not be removed."
    }
}

public struct LiveStart: Codable, Equatable, Sendable {
    public var provider: String?
    /// Play the live model's voice. Spoken replies are opt-in: the brain sends
    /// no voice unless this is true.
    public var speak: Bool?
    /// A quick call: the line stays open and what the user says is meant for Colleo.
    public var call: Bool?
    public init(provider: String? = nil, speak: Bool? = nil, call: Bool? = nil) {
        self.provider = provider
        self.speak = speak
        self.call = call
    }
}

public struct LiveState: Codable, Equatable, Sendable {
    public var on: Bool
    public var provider: String?
    public var fps: Double?
    public var error: String?
}

public struct LiveTranscript: Codable, Equatable, Sendable {
    public var role: String  // user | agent
    public var text: String
    public var final: Bool?
}

public struct LiveActivity: Codable, Equatable, Sendable {
    public var who: String  // user | agent
    public var active: Bool
    public var interrupted: Bool?
}

public struct AXQuery: Codable, Equatable, Sendable {
    public var query_id: String
    public var app: String?
}

/// One actionable element, frame in screenshot pixels of the latest frame.
public struct AXElementInfo: Codable, Equatable, Sendable {
    public var role: String
    public var title: String?
    public var label: String?
    public var placeholder: String?
    public var id: String?
    public var value: String?
    public var x: Int
    public var y: Int
    public var w: Int
    public var h: Int
    /// Element-table id (`ax.elements` only).
    public var n: Int?
    /// false when the element is disabled (`ax.elements` only; omitted when enabled).
    public var enabled: Bool?
    /// AX help text (tooltip): the name of many icon buttons.
    public var help: String?
    /// For an element with no name: its nearest named ancestor (not a window).
    public var ancestor: String?
    /// The title and text of the sheet, dialog or alert it sits in.
    public var dialog: String?
    /// The open menu, popover, sheet or dialog it sits in (`ElementContext.layer`), on top of the app.
    public var layer: String?
    public init(role: String, title: String? = nil, label: String? = nil, placeholder: String? = nil, id: String? = nil, value: String? = nil,
                x: Int, y: Int, w: Int, h: Int, n: Int? = nil, enabled: Bool? = nil,
                help: String? = nil, ancestor: String? = nil, dialog: String? = nil, layer: String? = nil) {
        self.n = n
        self.layer = layer
        self.enabled = enabled
        self.help = help
        self.ancestor = ancestor
        self.dialog = dialog
        self.role = role
        self.title = title
        self.label = label
        self.placeholder = placeholder
        self.id = id
        self.value = value
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}

public struct AXResult: Codable, Equatable, Sendable {
    public var query_id: String
    public var app: String?
    public var elements: [AXElementInfo]
    /// The app's window rectangles [x, y, w, h] in frame pixels.
    public var windows: [[Int]]?
    /// [width, height] of the frame these pixel coordinates belong to.
    public var frame: [Int]?
    public init(queryID: String, app: String?, elements: [AXElementInfo], windows: [[Int]]? = nil, frame: [Int]? = nil) {
        query_id = queryID
        self.app = app
        self.elements = elements
        self.windows = windows
        self.frame = frame
    }
}

/// `ax.elements`: the target app's numbered element table, pushed after the
/// frame it was read for. `unchanged: true` (no `elements`) says table
/// `table` still holds for frame `frame_seq`.
public struct AXElements: Codable, Equatable, Sendable {
    public var table: String
    public var frame_seq: UInt32
    public var frame: [Int]  // [w, h] of the frame the rects are in
    public var elements: [AXElementInfo]?
    public var truncated: Bool?
    public var unchanged: Bool?
    public init(table: String, frameSeq: UInt32, frame: [Int], elements: [AXElementInfo]?, truncated: Bool? = nil, unchanged: Bool? = nil) {
        self.table = table
        frame_seq = frameSeq
        self.frame = frame
        self.elements = elements
        self.truncated = truncated
        self.unchanged = unchanged
    }
}

public struct CommandResult: Codable, Equatable, Sendable {
    public var cmd_id: String
    public var ok: Bool
    public var at: Double
    public var error: String?
    public var observed: JSONValue?

    public init(cmdID: String, ok: Bool, at: Double, error: String? = nil, observed: JSONValue? = nil) {
        self.cmd_id = cmdID
        self.ok = ok
        self.at = at
        self.error = error
        self.observed = observed
    }
}

public struct CommandResults: Codable, Equatable, Sendable {
    public var results: [CommandResult]
    public init(results: [CommandResult]) { self.results = results }
}

public enum NackScope: String, Codable, Sendable {
    case userInput = "user-input"
    case escape
    case permission
}

public struct InputNack: Codable, Equatable, Sendable {
    public var scope: NackScope
    public var cmd_ids: [String]
    public var released: [String]
    public init(scope: NackScope, cmdIDs: [String], released: [String]) {
        self.scope = scope
        self.cmd_ids = cmdIDs
        self.released = released
    }
}

/// A typed request. `replay: true` (History's "Replay in Dry-run") starts it
/// as a model task (origin "model"): a replayed title may be model text, so
/// it never becomes a remembered task or preference. Absent = typed by the user.
public struct InputTextAppend: Codable, Equatable, Sendable {
    public var text: String
    public var replay: Bool?
    public var routine_only: Bool? = nil
    /// The app's on-device transcript of a push to talk the brain could not
    /// transcribe: handled as speech (docs/PROTOCOL.md).
    public var spoken: Bool? = nil
    public init(text: String, replay: Bool? = nil, spoken: Bool? = nil) {
        self.text = text
        self.replay = replay
        self.spoken = spoken
    }
}

/// The user (or the client) changed the model's drawings: cleared, dismissed,
/// moved with a window, paused or resumed. One feedback line for the planner.
public struct DrawEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case cleared, dismissed, moved, paused, resumed }
    public var kind: String
    public var ids: [String]?
    public var by: String?
    public init(kind: Kind, ids: [String] = [], byUser: Bool = true) {
        self.kind = kind.rawValue
        self.ids = ids.isEmpty ? nil : Array(ids.prefix(32))
        self.by = byUser ? "user" : "client"
    }
}

public struct ConfirmReply: Codable, Equatable, Sendable {
    public var confirm_id: String
    public var approved: Bool
    public init(confirmID: String, approved: Bool) {
        self.confirm_id = confirmID
        self.approved = approved
    }
}

public struct DecisionReply: Codable, Equatable, Sendable {
    public var decision_id: String
    public var choice: Int?
    public var label: String?
    public init(decisionID: String, choice: Int?, label: String? = nil) {
        self.decision_id = decisionID
        self.choice = choice
        self.label = label
    }
}

public struct ClarifyReply: Codable, Equatable, Sendable {
    public var clarify_id: String
    public var text: String?
    public init(clarifyID: String, text: String?) {
        self.clarify_id = clarifyID
        self.text = text
    }
}

/// The agent asks to use the user's real pointer and keyboard for this task.
public struct TakeoverRequest: Codable, Equatable, Sendable {
    public var takeover_id: String
    public var cmd_id: String?
    public var reason: String
    public var countdown_s: Double
}

public struct TakeoverReply: Codable, Equatable, Sendable {
    public var takeover_id: String
    public var approved: Bool
    public init(takeoverID: String, approved: Bool) {
        self.takeover_id = takeoverID
        self.approved = approved
    }
}

/// The user turns mouse takeover on or off for this task (or the next one).
public struct TakeoverSet: Codable, Equatable, Sendable {
    public var on: Bool
    public init(on: Bool) { self.on = on }
}

/// The Plan switch: make a work plan for the next request, whatever its size.
public struct PlanSet: Codable, Equatable, Sendable {
    public var on: Bool
    public init(on: Bool) { self.on = on }
}

/// One waiting step in the user's edit of a plan.
public struct PlanEdit: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// The colleague who does it, in a plan for the team.
    public var who: String?
    /// The tool and model for this step alone; empty: the colleague's own.
    public var engine: String?
    public var model: String?
    public init(id: String, title: String, who: String? = nil, engine: String? = nil, model: String? = nil) {
        self.id = id
        self.title = title
        self.who = who
        self.engine = engine
        self.model = model
    }
}

/// The user's word on the work plan (docs/PROTOCOL.md).
public struct PlanReply: Codable, Equatable, Sendable {
    public enum Action: String, Sendable { case start, cancel, edit, revise }
    public var plan_id: String
    public var action: String
    public var rev: Int?
    public var steps: [PlanEdit]?
    public var text: String?
    public init(planID: String, action: Action, rev: Int? = nil, steps: [PlanEdit]? = nil, text: String? = nil) {
        self.plan_id = planID
        self.action = action.rawValue
        self.rev = rev
        self.steps = steps
        self.text = text
    }
}

/// A smaller thing done inside a step of the plan.
public struct PlanDetail: Codable, Equatable, Sendable {
    public var text: String
    public var done: Bool
    public init(text: String, done: Bool = false) {
        self.text = text
        self.done = done
    }
}

/// A high-level step of the plan.
public struct PlanStep: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var status: String  // pending | active | done | failed | skipped
    public var origin: String  // plan | fix | added
    public var details: [PlanDetail]
    public var note: String?
    /// The colleague who does it, in a plan for the team.
    public var who: String?
    /// The tool and model for this step alone; nil: the colleague's own.
    public var engine: String?
    public var model: String?
    public init(id: String, title: String, status: String = "pending", origin: String = "plan",
                details: [PlanDetail] = [], note: String? = nil, who: String? = nil, engine: String? = nil, model: String? = nil) {
        self.who = who
        self.engine = engine
        self.model = model
        self.id = id
        self.title = title
        self.status = status
        self.origin = origin
        self.details = details
        self.note = note
    }
}

/// The whole work plan, after every change.
public struct PlanUpdated: Codable, Equatable, Sendable {
    public var plan_id: String
    public var task_id: String
    public var rev: Int
    public var state: String  // asking | drafting | review | running | fixing | waiting | done | stopped
    public var title: String
    public var summary: String
    public var assumptions: [String]
    public var steps: [PlanStep]
    public var note: String?
    public init(planID: String, taskID: String, rev: Int, state: String, title: String, summary: String = "",
                assumptions: [String] = [], steps: [PlanStep] = [], note: String? = nil) {
        self.plan_id = planID
        self.task_id = taskID
        self.rev = rev
        self.state = state
        self.title = title
        self.summary = summary
        self.assumptions = assumptions
        self.steps = steps
        self.note = note
    }

    public var over: Bool { state == "done" || state == "stopped" }
    /// The work has begun: this is what the sticky note follows.
    public var underWay: Bool { ["running", "fixing", "waiting"].contains(state) }
    /// Steps that count towards the progress: a failed one was replaced by its repair.
    public var counted: [PlanStep] { steps.filter { $0.status != "failed" } }
    public var doneCount: Int { steps.filter { $0.status == "done" || $0.status == "skipped" }.count }
}

/// Whether the brain needs pictures of the screen now, and how many a second.
public struct ScreenNeed: Codable, Equatable, Sendable {
    public var on: Bool
    public var fps: Int?
    public init(on: Bool, fps: Int? = nil) {
        self.on = on
        self.fps = fps
    }
}

/// The task was paused or resumed, or mouse takeover began or ended.
public struct RunState: Codable, Equatable, Sendable {
    public var paused: Bool
    public var takeover: Bool
    public var reason: String?  // user | input
    public init(paused: Bool = false, takeover: Bool = false, reason: String? = nil) {
        self.paused = paused
        self.takeover = takeover
        self.reason = reason
    }
}

/// What became of words the user said while a task was running.
public struct VoiceRouted: Codable, Equatable, Sendable {
    public var route: String  // stop | steer | queue | question
    public var text: String
}

/// Transcribe these microphone frames on this Mac (both ends included).
public struct SpeechRequest: Codable, Equatable, Sendable {
    public var utterance_id: String
    public var from_seq: UInt32
    public var to_seq: UInt32
    /// A recording the app does not have (base64 PCM16, 24 kHz mono).
    public var audio: String?
    public var rate: Int?
}

/// What kind of action is this step? For the model on this Mac.
public struct JudgeRequest: Codable, Equatable, Sendable {
    public var judge_id: String
    public var step: String
    public var task: String
}

public struct JudgeReply: Codable, Equatable, Sendable {
    public var judge_id: String
    public var kind: String?
    public init(judgeID: String, kind: String?) {
        self.judge_id = judgeID
        self.kind = kind
    }
}

/// One choice for the decision model on this Mac: which control to press, or
/// what the user's words mean.
public struct DecideRequest: Codable, Equatable, Sendable {
    public var decide_id: String
    public var question: String
    public var options: [String]
    public var text: String
}

public struct DecideReply: Codable, Equatable, Sendable {
    public var decide_id: String
    /// One for each option, in the same order; nil when the model gave no answer.
    public var probabilities: [Double]?
    public init(decideID: String, probabilities: [Double]?) {
        self.decide_id = decideID
        self.probabilities = probabilities
    }
}

/// The settings a paired phone may see and change.
public struct SettingsState: Codable, Equatable, Sendable {
    public var items: [JSONValue]
    public init(items: [JSONValue]) { self.items = items }
}

public struct SettingsSet: Codable, Equatable, Sendable {
    public var key: String
    public var value: JSONValue
    public init(key: String, value: JSONValue) {
        self.key = key
        self.value = value
    }
}

public struct SpeechResult: Codable, Equatable, Sendable {
    public var utterance_id: String
    public var text: String?
    public init(utteranceID: String, text: String?) {
        self.utterance_id = utteranceID
        self.text = text
    }
}

public struct ClientState: Codable, Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public init(x: Double, y: Double) { self.x = x; self.y = y }
    }
    /// The element with keyboard focus in the target app (the frontmost app
    /// without a target): what Space or Return would press. `context` is the
    /// title and text of the dialog around it. Never a field's value.
    public struct Focus: Codable, Equatable, Sendable {
        public var role: String
        public var title: String
        public var context: String?
        /// cmd_id of the last command the client had run when it read this focus.
        public var after_cmd: String?
    }
    public var held: [String]
    public var frontmost_app: String?
    /// The bundle id of the app `frontmost_app` names, under the same rule.
    public var frontmost_bundle: String? = nil
    public var pointer: Point
    public var ax_focus: Focus?
    /// While the app holds every frame (a password field it cannot hide,
    /// or no Accessibility access): the reason, and since when (session clock).
    public var frames_held: String? = nil
    public var frames_held_since: Double? = nil
    public init(held: [String], frontmostApp: String?, pointerX: Double, pointerY: Double, axFocus: (role: String, title: String)? = nil,
                focusContext: String? = nil, focusAfterCmd: String? = nil) {
        self.held = held
        self.frontmost_app = frontmostApp
        self.pointer = Point(x: pointerX, y: pointerY)
        let context = focusContext.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        self.ax_focus = axFocus.map { Focus(role: $0.role, title: $0.title, context: context, after_cmd: focusAfterCmd) }
    }
}

public struct FrameMeta: Codable, Equatable, Sendable {
    public var seq: UInt32
    public var width: Int
    public var height: Int
    public var display: UInt32
    public var scale: Double
    public var changed_rect: [Int]?  // [x, y, w, h] in frame pixels; [] = unchanged (heartbeat)
    /// Screen area the frame shows, `[x, y, w, h]` in global points, when it is
    /// a crop (the target app's windows) rather than the whole display.
    public var region: [Double]?
    /// Target-app capture: the number of the app's windows in the frame. A
    /// change (a dialog or sheet opened) always matters, however small.
    public var windows: Int?
    /// When the pixels were captured (session clock, never after the frame's
    /// ts). The brain counts a frame captured after a command's `at` as
    /// showing it, even when the frame arrives before the acknowledgement.
    public var captured: Double?
    public init(seq: UInt32, width: Int, height: Int, display: UInt32, scale: Double, changedRect: [Int]?, region: [Double]? = nil,
                windows: Int? = nil, captured: Double? = nil) {
        self.seq = seq
        self.width = width
        self.height = height
        self.display = display
        self.scale = scale
        self.changed_rect = changedRect
        self.region = region
        self.windows = windows
        self.captured = captured
    }
}

// MARK: - Typed payloads (brain -> client)

public struct SessionCreated: Codable, Equatable, Sendable {
    public var routines: Bool? = nil
    public var session: String
    public var brain: String?
    public var provider: String?
    public var decider: String?
    /// The brain's speech-to-text spec. Absent from older brains.
    public var stt: String? = nil
    /// The brain's speech-to-text runs on this Mac (whisper-local). Absent from older brains.
    public var voice_local: Bool?
    /// The brain's half of the owner proof (BrainLaunch.ownerProof), only
    /// to the app that started it. Absent from any other brain.
    public var owner_proof: String? = nil
}

public enum AgentLabel: String, Codable, CaseIterable, Sendable {
    case listening = "Listening"
    case thinking = "Thinking"
    case working = "Working"
    case paused = "Paused"
    case waiting = "Waiting for you"
    case idle = "Idle"
}

/// What the background browser shows after a helper's steps.
public struct BrowserView: Codable, Equatable, Sendable {
    public var url: String
    public var title: String
    public var jpeg: String
    /// The colleague whose tab it is; nil: Colleo itself.
    public var who: String?
    /// One of the pictures that come while the stage is open.
    public var live: Bool?
    /// "stage": the helper shows this page; "ardia": it is in the user's Ardia now.
    public var place: String?
    /// What the user should do on the page; the helper waits for `done`.
    public var asks: String?
    public init(url: String, title: String, jpeg: String, who: String? = nil, live: Bool? = nil, place: String? = nil, asks: String? = nil) {
        self.url = url
        self.title = title
        self.jpeg = jpeg
        self.who = who
        self.live = live
        self.place = place
        self.asks = asks
    }
}

/// The stage with a helper's page: open or closed, the user's hand on it, and
/// done. The brain gives it to the page and keeps none of it.
public struct BrowserInput: Codable, Equatable, Sendable {
    public var kind: String
    public var who: String?
    public var x: Double?
    public var y: Double?
    public var dx: Double?
    public var dy: Double?
    public var clicks: Int?
    public var right: Bool?
    public var text: String?
    public var mods: [String]?
    public init(_ kind: String, who: String? = nil, x: Double? = nil, y: Double? = nil, dx: Double? = nil, dy: Double? = nil,
                clicks: Int? = nil, right: Bool? = nil, text: String? = nil, mods: [String]? = nil) {
        self.kind = kind
        self.who = who
        self.x = x
        self.y = y
        self.dx = dx
        self.dy = dy
        self.clicks = clicks
        self.right = right
        self.text = text
        self.mods = mods
    }
}

public struct LabelUpdated: Codable, Equatable, Sendable {
    public var label: String
    public var detail: String?
    /// Nothing on the screen is touched now (the background browser works, or the task only began).
    public var offscreen: Bool?
    public init(label: String, detail: String? = nil, offscreen: Bool? = nil) {
        self.label = label
        self.detail = detail
        self.offscreen = offscreen
    }
    public var known: AgentLabel { AgentLabel(rawValue: label) ?? .working }
}

public struct WireCommand: Codable, Equatable, Sendable {
    public struct Target: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var display: UInt32?
    }
    /// Element commands: the table the id was taken from.
    public struct ElementRef: Codable, Equatable, Sendable {
        public var table: String
        public var n: Int
        public init(table: String, n: Int) {
            self.table = table
            self.n = n
        }
    }
    /// `copy X Y W H`: the picture the brain cut from the frame, as a base64 PNG.
    public struct Picture: Codable, Equatable, Sendable {
        public var png: String
        public var width: Int?
        public var height: Int?
        public init(png: String, width: Int? = nil, height: Int? = nil) {
            self.png = png
            self.width = width
            self.height = height
        }
    }
    public var cmd_id: String
    public var line: String
    public var target: Target?
    public var mode: String?
    public var image: Picture?
    /// Newest frame seq the model had seen when it wrote this line.
    public var frame_seq: UInt32?
    public var element: ElementRef?
    /// The line took the brain's fast safety path: act through AX only, and
    /// refuse with `ax_focus_failed` rather than click or type at the
    /// element's centre when AX focus fails.
    public var ax_only: Bool?
    public init(cmdID: String, line: String, frameSeq: UInt32? = nil, mode: String? = nil, element: ElementRef? = nil,
                axOnly: Bool? = nil) {
        self.cmd_id = cmdID
        self.line = line
        self.frame_seq = frameSeq
        self.mode = mode
        self.element = element
        self.ax_only = axOnly
    }
}

public struct CommandsEvent: Codable, Equatable, Sendable {
    public var cmds: [WireCommand]
    public var turn: String?
    public var frame_seq: UInt32?
    public init(cmds: [WireCommand], turn: String? = nil, frameSeq: UInt32? = nil) {
        self.cmds = cmds
        self.turn = turn
        self.frame_seq = frameSeq
    }
}

public struct SafetyEvent: Codable, Equatable, Sendable {
    public var cmd_id: String
    public var risk: Double?
    public var outcome: String?
    public var reason: String?
    /// `computer.safety.started` for a line that acts at a point: where, in
    /// pixels of frame `frame_seq`. Feedback only (the overlay flies there).
    public var target: WireCommand.Target?
    public var frame_seq: UInt32?
    /// A second `computer.safety.finished` for a line that showed a target
    /// but was not sent after all (stale target, repeat guard, declined).
    public var withdrawn: Bool?
}

public struct ConfirmRequest: Codable, Equatable, Sendable {
    public var confirm_id: String
    public var cmd_id: String?
    public var summary: String
    public var countdown_s: Double
    public init(confirmID: String, cmdID: String?, summary: String, countdown: Double) {
        self.confirm_id = confirmID
        self.cmd_id = cmdID
        self.summary = summary
        self.countdown_s = countdown
    }
}

public struct DecisionRequest: Codable, Equatable, Sendable {
    public var decision_id: String
    public var cmd_id: String?
    public var prompt: String
    public var options: [String]
    public var countdown_s: Double
    public init(decisionID: String, cmdID: String?, prompt: String, options: [String], countdown: Double) {
        self.decision_id = decisionID
        self.cmd_id = cmdID
        self.prompt = prompt
        self.options = options
        self.countdown_s = countdown
    }
}

public struct ClarifyRequest: Codable, Equatable, Sendable {
    public var clarify_id: String
    public var cmd_id: String?
    public var prompt: String
    public var countdown_s: Double
    /// Show a folder picker; the answer is its path.
    public var folder: Bool? = nil
    public init(clarifyID: String, cmdID: String?, prompt: String, countdown: Double) {
        self.clarify_id = clarifyID
        self.cmd_id = cmdID
        self.prompt = prompt
        self.countdown_s = countdown
    }
}

public struct InkDraw: Codable, Equatable, Sendable {
    public var shape: String  // circle | rect | arrow | line | text | clear
    public var params: JSONValue
    public var color: String?
    public var ttl_ms: Int?
    public init(shape: String, params: JSONValue, color: String? = nil, ttlMs: Int? = nil) {
        self.shape = shape
        self.params = params
        self.color = color
        self.ttl_ms = ttlMs
    }
}

public struct SayEvent: Codable, Equatable, Sendable { public var text: String }

public struct RoutineStep: Codable, Equatable, Sendable {
    public var action: String
    public var role: String?
    public var label: String?
    public var word: Int?
}

public struct RoutinePlan: Codable, Equatable, Sendable {
    public var request: String
    public var target: String
    public var steps: [RoutineStep]
}

public struct NamedRoutine: Codable, Equatable, Sendable {
    public var name: String
    public var plan: RoutinePlan

    public init(name: String, plan: RoutinePlan) {
        self.name = name
        self.plan = plan
    }
}

public struct TaskUpdated: Codable, Equatable, Sendable {
    public var routine: RoutinePlan? = nil
    public var task_id: String
    public var state: String
    public var title: String
    public var notes: [String]?
    /// "user" when the user started it (typed, spoken, re-activated); "model"
    /// for a task the model added. Memory keeps only "user" tasks.
    public var origin: String?
    public init(taskID: String, state: String, title: String, notes: [String]? = nil, origin: String? = nil) {
        self.task_id = taskID
        self.state = state
        self.title = title
        self.notes = notes
        self.origin = origin
    }

    public var startedByUser: Bool { origin == "user" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Task ids may arrive as numbers (the Python task store uses ints).
        if let s = try? c.decode(String.self, forKey: .task_id) {
            task_id = s
        } else {
            task_id = String(try c.decode(Int.self, forKey: .task_id))
        }
        state = try c.decode(String.self, forKey: .state)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        if let list = try? c.decode([String].self, forKey: .notes) {
            notes = list
        } else if let one = try? c.decode(String.self, forKey: .notes) {
            notes = [one]
        } else {
            notes = nil
        }
        origin = try? c.decode(String.self, forKey: .origin)
        routine = try? c.decode(RoutinePlan.self, forKey: .routine)
    }
}

public struct ClockReport: Codable, Equatable, Sendable {
    public var cmd_id: String
    public var obs: Double?
    public var net: Double?
    public var inf: Double?
    public var line: Double?
    public var disp: Double?
    public var app: Double?
    public var fb: Double?
}

public struct ErrorEvent: Codable, Equatable, Sendable {
    public var code: String
    public var message: String
    /// Push to talk only: the brain could not transcribe the recording, so the
    /// app may transcribe its own copy on device (docs/PROTOCOL.md).
    public var speech_fallback: Bool?

    public init(code: String, message: String, speech_fallback: Bool? = nil) {
        self.code = code
        self.message = message
        self.speech_fallback = speech_fallback
    }
}

public enum Colleo {
    public static let version = "0.9.1"
    public static let clientName = "Colleo.app/0.9"
    /// Value put in kCGEventSourceUserData on every event Colleo posts, so the
    /// listen-only tap can tell agent input from user input. Same as the Python core.
    public static let eventTag: Int64 = 0x05C7_D1FE
    public static let defaultBrainURL = "ws://127.0.0.1:8765/v1/session"
    public static let capabilities = ["ax.query", "ax.elements", "live", "voice.out", "drag.path"]
    /// Instant commands that need no model or key (src/colleo/instant.py).
    public static let instantExamples = ["scroll down", "next tab", "zoom in", "open Safari", "again"]
}
