import Foundation

/// The app's words in the person's language.
///
/// The code is written in English and compares text in English; a sentence is translated only when it is drawn.
/// One list per language (`src/colleo/lang/<code>.json`) holds English -> translation and serves the Mac app, what
/// the brain says and the phone app. `{0}`, `{1}` stand for the parts that change: "{0} asks" also translates "Mia asks".
/// Text without a translation stays in English.
public final class Words: @unchecked Sendable {
    public static let shared = Words()
    /// Order and own names of the languages, for Settings.
    public static let names: [(code: String, name: String)] = [
        ("en", "English"), ("zh-Hant", "繁體中文"), ("zh-Hans", "简体中文"), ("ja", "日本語"), ("ko", "한국어"),
        ("es", "Español"), ("pt-BR", "Português (Brasil)"), ("fr", "Français"), ("de", "Deutsch"), ("it", "Italiano"),
        ("nl", "Nederlands"), ("sv", "Svenska"), ("da", "Dansk"), ("nb", "Norsk"), ("fi", "Suomi"), ("pl", "Polski"),
        ("cs", "Čeština"), ("hu", "Magyar"), ("ro", "Română"), ("el", "Ελληνικά"), ("tr", "Türkçe"), ("ru", "Русский"),
        ("uk", "Українська"), ("ar", "العربية"), ("he", "עברית"), ("fa", "فارسی"), ("hi", "हिन्दी"), ("bn", "বাংলা"),
        ("id", "Bahasa Indonesia"), ("ms", "Bahasa Melayu"), ("vi", "Tiếng Việt"), ("th", "ไทย"), ("fil", "Filipino"),
    ]

    private struct Pattern { let parts: [String]; let to: String; let short: Bool }
    private let lock = NSLock()
    private var exact: [String: String] = [:]
    private var patterns: [Pattern] = []
    private var seen: [String: String] = [:]
    private(set) public var code = "en"

    public init() {}

    /// For dates, times and lists: the chosen language with the Mac's own region. The Mac's locale when they are the same.
    public var locale: Locale {
        let mac = Locale.autoupdatingCurrent
        if code == Words.pick(chosen: nil, preferred: [mac.identifier(.bcp47)], have: Set(Words.names.map(\.code))) { return mac }
        return Locale(identifier: code.contains("-BR") ? "pt_BR" : code + "_" + (mac.region?.identifier ?? "US"))
    }

    public static func isRightToLeft(_ code: String) -> Bool { ["ar", "he", "fa"].contains(code) }

    /// The language to use: the person's choice when there is a list for it, or the first of the Mac's languages that has one.
    public static func pick(chosen: String?, preferred: [String], have: Set<String>) -> String {
        for want in [chosen].compactMap({ $0 }) + preferred {
            let w = want.lowercased(), two = String(w.prefix { $0 != "-" && $0 != "_" })
            let base = ["no": "nb", "nn": "nb", "iw": "he", "in": "id", "tl": "fil", "pt": "pt-BR"][two] ?? two
            let code = two == "zh" ? (["hant", "tw", "hk", "mo"].contains { w.contains($0) } ? "zh-Hant" : "zh-Hans") : base
            if code == "en" || have.contains(code) { return code }
        }
        return "en"
    }

    public func use(_ code: String, _ list: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        self.code = code; seen = [:]; exact = [:]; patterns = []
        for (from, to) in list {
            guard from.contains("{0}") else { exact[from] = to; continue }
            let parts = Words.split(from)
            // A pattern needs words of its own, or it would catch text that somebody else wrote.
            let letters = parts.joined().filter(\.isLetter).count
            if letters >= 2 { patterns.append(Pattern(parts: parts, to: to, short: letters < 8)) }
        }
        patterns.sort { a, b in let x = a.parts.joined(), y = b.parts.joined(); return x.count == y.count ? x < y : x.count > y.count }
    }

    /// Read `<folder>/<code>.json`. False, and English, when there is no such list.
    @discardableResult public func load(_ code: String, from folder: URL) -> Bool {
        guard code != "en", let data = try? Data(contentsOf: folder.appendingPathComponent("\(code).json")),
              let list = try? JSONDecoder().decode([String: String].self, from: data) else { use("en", [:]); return code == "en" }
        use(code, list); return true
    }

    /// For translators: COLLEO_MISSING_WORDS=<file> collects what is drawn without a translation.
    private let missing: FileHandle? = ProcessInfo.processInfo.environment["COLLEO_MISSING_WORDS"].flatMap {
        FileManager.default.createFile(atPath: $0, contents: nil) ? FileHandle(forWritingAtPath: $0) : nil
    }

    /// Spaces around a sentence only join it to the next one, so they are kept but not looked up.
    public func callAsFunction(_ text: String) -> String {
        lock.lock(); defer { lock.unlock() }
        if code == "en" || text.isEmpty { return text }
        if let known = exact[text] ?? seen[text] { return known }
        let core = text.trimmingCharacters(in: [" "])
        guard core != text, !core.isEmpty else { return look(text) }
        return String(repeating: " ", count: text.prefix { $0 == " " }.count) + look(core)
            + String(repeating: " ", count: text.reversed().prefix { $0 == " " }.count)
    }

    private func look(_ text: String) -> String {
        if let known = exact[text] ?? seen[text] { return known }
        // "Included in your plan · 580 MB": each side on its own.
        let sides = text.components(separatedBy: " · ")
        if sides.count > 1, whole(text) == nil {
            let made = sides.map { whole($0) ?? $0 }.joined(separator: " · ")
            seen[text] = made; return made
        }
        // "Works with: Codex": a label and its value.
        if let colon = text.range(of: ": "), whole(text) == nil, pieces(text) == nil, let label = exact[String(text[..<colon.lowerBound])] {
            let value = String(text[colon.upperBound...])
            let made = label + (code.hasPrefix("zh") || code == "ja" ? "：" : ": ") + (whole(value) ?? pieces(value) ?? value)
            seen[text] = made; return made
        }
        let out = whole(text) ?? pieces(text) ?? whole(text, loose: true) ?? text
        if out == text, let missing { missing.write(Data((text.replacingOccurrences(of: "\n", with: "\\n") + "\n").utf8)) }
        if seen.count > 2000 { seen = [:] }
        seen[text] = out
        return out
    }

    /// `loose` lets a changing part hold more than one sentence, such as an error that a tool reported.
    private func whole(_ text: String, loose: Bool = false) -> String? {
        if let known = exact[text] { return known }
        guard text.count <= 600 else { return nil }
        for p in patterns { if let made = Words.fill(p, text, loose: loose, inner: { self.exact[$0] ?? $0 }) { return made } }
        return nil
    }

    /// Several sentences put together by the code: each one is translated, or all of it stays in English,
    /// so that nobody reads half of what they agree to.
    private func pieces(_ text: String) -> String? {
        let ends = text.indices.filter { i in
            guard ".?!:".contains(text[i]) else { return false }
            let next = text.index(after: i)
            return next < text.endIndex && text[next] == " "
        }
        guard !ends.isEmpty, ends.count <= 12 else { return nil }
        let gap = code.hasPrefix("zh") || code == "ja" ? "" : " "
        var out: [String] = [], from = text.startIndex
        next: while from < text.endIndex {
            if from != text.startIndex, let made = whole(String(text[from...])) { out.append(made); return out.joined(separator: gap) }
            for end in ends.filter({ $0 >= from }).map({ text.index(after: $0) }).reversed() {
                if let made = whole(String(text[from..<end])) { out.append(made); from = text.index(after: end); continue next }
            }
            return nil
        }
        return nil
    }

    /// "a {0} b {1}" -> ["a ", " b ", ""]. The numbers always count up in the English sentence.
    static func split(_ s: String) -> [String] {
        var parts: [String] = [], rest = s[...], n = 0
        while let r = rest.range(of: "{\(n)}") { parts.append(String(rest[..<r.lowerBound])); rest = rest[r.upperBound...]; n += 1 }
        return parts + [String(rest)]
    }

    private static func fill(_ p: Pattern, _ text: String, loose: Bool, inner: (String) -> String) -> String? {
        guard text.hasPrefix(p.parts[0]), text.hasSuffix(p.parts.last!) else { return nil }
        var rest = text.dropFirst(p.parts[0].count), values: [String] = []
        for part in p.parts.dropFirst().dropLast() {
            guard let r = rest.range(of: part), r.lowerBound > rest.startIndex else { return nil }
            values.append(String(rest[..<r.lowerBound])); rest = rest[r.upperBound...]
        }
        // The last part may be empty: "{0} project{1}" is both "1 project" and "3 projects".
        guard rest.count > p.parts.last!.count || (!values.isEmpty && rest.count == p.parts.last!.count), rest.hasSuffix(p.parts.last!) else { return nil }
        values.append(String(rest.dropLast(p.parts.last!.count)))
        // "Use {0}" is for "Use Parakeet v3", not for a sentence that somebody wrote.
        if p.short, values.contains(where: { $0.split(separator: " ").count > 3 }) { return nil }
        if !loose, values.contains(where: { $0.contains(". ") || $0.contains(" · ") }) { return nil }
        // Walk the translation once, so a value that itself contains "{1}" is never filled in again.
        var out = "", t = p.to[...]
        while let open = t.firstIndex(of: "{") {
            out += t[..<open]
            guard let close = t[open...].firstIndex(of: "}"), let n = Int(t[t.index(after: open)..<close]), values.indices.contains(n) else { out.append("{"); t = t[t.index(after: open)...]; continue }
            out += inner(values[n]); t = t[t.index(after: close)...]
        }
        return out + t
    }
}

/// The sentence in the person's language, for places that are not a SwiftUI `Text`: menus, notifications, tooltips.
public func tr(_ text: String) -> String { Words.shared(text) }
