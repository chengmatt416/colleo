import Foundation

/// A model with its thinking levels as one line to choose from: "Gemini Neon"
/// with Low, Medium and High, instead of three lines.
public struct ModelFamily: Equatable, Sendable, Identifiable {
    public struct Variant: Equatable, Sendable {
        public var id: String
        public var level: String  // empty: the model has no levels
    }
    public var title: String
    public var variants: [Variant]
    /// Reads the screen, as far as anybody says.
    public var sees: Bool?
    public var id: String { variants[0].id }

    static let levels = ["minimal": "Minimal", "low": "Low", "medium": "Medium", "high": "High", "xhigh": "Very high", "max": "Max"]

    /// Keeps the order of the list; levels are grouped only when the title names one in brackets.
    public static func group(_ list: [(id: String, title: String)], sees: [String: Bool] = [:]) -> [ModelFamily] {
        var out: [ModelFamily] = []
        for m in list {
            var title = m.title, level = ""
            if m.title.hasSuffix(")"), let open = m.title.lastIndex(of: "("),
               let known = levels[m.title[m.title.index(after: open)...].dropLast().lowercased()] {
                title = m.title[..<open].trimmingCharacters(in: .whitespaces)
                level = known
            }
            if !level.isEmpty, let i = out.firstIndex(where: { $0.title == title && !$0.variants[0].level.isEmpty }) {
                out[i].variants.append(.init(id: m.id, level: level))
            } else {
                out.append(ModelFamily(title: title, variants: [.init(id: m.id, level: level)], sees: sees[m.id]))
            }
        }
        return out
    }

    /// A name for people when nobody gave one: "gemini-helium-low" is "Gemini Helium Low".
    public static func readable(_ id: String) -> String {
        guard !id.contains("/"), !id.contains(":") else { return id }
        return id.split(separator: "-").map { $0.lowercased() == "gpt" ? "GPT" : $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// Every word must appear somewhere: "neon high" finds Gemini Neon (High).
    public func matches(_ search: String) -> Bool {
        let hay = ([title] + variants.flatMap { [$0.id, $0.level] }).joined(separator: " ").lowercased()
        return search.lowercased().split(separator: " ").allSatisfy { hay.contains($0) }
    }

    /// The level to begin with when the family is picked: the one chosen now, else the middle one.
    public func start(from level: String?) -> Variant {
        variants.first { $0.level == level } ?? variants.first { $0.level == "Medium" } ?? variants[variants.count / 2]
    }
}
