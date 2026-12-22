import Foundation

/// The @name being typed in the team chat.
public enum Mentions {
    /// The unfinished name just before the cursor (UTF-16 offset): where its
    /// "@" is, and what follows. nil: no name is being typed. An address such
    /// as anna@example is no mention.
    public static func open(in text: String, cursor: Int) -> (range: NSRange, query: String)? {
        let all = text as NSString
        guard cursor > 0, cursor <= all.length else { return nil }
        let before = all.substring(to: cursor) as NSString
        let at = before.range(of: "@", options: .backwards)
        guard at.location != NSNotFound else { return nil }
        let query = before.substring(from: at.location + 1)
        guard query.count <= 20, query.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "'" || $0 == "_" }) else { return nil }
        if at.location > 0, let c = before.substring(to: at.location).last, c.isASCII, c.isLetter || c.isNumber || c == "." { return nil }
        return (NSRange(location: at.location, length: cursor - at.location), query)
    }

    /// Names that fit, those that start with the query first.
    public static func matches(_ query: String, in names: [String]) -> [String] {
        guard !query.isEmpty else { return names }
        let has = { (n: String, o: String.CompareOptions) in n.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, o]) != nil }
        let first = names.filter { has($0, .anchored) }
        return first + names.filter { !first.contains($0) && has($0, []) }
    }

    /// The text with the name put in, and where the cursor goes.
    public static func insert(_ name: String, in text: String, at range: NSRange) -> (text: String, cursor: Int) {
        let all = text as NSString, end = range.location + range.length
        let spaced = end < all.length && all.substring(from: end).hasPrefix(" ")
        let word = "@\(name)" + (spaced ? "" : " ")
        return (all.replacingCharacters(in: range, with: word), range.location + (word as NSString).length + (spaced ? 1 : 0))
    }
}
