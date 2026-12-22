import Foundation
import Testing
@testable import ColleoCore

@Suite struct ScreensTests {
    let a = ScreenPlan.Display(id: 1, key: "a", isMain: true), b = ScreenPlan.Display(id: 2, key: "b"), c = ScreenPlan.Display(id: 3, key: "c")

    @Test func oneScreenIsAlwaysSharedWhateverWasChosen() {
        let p = ScreenPlan([a], chosen: ["a": .mine])
        #expect(p.shared == 1 && p.reserved.isEmpty && p.role(1) == .none)
    }

    @Test func nothingChosenChangesNothing() {
        let p = ScreenPlan([b, a], chosen: [:])
        #expect(p.shared == 1 && p.reserved.isEmpty)
    }

    @Test func screensSetAsideAreKeptOffAndWorkMovesToTheFreeOne() {
        let p = ScreenPlan([a, b, c], chosen: ["a": .mine, "c": .dashboard])
        #expect(p.shared == 2 && p.reserved == [1, 3])
        #expect(p.role(1) == .mine && p.role(3) == .dashboard)
    }

    @Test func anIPadGetsItsOwnAppUnlessTheUserSaysOtherwise() {
        let pad = ScreenPlan.Display(id: 4, key: "p", isPad: ScreenPlan.Display.isPad(named: "Sidecar Display (AirPlay)"))
        let p = ScreenPlan([a, pad], chosen: [:])
        #expect(p.role(4) == .control && p.shared == 1 && p.reserved == [4])
        #expect(ScreenPlan([a, pad], chosen: ["p": .none]).reserved.isEmpty)
        #expect(!ScreenPlan.Display.isPad(named: "Studio Display"))
    }

    @Test func withoutAFreeScreenTheUsersOwnIsStillTheLastToBeUsed() {
        let p = ScreenPlan([a, b], chosen: ["a": .mine, "b": .wall])
        #expect(p.shared == 2 && p.reserved == [1])
        let both = ScreenPlan([a, b], chosen: ["a": .mine, "b": .mine])
        #expect(both.shared == 1 && both.reserved == [2] && both.role(1) == .none)
    }
}

@Suite struct UtteranceGateTests {
    func tone(_ seconds: Double, _ level: Double) -> [Data] {
        let chunk = 1200  // 50 ms
        return (0..<Int(seconds * 20)).map { n in
            var d = Data()
            for i in 0..<chunk {
                var v = Int16(level * 32767 * sin(Double(n * chunk + i) * 0.06)).littleEndian
                withUnsafeBytes(of: &v) { d.append(contentsOf: $0) }
            }
            return d
        }
    }

    @Test func wordsEndAfterAPauseAndSilenceSaysNothing() {
        var g = UtteranceGate()
        #expect(tone(2, 0.002).allSatisfy { g.feed($0) == nil })
        #expect(tone(1, 0.2).allSatisfy { g.feed($0) == nil } && g.speaking)
        let out = tone(1.2, 0.002).compactMap { g.feed($0) }
        #expect(out.count == 1 && !g.speaking)
        // The second itself, a little before it, and the pause.
        let seconds = Double(out[0].count / 2) / UtteranceGate.rate
        #expect(seconds > 1.6 && seconds < 2.4)
    }

    @Test func aClickIsNotAnUtteranceAndEndlessTalkIsCut() {
        var g = UtteranceGate()
        #expect((tone(0.1, 0.4) + tone(1.5, 0.002)).allSatisfy { g.feed($0) == nil })
        #expect(tone(31, 0.2).compactMap { g.feed($0) }.count == 1)
    }
}
