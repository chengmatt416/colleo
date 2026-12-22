import ColleoClient
import ColleoCore
import Foundation

/// The settings a paired phone may see and change. What gives away the real
/// pointer, macOS permissions, keys and "do not ask me" stay on the Mac.
extension AppState {
    private static func pick(_ key: String, _ group: String, _ title: String, _ value: String, _ options: [(String, String)],
                             restarts: Bool = false) -> JSONValue {
        .object(["key": .string(key), "group": .string(group), "title": .string(title), "kind": "pick", "value": .string(value),
                 "restarts": .bool(restarts),
                 "options": .array(options.map { .object(["value": .string($0.0), "title": .string($0.1)]) })])
    }

    private static func toggle(_ key: String, _ group: String, _ title: String, _ value: Bool, note: String = "", restarts: Bool = false) -> JSONValue {
        .object(["key": .string(key), "group": .string(group), "title": .string(title), "note": .string(note), "kind": "switch",
                 "value": .bool(value), "restarts": .bool(restarts)])
    }

    /// Models that work without a step at the Mac: a saved key or a plan that
    /// is signed in, from a company the user already agreed to.
    private var phoneProviders: [String] {
        BrainLaunch.providers.filter { p in
            if p.name == provider { return true }
            guard !p.scripted, p.name != "Local", p.name != AntigravityPlan.providerName else { return false }
            let ready = p.name == ChatGPTPlan.providerName ? chatgptSignIn.usable
                : p.name == ColleoAI.providerName ? ColleoAI.ready
                : p.keyAccount.map(keyIsSaved) ?? false
            guard ready else { return false }
            return consent.covers(Disclosure.recipients(provider: p.name, model: ModelChoice.preselectedModel(provider: p.name), liveProvider: nil,
                                                        openAIKey: keyIsSaved("OPENAI_API_KEY"), localBaseURL: localBaseURL,
                                                        voiceLocal: voiceStaysLocal, decider: deciderSpec, brainSpecs: [],
                                                        baseURL: { self.brainBaseURL(vendor: $0) }))
        }.map(\.name)
    }

    var settingsForPhone: [JSONValue] {
        let modes = [(InputMode.background, "Background"), (.guide, "Guide only")] + (mode == .drive ? [(.drive, "Your mouse")] : mode == .dryRun ? [(.dryRun, "Dry run")] : [])
        let pace = speed < 0.25 ? "0" : speed > 0.75 ? "1" : "0.5"
        var out = [
            Self.pick("mode", "How it works", "Input mode", mode.rawValue, modes.map { ($0.0.rawValue, $0.1) }, restarts: true),
            Self.pick("provider", "How it works", "Model", provider, phoneProviders.map { ($0, $0) }, restarts: true),
            Self.pick("speed", "How it works", "Speed", pace, [("0", "Careful"), ("0.5", "Normal"), ("1", "Fast")]),
            Self.pick("countdown", "Safety", "Wait for my answer", String(countdown), [("30", "30 seconds"), ("60", "1 minute"), ("90", "90 seconds"), ("120", "2 minutes")]),
        ]
        if confirmRisky, StepJudge.unavailable == nil {
            out.append(Self.toggle("smartSafety", "Safety", "Smart safety check", smartSafety, note: "Off: simple word rules decide what needs your OK.", restarts: true))
        }
        out.append(Self.toggle("planAutoAccept", "Work plans", "Start plans by themselves", planAutoAccept, note: "Risky steps ask either way."))
        if planAutoAccept {
            let known = [5, 10, 30, 60, 120], all = known.contains(planAutoSeconds) ? known : (known + [planAutoSeconds]).sorted()
            out.append(Self.pick("planAutoSeconds", "Work plans", "Time to review", String(planAutoSeconds), all.map { (String($0), "\($0) seconds") }))
        }
        return out + [
            Self.toggle("showPlanNote", "On the Mac's screen", "Progress note", showPlanNote),
            Self.toggle("showIsland", "On the Mac's screen", "Island at the top", team.showIsland),
            Self.toggle("showPreview", "On the Mac's screen", "Live preview", showPreview),
            Self.pick("dashboardMotion", "On the Mac's screen", "Dashboard animations", team.feel.rawValue, MotionFeel.allCases.map { ($0.rawValue, $0.title) }),
            Self.toggle("dashboardSounds", "On the Mac's screen", "Sound for big moments", team.teamSounds, note: "When a project is finished or needs you."),
            Self.toggle("drawingOn", "On the Mac's screen", "Draw guidance", drawingOn),
            Self.toggle("voiceOn", "Voice and memory", "Speak answers aloud on the Mac", voiceOn),
            Self.toggle("memory", "Voice and memory", "Remember what matters to you", companion.memoryEnabled),
        ]
    }

    /// Only a listed setting, with a value that was offered.
    func applyFromPhone(_ change: SettingsSet) {
        guard let item = settingsForPhone.first(where: { $0["key"]?.string == change.key }) else { return }
        if item["kind"]?.string == "switch" {
            guard let on = change.value.bool else { return }
            switch change.key {
            case "smartSafety": smartSafety = on
            case "planAutoAccept": planAutoAccept = on
            case "showPlanNote": showPlanNote = on
            case "showIsland": team.showIsland = on
            case "showPreview": showPreview = on
            case "dashboardSounds": team.teamSounds = on
            case "drawingOn": drawingOn = on
            case "voiceOn": voiceOn = on
            case "memory":
                companion.memoryEnabled = on
                team.send(TeamCommand("memory", ok: on))
            default: return
            }
        } else {
            guard let value = change.value.string, item["options"]?.array?.contains(where: { $0["value"]?.string == value }) == true,
                  item["value"]?.string != value else { return }
            switch change.key {
            case "mode": if let m = InputMode(rawValue: value), m == .background || m == .guide { mode = m }
            case "provider":
                provider = value
                model = ModelChoice.preselectedModel(provider: value)
                brainSettingsChanged()
            case "speed": speed = Double(value) ?? speed
            case "dashboardMotion": team.feel = MotionFeel(rawValue: value) ?? team.feel
            case "countdown": countdown = Int(value) ?? countdown
            case "planAutoSeconds": planAutoSeconds = Int(value) ?? planAutoSeconds
            default: return
            }
        }
    }
}
