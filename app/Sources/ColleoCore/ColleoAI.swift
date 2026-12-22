import Foundation

/// The AI included with a Colleo plan. The brain uses this Mac's sign-in at
/// Colleo's server as its key, so there is nothing to paste. It is offered
/// only while the signed-in account has it.
public enum ColleoAI {
    public static let providerName = "Colleo AI"
    public static let defaultModel = "z-ai/glm-5.3-flash"
    public static let setting = "colleoAIReady"
    /// Set from `team.phone`, and kept so that the choice is there right after launch.
    nonisolated(unsafe) public static var ready = false

    /// "64% of this week's AI is left. More comes on 30 Dec."
    public static func summary(left: Int, next: Double, format: (Date) -> String) -> String {
        let more = next > 0 ? "More comes on \(format(Date(timeIntervalSince1970: next)))." : "More comes with your next payment."
        return left <= 0 ? "This week's AI is used up. \(more)" : "\(left)% of this week's AI is left. \(more)"
    }

    /// Whether to warn now: once when it gets low, once when it is empty.
    public static func warn(before: Int?, now: Int) -> Bool {
        guard let before else { return false }
        return (before > 20 && now <= 20) || (before > 0 && now <= 0)
    }
}
