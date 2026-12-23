import Foundation

/// "Use my Antigravity plan": the brain plans through the Antigravity CLI (`agy`)
/// the user installed and signed in with (`agy login`), using the Quota-Smart
/// Auto Router by default (`antigravity:auto`).
///
/// Same boundary as `ChatGPTPlan`: Colleo never installs or downloads `agy`,
/// never opens `~/.gemini/antigravity-cli` credential files or tokens, and strips
/// every API key from the child environment so `agy` always uses the user's
/// Antigravity plan.
public enum AntigravityPlan {
    /// The plan as Colleo's own main model: only after the user turned it on in
    /// Settings > Model & Voice > More options. Google allows the plan only in its own
    /// tools, so nothing else in the app ever offers or picks it.
    nonisolated(unsafe) public static var planner = false
    public static let plannerSetting = "agyAsMainModel"
    /// Tells the brain the user turned it on (src/colleo/providers/__init__.py).
    public static let plannerEnv = "COLLEO_RISKY_AGY"
    public static let warning = "Google allows an Antigravity plan only in its own tools. Using it here can get your Google account suspended, with everything in it. A Gemini API key does the same job without this risk."
    /// Name in `BrainLaunch.providers` and in `UserDefaults`.
    public static let providerName = "Antigravity plan"
    public static let defaultModel = "auto"

    /// One-line explanation shown in Settings > Models.
    public static let explainer =
        "Plans with your Antigravity subscription through the agy CLI, with Quota-Smart Auto Routing across Hydrogen, Helium, Carbon and Neon. No API key."

    public struct RouterPreset: Equatable, Sendable, Identifiable {
        public let id: String  // model field value (`auto`, `auto-max`, `auto-saver`, or model slug)
        public let title: String
        public let detail: String

        public static let all: [RouterPreset] = [
            .init(id: "auto", title: "Auto · Balanced (Recommended)",
                  detail: "Hydrogen/Helium Low for fast actions, Carbon Low for visual grounding, Neon Medium/High for deep reasoning and recovery; adapts automatically as 5h/weekly quota drops."),
            .init(id: "auto-max", title: "Auto · Max Capability",
                  detail: "Carbon Low for quick steps and Carbon High / Neon High for complex reasoning and Guide mode; steps down only when quota falls below 12%."),
            .init(id: "auto-saver", title: "Auto · Quota Saver",
                  detail: "Keeps routine and standard turns on Hydrogen/Helium Low to stretch quota furthest, escalating to Carbon Low only on friction."),
            .init(id: "gemini-4-carbon-low", title: "Pinned · Gemini Carbon (Low)",
                  detail: "Frontier visual comprehension with minimal thinking-token overhead on every turn."),
            .init(id: "gemini-4-neon-medium", title: "Pinned · Gemini Neon (Medium)",
                  detail: "Flagship reasoning model on every turn; best accuracy, higher quota use."),
            .init(id: "gemini-4-neon-high", title: "Pinned · Gemini Neon (High)",
                  detail: "Deep flagship reasoning on every turn."),
            .init(id: "gemini-helium-low", title: "Pinned · Gemini Helium (Low)",
                  detail: "Fast high-efficiency execution model available on every Antigravity tier."),
            .init(id: "gemini-4-hydrogen-low", title: "Pinned · Gemini Hydrogen (Low)",
                  detail: "Fastest response and lowest quota cost per turn."),
            .init(id: "gemini-pro-orchestrator-neon", title: "Pinned · Orchestrator (Neon)",
                  detail: "Antigravity's built-in Neon planner paired with a fast executor."),
            pinned("gemini-4-neon-xhigh", "Gemini Neon (XHigh)"),
            pinned("gemini-4-neon-low", "Gemini Neon (Low)"),
            pinned("gemini-4-carbon-medium", "Gemini Carbon (Medium)"),
            pinned("gemini-4-carbon-high", "Gemini Carbon (High)"),
            pinned("gemini-helium-high", "Gemini Helium (High)"),
            pinned("gemini-helium-xhigh", "Gemini Helium (XHigh)"),
            pinned("gemini-helium-medium", "Gemini Helium (Medium)"),
            pinned("gemini-4-hydrogen-high", "Gemini Hydrogen (High)"),
            pinned("gemini-4-hydrogen-xhigh", "Gemini Hydrogen (XHigh)"),
            pinned("gemini-4-hydrogen-medium", "Gemini Hydrogen (Medium)"),
            pinned("gemini-pro-orchestrator", "Orchestrator (Carbon)"),
            pinned("claude-opus-5-5-low", "Claude Opus 5.5 (Low)"),
            pinned("claude-opus-5-5-medium", "Claude Opus 5.5 (Medium)"),
            pinned("claude-opus-5-5-high", "Claude Opus 5.5 (High)"),
            pinned("claude-sonnet-5-5-low", "Claude Sonnet 5.5 (Low)"),
            pinned("claude-sonnet-5-5-medium", "Claude Sonnet 5.5 (Medium)"),
            pinned("claude-sonnet-5-5-high", "Claude Sonnet 5.5 (High)"),
        ]

        private static func pinned(_ id: String, _ title: String) -> RouterPreset {
            .init(id: id, title: "Pinned · \(title)", detail: "\(title) on every turn.")
        }

        /// `all`, and what AGY itself lists beyond it: a new model is there the day AGY has it.
        public static func with(_ live: [TeamUpdated.Model]) -> [RouterPreset] {
            all + live.filter { m in !all.contains { $0.id == m.id } }.map { pinned($0.id, $0.title) }
        }

        public static func detail(for model: String) -> String {
            let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = trimmed.isEmpty || trimmed.lowercased() == "default" ? "auto" : trimmed
            if let hit = all.first(where: { $0.id.caseInsensitiveCompare(key) == .orderedSame }) {
                return hit.detail
            }
            return "Pinned to Antigravity model \"\(key)\"."
        }
    }

    public enum SignIn: Equatable, Sendable {
        case unchecked, missing, signedIn, signedOut, unknown

        public var summary: String {
            switch self {
            case .unchecked: return "Checking for the Antigravity CLI (agy)"
            case .missing: return "Antigravity CLI (agy) not found. Install it, then run agy login in Terminal."
            case .signedIn: return "Antigravity CLI found, signed in."
            case .signedOut: return "Antigravity CLI found but not signed in. Sign in to use your Antigravity plan."
            case .unknown: return "Antigravity CLI found; could not verify sign-in status."
            }
        }

        public var usable: Bool { self == .signedIn }
        public var canSignIn: Bool { [.signedOut, .unknown].contains(self) }
    }

    /// Normalized remaining quota fractions (0...1) from `agy usage --output-format json`.
    /// Keeps percentages and reset times only; never account identifiers.
    public struct Quota: Equatable, Sendable {
        public var gemini5h: Double?
        public var geminiWeekly: Double?
        public var claudeWeekly: Double?
        public var gemini5hReset: String?
        public var geminiWeeklyReset: String?

        public init(gemini5h: Double? = nil, geminiWeekly: Double? = nil, claudeWeekly: Double? = nil,
                    gemini5hReset: String? = nil, geminiWeeklyReset: String? = nil) {
            self.gemini5h = gemini5h
            self.geminiWeekly = geminiWeekly
            self.claudeWeekly = claudeWeekly
            self.gemini5hReset = gemini5hReset
            self.geminiWeeklyReset = geminiWeeklyReset
        }

        public var minimumGemini: Double? {
            let vals = [gemini5h, geminiWeekly].compactMap { $0 }
            return vals.min()
        }

        public var summary: String {
            var parts: [String] = []
            if let g5 = gemini5h { parts.append("5h: \(Int((g5 * 100).rounded()))% left") }
            if let gw = geminiWeekly { parts.append("Weekly: \(Int((gw * 100).rounded()))% left") }
            return parts.isEmpty ? "Quota active" : "Gemini quota · " + parts.joined(separator: " · ")
        }

        public static func parse(_ output: String) -> Quota? {
            guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"),
                  let data = String(output[start...end]).data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let cmd = obj["command"] as? [String: Any],
                  let body = cmd["data"] as? [String: Any],
                  let groups = body["groups"] as? [[String: Any]]
            else { return nil }

            var g5: Double?, gw: Double?, cw: Double?
            var g5Reset: String?, gwReset: String?

            for g in groups {
                let gname = (g["name"] as? String ?? "").lowercased()
                guard let buckets = g["buckets"] as? [[String: Any]] else { continue }
                for b in buckets {
                    if (b["disabled"] as? Bool) == true { continue }
                    let bid = (b["id"] as? String ?? "").lowercased()
                    let win = (b["window"] as? String ?? "").lowercased()
                    let frac = (b["remaining_fraction"] as? NSNumber)?.doubleValue.clamped01
                    let reset = (b["reset_time"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    if bid.contains("gemini") || gname.contains("gemini") {
                        if win == "5h" || bid.contains("5h") { g5 = frac; g5Reset = reset }
                        else if win == "weekly" || bid.contains("weekly") { gw = frac; gwReset = reset }
                    } else if bid.contains("3p") || gname.contains("claude") {
                        if win == "weekly" || bid.contains("weekly") { cw = frac }
                    }
                }
            }
            guard g5 != nil || gw != nil || cw != nil else { return nil }
            return Quota(gemini5h: g5, geminiWeekly: gw, claudeWeekly: cw,
                         gemini5hReset: g5Reset, geminiWeeklyReset: gwReset)
        }
    }

    public static let signInArguments = ["login"]
    public static let signInTimeout: TimeInterval = 180

    /// Google / Antigravity HTTPS sign-in page printed by `agy login`.
    public static func signInPage(in output: String) -> URL? {
        let allowedHosts: Set<String> = ["accounts.google.com", "antigravity.google"]
        for word in output.split(whereSeparator: { $0.isWhitespace || $0 == "\"" || $0 == "'" || $0 == "<" || $0 == ">" }) {
            guard word.hasPrefix("https://"),
                  let url = URL(string: String(word).trimmingCharacters(in: CharacterSet(charactersIn: ".,;)"))),
                  url.scheme == "https", let host = url.host?.lowercased(), allowedHosts.contains(host),
                  url.user == nil, url.port == nil
            else { continue }
            return url
        }
        return nil
    }

    public static func signInFailure(exitCode: Int32?, timedOut: Bool, cancelled: Bool, after: SignIn) -> String? {
        if after.usable { return nil }
        if cancelled { return "Sign-in cancelled." }
        if timedOut { return "Sign-in took longer than 3 minutes, so it stopped. Try again." }
        if let exitCode, exitCode != 0 { return "Antigravity could not finish signing in (exit \(exitCode)). Try again." }
        return "Antigravity did not report an active sign-in. Try again."
    }

    public static func candidateDirectories(home: String, nvmBins: [String] = []) -> [String] {
        ["\(home)/.local/bin", "\(home)/.gemini/antigravity-cli/bin"]
            + ChatGPTPlan.candidateDirectories(home: home, nvmBins: nvmBins)
    }

    public static func find(path: String?, home: String, explicit: String? = nil, nvmBins: [String] = [],
                            cwd: String? = FileManager.default.currentDirectoryPath,
                            isTrusted: (String) -> Bool) -> String? {
        if let explicit, !explicit.trimmingCharacters(in: .whitespaces).isEmpty {
            let p = (explicit as NSString).expandingTildeInPath
            return p.hasPrefix("/") && isTrusted(p) ? p : nil
        }
        var seen = Set<String>()
        for dir in candidateDirectories(home: home, nvmBins: nvmBins) + ChatGPTPlan.pathDirectories(path, cwd: cwd)
        where dir.hasPrefix("/") && seen.insert(dir).inserted {
            let candidate = (dir as NSString).appendingPathComponent("agy")
            if isTrusted(candidate) { return candidate }
        }
        return nil
    }

    public static func childEnvironment(_ env: [String: String], agy: String, home: String, nvmBins: [String] = [],
                                        isSafeFolder: (String) -> Bool = { ChatGPTPlan.safeItem($0) }) -> [String: String] {
        var out = ChatGPTPlan.childEnvironment(env, codex: agy, home: home, nvmBins: nvmBins, isSafeFolder: isSafeFolder)
        let agyDir = "\(home)/.gemini/antigravity-cli/bin"
        if isSafeFolder(agyDir) {
            let parts = (out["PATH"] ?? "").split(separator: ":").map(String.init)
            if !parts.contains(agyDir) {
                out["PATH"] = ([agyDir] + parts).joined(separator: ":")
            }
        }
        return out
    }

    public static func classify(exitCode: Int32) -> SignIn {
        exitCode == 0 ? .signedIn : .signedOut
    }
}

private extension Double {
    var clamped01: Double { min(1, max(0, self)) }
}
