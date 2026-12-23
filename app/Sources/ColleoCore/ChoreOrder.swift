import Foundation

/// Who takes a chore, first to last, in the user's own order: the main model,
/// AGY or Claude Code (whole chores, src/colleo/server/chores.py), a ChatGPT
/// plan, other saved API keys. The next one takes over when a plan is used up.
public enum ChoreOrder {
    public static let setting = "choreOrder"
    public static let paySetting = "paidFallbackAllowed"
    /// The model each helper uses for chores, by the helper's id.
    public static let modelsSetting = "choreModels"
    public static let riskySetting = "riskyConnections"
    public static let main = "main"
    public static let agy = "agent:agy"
    public static let claude = "agent:claude"
    /// STABLE: the official program does the whole chore. RISKY: it only
    /// answers and Colleo runs the loop, which the plans' terms may not allow.
    public static let claudeWarning = "For power users only. Colleo asks your Claude plan for every step itself, which is about a third faster. Anthropic does not clearly allow this and could limit or close your account. You use it at your own risk. Off: the STABLE connection."
    public static let agyWarning = "For power users only. Colleo asks your Google plan for every step itself. Google's terms do not allow this and it can suspend your Google account. It is hardly faster than STABLE. You use it at your own risk. Off: the STABLE connection."

    /// What the brain the app starts is told; empty: only the main model.
    nonisolated(unsafe) public static var environment: [String: String] = [:]

    public struct Entry: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let detail: String
        public let spec: String
        public let paid: Bool
        /// The model it works with; empty: the program's own setting.
        public var model = ""
        /// "STABLE" or "RISKY" for a plan used through its own program.
        public var connection: String?
    }

    /// Everything that could take a chore on this Mac.
    public static func available(provider: String, model: String, claude claudeReady: Bool, chatGPT: Bool, agy agyReady: Bool,
                                 risky: Set<String> = [], models: [String: String] = [:], keySaved: (String) -> Bool) -> [Entry] {
        func entry(_ id: String, _ p: BrainLaunch.Provider, model: String) -> Entry {
            Entry(id: id, title: p.name, detail: p.keyAccount != nil ? "API key, costs money" : p.vendor == "ollama" ? "On this Mac" : "Included in your plan",
                  spec: BrainLaunch.spec(provider: p.name, model: model), paid: p.keyAccount != nil, model: model)
        }
        var out = [entry(main, BrainLaunch.provider(named: provider), model: model)]
        for (id, title, ready, risk, own) in [(agy, "AGY", agyReady, "antigravity:", "gemini-helium-low"), (claude, "Claude Code", claudeReady, "claude-plan:", "haiku")] where ready {
            let isRisky = risky.contains(id)
            let model = models[id].flatMap { $0.isEmpty ? nil : $0 } ?? own
            out.append(Entry(id: id, title: title, detail: "Included in your plan", spec: (isRisky ? risk : id + ":") + model, paid: false,
                             model: model, connection: isRisky ? "RISKY" : "STABLE"))
        }
        for p in BrainLaunch.providers where p.name != provider && !p.scripted && !p.defaultModel.isEmpty && p.vendor != "ollama" {
            if p.name == ChatGPTPlan.providerName ? chatGPT : p.keyAccount.map(keySaved) ?? true {
                out.append(entry(p.name, p, model: models[p.name].flatMap { $0.isEmpty ? nil : $0 } ?? p.defaultModel))
            }
        }
        return out
    }

    /// The user's list with what is gone taken out; the main model always stays.
    public static func chosen(_ saved: [String], from available: [Entry]) -> [Entry] {
        var out: [Entry] = []
        for id in saved.contains(main) ? saved : saved + [main] where !out.contains(where: { $0.id == id }) {
            if let e = available.first(where: { $0.id == id }) { out.append(e) }
        }
        return out
    }

    public static func environment(_ list: [Entry], payAllowed: Bool) -> [String: String] {
        guard list.contains(where: { $0.id != main }) else { return [:] }
        var env = ["COLLEO_CHORE_ORDER": list.map(\.spec).joined(separator: ","), "COLLEO_PAID_FALLBACK": payAllowed ? "yes" : "ask"]
        let specs = list.map(\.spec)
        if specs.contains(where: { $0.hasPrefix(claude) }) { env["COLLEO_CLAUDE_CHORES"] = "1" }
        if specs.contains(where: { $0.hasPrefix("claude-plan:") }) { env["COLLEO_RISKY_CLAUDE"] = "1" }
        if list.contains(where: { $0.id == agy && $0.connection == "RISKY" }) { env[AntigravityPlan.plannerEnv] = "1" }
        return env
    }

    /// The same specs under names the disclosure knows: who sees the screen.
    public static func recipientSpecs(_ list: [Entry]) -> [String] {
        list.filter { $0.id != main }.map { $0.id == agy ? "antigravity:agy" : $0.id == claude ? "anthropic:claude" : $0.spec }
    }
}
