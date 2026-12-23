import Foundation

/// Who takes a chore, first to last, in the user's own order: the main model,
/// AGY or Claude Code (whole chores, src/colleo/server/chores.py), a ChatGPT
/// plan, other saved API keys. The next one takes over when a plan is used up.
public enum ChoreOrder {
    public static let setting = "choreOrder"
    public static let paySetting = "paidFallbackAllowed"
    public static let claudeSetting = "claudeChores"
    public static let main = "main"
    public static let agy = "agent:agy"
    public static let claude = "agent:claude"
    public static let claudeWarning = "Anthropic has not said yet whether an app may hand chores to Claude Code on a Claude plan, so it could limit or close your account. Claude Code runs unchanged, with your own sign-in, one chore at a time."

    /// What the brain the app starts is told; empty: only the main model.
    nonisolated(unsafe) public static var environment: [String: String] = [:]

    public struct Entry: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let detail: String
        public let spec: String
        public let paid: Bool
    }

    /// Everything that could take a chore on this Mac.
    public static func available(provider: String, model: String, claudeOn: Bool, chatGPT: Bool, agy agyReady: Bool,
                                 keySaved: (String) -> Bool) -> [Entry] {
        func entry(_ id: String, _ p: BrainLaunch.Provider, model: String) -> Entry {
            Entry(id: id, title: p.name, detail: p.keyAccount != nil ? "API key, costs money" : p.vendor == "ollama" ? "On this Mac" : "Included in your plan",
                  spec: BrainLaunch.spec(provider: p.name, model: model), paid: p.keyAccount != nil)
        }
        var out = [entry(main, BrainLaunch.provider(named: provider), model: model)]
        if agyReady { out.append(Entry(id: agy, title: "AGY", detail: "Included in your plan", spec: agy, paid: false)) }
        if claudeOn { out.append(Entry(id: claude, title: "Claude Code", detail: "Included in your plan, risky", spec: claude, paid: false)) }
        for p in BrainLaunch.providers where p.name != provider && !p.scripted && !p.defaultModel.isEmpty && p.vendor != "ollama" {
            if p.name == ChatGPTPlan.providerName ? chatGPT : p.keyAccount.map(keySaved) ?? true {
                out.append(entry(p.name, p, model: p.defaultModel))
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
        if list.contains(where: { $0.id == claude }) { env["COLLEO_CLAUDE_CHORES"] = "1" }
        return env
    }

    /// The same specs under names the disclosure knows: who sees the screen.
    public static func recipientSpecs(_ list: [Entry]) -> [String] {
        list.filter { $0.id != main }.map { $0.id == agy ? "antigravity:auto" : $0.id == claude ? "anthropic:claude" : $0.spec }
    }
}
