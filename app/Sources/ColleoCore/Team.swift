import Foundation

/// The virtual colleagues on the wire (protocol/README.md, `team.*`).
public struct TeamColleague: Codable, Equatable, Sendable, Identifiable {
    public var id: String?
    public var name: String
    public var role: String?
    public var engine: String?  // claude | agy | codex
    public var model: String?
    public var color: String?
    public var voice: String?
    public var screen: String?  // ask | allow | never
    /// The tool and model that go on when the plan of the first is used up; empty: the user is asked.
    public var spare: String?
    public var spare_model: String?
    public init(id: String? = nil, name: String, role: String? = nil, engine: String? = nil, model: String? = nil,
                color: String? = nil, voice: String? = nil, screen: String? = nil, spare: String? = nil, spare_model: String? = nil) {
        self.spare = spare
        self.spare_model = spare_model
        self.id = id
        self.name = name
        self.role = role
        self.engine = engine
        self.model = model
        self.color = color
        self.voice = voice
        self.screen = screen
    }
    public var key: String { id ?? "" }
}

/// Who checks the colleagues' work, and how carefully.
public struct TeamCoordinator: Codable, Equatable, Sendable {
    public var care: String  // fast | balanced | thorough
    public var engine: String  // empty: the tool of the first colleague
    public var model: String
    public init(care: String = "balanced", engine: String = "", model: String = "") {
        self.care = care
        self.engine = engine
        self.model = model
    }
}

public struct TeamCommand: Codable, Equatable, Sendable {
    public var action: String
    public var id: String?
    public var text: String?
    public var to: [String]?
    public var ok: Bool?
    public var colleague: TeamColleague?
    /// The project it is about; nil: the one on the dashboard.
    public var project: String?
    public var folder: String?
    public var work: String?
    public var title: String?
    public var link: String?
    public var file: String?
    public var secret: String?
    public var email: String?
    public var account: String?
    public var coordinator: TeamCoordinator?
    public init(_ action: String, id: String? = nil, text: String? = nil, to: [String]? = nil, ok: Bool? = nil,
                colleague: TeamColleague? = nil, project: String? = nil, folder: String? = nil, work: String? = nil,
                title: String? = nil, link: String? = nil, file: String? = nil,
                secret: String? = nil, email: String? = nil, account: String? = nil, coordinator: TeamCoordinator? = nil) {
        self.coordinator = coordinator
        self.action = action
        self.id = id
        self.text = text
        self.to = to
        self.ok = ok
        self.colleague = colleague
        self.project = project
        self.folder = folder
        self.work = work
        self.title = title
        self.link = link
        self.file = file
        self.secret = secret
        self.email = email
        self.account = account
    }
}

public struct TeamUpdated: Codable, Equatable, Sendable {
    public struct Listed: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var state: String
        public var folder: String
        public var progress: Double
        public var members: [String]
        public var underWay: Bool { ["running", "paused", "ready"].contains(state) }
    }
    /// A model as the coding tool itself lists it.
    public struct Model: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }
    public struct Slide: Codable, Equatable, Sendable {
        public var title: String
        public var points: [String]
        public var text: String
        public var image: String  // a file on this Mac, or empty
        public var say: String
        public init(title: String, points: [String] = [], text: String = "", image: String = "", say: String = "") {
            self.title = title
            self.points = points
            self.text = text
            self.image = image
            self.say = say
        }
    }
    /// Something on a project's board.
    public struct Pin: Codable, Equatable, Sendable, Identifiable {
        public var id: Int
        public var who: String
        public var kind: String  // text | link | image | video | pdf | slides
        public var title: String
        public var text: String
        public var link: String
        public var file: String
        public var slides: [Slide]
        public var at: Double
        /// Only a web address is ever opened.
        public var url: URL? {
            guard let u = URL(string: link), ["http", "https"].contains(u.scheme?.lowercased()) else { return nil }
            return u
        }
    }
    public struct Post: Codable, Equatable, Sendable, Identifiable {
        public var id: Int
        public var who: String  // a colleague id, "you" or "colleo"
        public var kind: String  // chat | progress | error | question | done | board
        public var text: String
        public var at: Double
    }
    public var colleagues: [TeamColleague]
    public var engines: [String]
    /// What each tool offers this user; an older brain does not say.
    public var models: [String: [Model]]?
    /// How work is checked; an older brain does not say.
    public var coordinator: TeamCoordinator?
    public var projects: [Listed]
    public var posts: [Post]
    /// The shown project's board, the newest first.
    public var board: [Pin]
    /// Every other project under way.
    public var others: [TeamProject]
    /// The colleague who uses the front screen now.
    public var screen: String?
    public var project: TeamProject?
    public var meeting: TeamMeeting?

    /// Every project under way, the shown one first.
    public var underWay: [TeamProject] { ([project].compactMap { $0 } + others).filter { $0.underWay || !$0.asks.isEmpty } }

    public func colleague(_ id: String?) -> TeamColleague? { id.flatMap { i in colleagues.first { $0.id == i } } }
    public func name(_ id: String) -> String {
        colleague(id)?.name ?? (["you": "You", "everyone": "Everyone", "coordinator": "Coordinator"][id] ?? "Colleo")
    }
}

public struct TeamProject: Codable, Equatable, Sendable, Identifiable {
    public struct Desk: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var state: String  // idle | working | stuck | paused | meeting
        public var doing: String
        public var step: String?
    }
    public struct Step: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var who: String
        public var status: String  // todo | working | done
        public var note: String
        public var details: [PlanDetail]
        public var proof: String?  // of a finished step: passed | none
        public var unproven: String?  // why nothing could be run
        public var checks: [String]?
        public var engine: String?  // chosen for this step alone; nil: the colleague's own
        public var model: String?
    }
    /// One thing the user asked for, as the coordinator found it.
    public struct Finding: Codable, Equatable, Sendable {
        public var what: String  // empty: it could not check at all
        public var result: String  // met | missing | unsure
        public var how: String
        public init(what: String, result: String, how: String) {
            self.what = what
            self.result = result
            self.how = how
        }
    }
    public struct Problem: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var who: String
        public var text: String
        public var open: Bool
    }
    public struct Ask: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var who: String
        public var prompt: String
        public var options: [String]
        public var kind: String  // question | outside | screen | chat
    }
    public struct Changes: Codable, Equatable, Sendable {
        public var files: Int
        public var added: Int
        public var removed: Int
        public var names: [String]
        /// A file with every changed line, to look at before merging.
        public var patch: String?
    }
    public var project_id: String
    public var title: String
    public var summary: String
    public var folder: String
    public var state: String  // new | running | paused | ready | merged | stopped
    public var progress: Double
    public var at: Double
    public var colleagues: [Desk]
    public var steps: [Step]
    public var problems: [Problem]
    public var asks: [Ask]
    public var report: [Finding]?
    /// What the coordinator does now; empty while it rests.
    public var checking: String?
    public var changes: Changes?

    public var id: String { project_id }
    /// Followed by the note and the island.
    public var underWay: Bool { ["running", "paused", "ready"].contains(state) }
    /// People can talk, meet and get more work: also after a merge.
    public var open: Bool { underWay || state == "merged" }
    public var openProblems: [Problem] { problems.filter(\.open) }
    /// Those who have a step in this project.
    public var members: [Desk] {
        let mine = Set(steps.map(\.who))
        return colleagues.filter { mine.contains($0.id) }
    }
}

public struct TeamMeeting: Codable, Equatable, Sendable {
    public struct Decision: Codable, Equatable, Sendable {
        public var who: String  // a colleague id or "everyone"
        public var text: String
    }
    public var project: String
    public var members: [String]
    public var speaking: String?
    public var decisions: [Decision]
    public var open: [String]
    public var state: String  // live | minutes (being written) | summary
}

public struct TeamNews: Codable, Equatable, Sendable {
    public var who: String
    public var kind: String  // done | ready | error | ask | mention | announce | present
    public var text: String
    public var project: String?
    public init(who: String, kind: String, text: String, project: String? = nil) {
        self.project = project
        self.who = who
        self.kind = kind
        self.text = text
    }
}

public struct TeamVoice: Codable, Equatable, Sendable {
    public var who: String
    public var text: String
    public var kind: String  // meeting | walkie
}

public struct TeamDesk: Codable, Equatable, Sendable {
    public var who: String
    public var app: String
    public var open: Bool
}

/// What is remembered about the user, for Settings.
public struct TeamMemory: Codable, Equatable, Sendable {
    public struct Fact: Codable, Equatable, Sendable, Identifiable {
        public var id: Int
        public var path: String  // branch/name
        public var kind: String
        public var value: String
        public var evidence: String
        public var source: String  // told | noticed
        public var updated: Double
        public var branch: String { path.split(separator: "/").first.map(String.init) ?? path }
        public var name: String { path.split(separator: "/", maxSplits: 1).last.map(String.init) ?? path }
    }
    public var facts: [Fact]
}

/// The phone companion, for Settings.
public struct TeamPhone: Codable, Equatable, Sendable {
    public struct Device: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var online: Bool
        public var push: Bool
        public var seen: Double
    }
    public struct Option: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
    }
    public struct AI: Codable, Equatable, Sendable {
        public var left: Int  // percent of this week's part
        public var next: Double  // when more comes, 0: with the next payment
    }
    public var state: String  // off | working | needs | on
    public var online: Bool
    public var screen: Bool
    public var control: Bool
    public var outdated: Bool
    public var devices: [Device]
    public var token_page: String
    public var step: String?
    public var problem: String?
    public var link: String?
    public var needs: String?  // token | account | email | retry
    public var options: [Option]?
    public var url: String?
    public var email: String?
    public var server: String?
    /// Colleo's own server, and the number to compare while signing in there.
    public var hosted: Bool?
    /// The AI included with the account.
    public var ai: AI?
    public var number: String?
    public var code: String?
    public var code_until: Double?
}

/// A question is over, answered here or on a phone.
public struct RequestClosed: Codable, Equatable, Sendable {
    public var id: String
}

/// The paired phone that looks at this screen: start or stop its film, and what it has shown of it.
public struct PhoneFilmCommand: Codable, Equatable, Sendable {
    public var on: Bool?
    public var fps: Int?
    public var seen: Int?
    public var key: Bool?
}

/// A phone starts (`on`) or stops using this Mac's mouse and keyboard, or uses them.
public struct PhoneHands: Codable, Equatable, Sendable {
    public var on: Bool?
    public var name: String?
    public var events: [[JSONValue]]?
}

/// A message for the iPad app inside the Mac app.
public struct PhoneLocal: Codable, Equatable, Sendable {
    public var message: [String: JSONValue]
}
