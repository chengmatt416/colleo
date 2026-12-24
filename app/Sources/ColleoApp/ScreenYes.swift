import ColleoCore

/// The front-screen permissions the user gave in this app. The brain reports
/// who is on the screen; only what is noted here lets it use the real pointer
/// while Colleo is set to work in the background.
struct ScreenYes {
    static let key = "screenAlways"
    private(set) var once: Set<String> = []
    private(set) var always: Set<String> { didSet { if always != oldValue { save(always) } } }
    private let save: (Set<String>) -> Void
    private var last: String?

    init(always: Set<String> = [], save: @escaping (Set<String>) -> Void = { _ in }) {
        self.always = always
        self.save = save
    }

    /// Reads a command the user is sending; anything else changes nothing.
    mutating func note(_ c: TeamCommand, asks: [TeamProject.Ask]) {
        if c.action == "decide", let a = asks.first(where: { $0.id == c.id && $0.kind == "screen" }), let i = a.options.firstIndex(of: c.text ?? "") {
            if i < a.options.count - 1 { once.insert(a.who) }  // the last option is always no
            if i == 1 { always.insert(a.who) }
        }
        if c.action == "colleague.save", let id = c.colleague?.id, let screen = c.colleague?.screen {
            if screen == "allow" { always.insert(id) } else { always.remove(id); once.remove(id) }
        }
        if c.action == "colleague.remove", let id = c.id { always.remove(id); once.remove(id) }
    }

    /// Tell it who is on the screen: a single yes ends when that colleague leaves it.
    mutating func screen(_ who: String?) {
        if let last, last != who { once.remove(last) }
        last = who
    }

    func allows(_ who: String?) -> Bool { who.map { once.contains($0) || always.contains($0) } ?? false }
}
