@testable import ColleoApp
import ColleoClient
import ColleoCore
import Foundation
import Testing

@MainActor struct TeamMotionTests {
    private func motion(_ feel: MotionFeel = .showy, still: Bool = false) -> TeamMotion {
        let m = TeamMotion()
        m.runsByItself = false
        m.feel = feel
        m.still = { still }
        return m
    }
    private func slot(_ x: Double, _ y: Double, _ size: Double = 40, order: Int = 0, from: String? = nil) -> TeamMotion.Slot { .init(values: .init(x, y, size, 1), order: order, from: from) }
    private func run(_ m: TeamMotion, _ seconds: Double) { for _ in 0..<Int(seconds * 60) { m.advance(1.0 / 60) } }

    @Test(arguments: MotionFeel.allCases) func aThingTravelsFromOneScreenToTheOther(feel: MotionFeel) {
        let m = motion(feel)
        m.enter("home")
        m.place("orb:p:mia", slot(100, 100), on: "home")
        #expect(m.at("orb:p:mia") == CGPoint(x: 100, y: 100))
        m.place("orb:p:mia", slot(400, 300, 60), on: "plan")  // laid out before the switch is known
        #expect(m.bodies["orb:p:mia"]!.goal.x == 100)
        m.enter("plan")
        run(m, 0.1)
        #expect((101..<400).contains(m.at("orb:p:mia")!.x))
        run(m, 3)
        #expect(!m.bodies["orb:p:mia"]!.moving && abs(m.at("orb:p:mia")!.x - 400) < 0.3 && abs(m.look("orb:p:mia")!.size - 60) < 0.3)
    }

    @Test func turningBackHalfwayNeverJumps() {
        let m = motion()
        m.enter("home"); m.place("a", slot(0, 0), on: "home"); m.place("a", slot(800, 0), on: "plan"); m.enter("plan")
        var last = 0.0, worst = 0.0
        for i in 0..<120 {
            if i == 12 { m.place("a", slot(0, 0), on: "home"); m.enter("home") }
            m.advance(1.0 / 60)
            worst = max(worst, abs(m.at("a")!.x - last)); last = m.at("a")!.x
        }
        #expect(worst < 90 && abs(last) < 8)
    }

    @Test func aScrolledPageKeepsThingsWhereTheyWereSeen() {
        let m = motion()
        m.enter("home"); m.place("a", slot(10, 500), on: "home")
        m.enter("plan", scrolled: 200)
        #expect(m.at("a")!.y == 300)
    }

    @Test func aNewCardComesOutOfItsAuthorsHands() {
        let m = motion()
        m.enter("board"); m.place("orb:p:ines", slot(50, 600), on: "board")
        run(m, 1)
        m.place("pin:9", slot(700, 90, 300, from: "orb:p:ines"), on: "board")
        #expect(m.at("pin:9") == CGPoint(x: 50, y: 600) && m.look("pin:9")!.opacity == 0)
        run(m, 3)
        #expect(abs(m.at("pin:9")!.x - 700) < 0.3 && m.look("pin:9")!.opacity > 0.99)
    }

    @Test func lessMotionPutsEverythingInPlaceAtOnce() {
        let m = motion(still: true)
        m.enter("home"); m.place("orb:p:mia", slot(0, 0), on: "home"); m.place("orb:p:mia", slot(500, 0), on: "plan"); m.enter("plan")
        #expect(m.at("orb:p:mia")!.x == 500 && m.look("orb:p:mia") == nil)
        m.hop("orb:p:mia")
        m.fly("Yes", quiet: false, from: "x", to: "orb:p:mia")
        #expect(m.bodies["orb:p:mia"]!.hops.isEmpty && m.flights.isEmpty)
    }

    @Test func anAnswerFliesToTheOneWhoAskedAndIsGone() {
        let m = motion()
        m.enter("home"); m.place("orb:p:ines", slot(600, 100), on: "home"); m.mark("b", CGRect(x: 0, y: 300, width: 100, height: 30))
        m.fly("Yes", quiet: false, from: "b", to: "orb:p:ines")
        #expect(m.flights.count == 1)
        run(m, 0.35)
        #expect(m.at("flight:b")!.x > 300 && m.look("orb:p:ines")!.lift > 0)
        run(m, 1)
        #expect(m.flights.isEmpty && m.bodies["flight:b"] == nil)
    }

    @Test func eyesFollowANearPointerOnly() {
        let m = motion()
        m.enter("home"); m.place("orb:p:mia", slot(100, 100), on: "home")
        m.point(CGPoint(x: 200, y: 100)); run(m, 1)
        #expect(m.gaze("orb:p:mia").width > 0.8)
        m.point(CGPoint(x: 1100, y: 100)); run(m, 1)
        #expect(abs(m.gaze("orb:p:mia").width) < 0.05)
    }

    @Test func aThrownCardFindsTheNearestPlace() {
        let m = motion()
        m.enter("board"); m.place("pin:1", slot(100, 100), on: "board"); m.place("pin:2", slot(500, 100), on: "board")
        m.grab("pin:1"); m.drag("pin:1", to: CGPoint(x: 420, y: 140)); run(m, 0.2)
        #expect(m.at("pin:1") == CGPoint(x: 420, y: 140))  // stays in the hand
        #expect(m.nearest(CGPoint(x: 420, y: 140), ["pin:1", "pin:2"]) == "pin:2")
        #expect(BoardView.moved([1, 2, 3], 1, to: 2) == [2, 1, 3] && BoardView.moved([1, 2, 3], 3, to: 1) == [3, 1, 2])
        m.release("pin:1", .zero); run(m, 3)
        #expect(abs(m.at("pin:1")!.x - 100) < 0.3)
    }

    @Test func whatHappenedIsReadFromTheChange() {
        let old = Shots.sampleTeam()
        #expect(TeamHappening.between(nil, old).isEmpty && TeamHappening.between(old, old).isEmpty)
        var asks = old; var ask = asks.project!.asks[0]; ask.id = "new"; ask.who = "mia"; asks.project!.asks.append(ask)
        #expect(TeamHappening.between(old, asks).contains(.asks(project: "p1", who: "mia")))
        var moved = old; moved.project!.steps[2].status = "done"; moved.project!.steps[4].status = "working"; moved.project!.steps[4].who = "mia"
        #expect(TeamHappening.between(old, moved).contains(.moved(project: "p1", who: "mia")))
        var ready = old; ready.project = Shots.sampleProject(ready: true)
        #expect(TeamHappening.between(old, ready).contains(.finished(project: "p1")))
        #expect(TeamSound.name(for: [.finished(project: "p1")]) == "Glass" && TeamSound.name(for: [.moved(project: "p1", who: "mia")]) == nil)
    }

    @Test func theChoicesAreKeptAndSoundIsOffAtFirst() {
        let suite = "ai.colleo.motion-tests"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        defer { d.removePersistentDomain(forName: suite) }
        let s = AppState(store: d)
        #expect(s.team.feel == .showy && !s.team.teamSounds)
        var played: [String] = []
        s.team.playSound = { played.append($0) }
        var ready = Shots.sampleTeam(); ready.project = Shots.sampleProject(ready: true)
        s.team.changed(Shots.sampleTeam()); s.team.changed(ready)
        #expect(played.isEmpty)
        s.team.teamSounds = true; s.team.feel = .calm
        s.team.changed(Shots.sampleTeam()); s.team.changed(ready)
        #expect(played == ["Pop", "Glass"] || played == ["Glass"])
        s.applyFromPhone(SettingsSet(key: "dashboardMotion", value: "lively"))
        #expect(s.team.feel == .lively && AppState(store: d).team.feel == .lively && AppState(store: d).team.teamSounds)
    }
}
