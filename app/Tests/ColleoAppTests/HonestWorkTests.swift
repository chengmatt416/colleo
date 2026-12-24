import ColleoCore
import Foundation
import Testing
@testable import ColleoApp

@MainActor struct HonestWorkTests {
    func finding(_ r: String, _ w: String = "x") -> TeamProject.Finding { .init(what: w, result: r, how: "") }

    @Test func whatIsMissingComesFirst() {
        #expect(FindingsList.sorted([finding("met"), finding("unsure"), finding("missing")]).map(\.result) == ["missing", "unsure", "met"])
    }

    @Test func theHeadlineNeverSaysMoreThanWasTested() {
        #expect(FindingsList.headline([finding("met"), finding("met")]).contains("it works"))
        #expect(FindingsList.headline([finding("met"), finding("unsure")]).contains("1 of 2"))
        #expect(FindingsList.headline([finding("unsure", "")]).contains("could not"))
    }

    func ask(_ kind: String, _ options: [String]) throws -> TeamProject.Ask {
        let json: [String: Any] = ["id": "1", "who": "a", "prompt": "", "options": options, "kind": kind]
        return try JSONDecoder().decode(TeamProject.Ask.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func onlyAYesForTheScreenLetsInputRunAgain() throws {
        let o = ["Allow this time", "Always allow Mia", "Later, when I am away", "No, find another way"]
        let screen = try ask("screen", o), question = try ask("question", o)
        #expect(o.map { TeamModel.letsAct(screen, $0) } == [true, true, false, false])
        #expect(!TeamModel.letsAct(question, o[0]))
    }

    @Test func theRealPointerNeedsAYesGivenInThisApp() throws {
        let o = ["Allow this time", "Always allow Mia", "Later, when I am away", "No, find another way"]
        let a = try ask("screen", o)
        var y = ScreenYes()
        y.screen("a")
        #expect(!y.allows("a") && !y.allows(nil))  // the brain only says so
        y.note(TeamCommand("decide", id: "1", text: o[3]), asks: [a])
        #expect(!y.allows("a"))
        y.note(TeamCommand("decide", id: "1", text: o[0]), asks: [a])
        #expect(y.allows("a") && !y.allows("b"))
        y.screen(nil)
        #expect(!y.allows("a"))  // once means once
        y.note(TeamCommand("decide", id: "1", text: o[1]), asks: [a])
        y.screen("a"); y.screen(nil)
        #expect(y.allows("a"))
        y.note(TeamCommand("colleague.save", colleague: TeamColleague(id: "a", name: "Mia", screen: "ask")), asks: [])
        #expect(!y.allows("a"))
    }
}
