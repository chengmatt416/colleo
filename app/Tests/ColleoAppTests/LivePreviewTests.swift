import CoreGraphics
import ColleoCore
import Testing
@testable import ColleoApp
@testable import ColleoClient

@MainActor
@Suite struct LivePreviewTests {
    func wanted(on: Bool = true, background: Bool = true, working: Bool = true, handsOn: Bool = false,
                dismissed: Bool = false, agent: Int32? = 5, front: Int32? = 9) -> Bool {
        PiPWindow.wanted(on: on, background: background, working: working, handsOn: handsOn, dismissed: dismissed,
                         agentPID: agent, frontPID: front)
    }

    @Test func itShowsOnlyWhileColleoWorksBehindTheUser() {
        #expect(wanted())
        #expect(!wanted(on: false) && !wanted(background: false) && !wanted(working: false) && !wanted(dismissed: true) && !wanted(agent: nil))
        #expect(!wanted(front: 5))  // that window is in front already
        #expect(wanted(handsOn: true, front: 5))  // Hand back stays in reach
    }

    @Test func itPicksTheAppsFrontNormalWindow() {
        func w(_ id: Int, _ pid: Int, _ layer: Int, _ size: CGFloat) -> [String: Any] {
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowAlpha as String: 1.0,
             kCGWindowBounds as String: CGRect(x: 1, y: 2, width: size, height: size).dictionaryRepresentation]
        }
        let list = [w(1, 9, 0, 500), w(2, 5, 25, 500), w(3, 5, 0, 40), w(4, 5, 0, 400), w(5, 5, 0, 900)]
        #expect(PiPFeed.pick(list, pid: 5)?.id == 4)
        #expect(PiPFeed.pick(list, pid: 7) == nil)
    }

    @Test func enlargedItKeepsTheWindowsShapeOnScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1500, height: 900)
        for win in [CGRect(x: 0, y: 0, width: 1200, height: 800), CGRect(x: 0, y: 0, width: 400, height: 900)] {
            let s = PiPWindow.size(expanded: true, window: win, screen: screen)
            #expect(s.width <= screen.width && s.height <= screen.height * 0.75)
        }
        let fit = PiPSurfaceCardView.fit(CGSize(width: 200, height: 100), in: CGSize(width: 300, height: 300))
        #expect(fit == CGSize(width: 300, height: 150))
    }

    @Test func voiceDefaultsToThisMacAndNamesNoCompany() {
        let state = onboardingState()
        #expect(state.voiceSource == .mac && state.effectiveLiveProvider == "voice:mac")
        #expect(state.recipients(includeLive: true) == state.recipients(includeLive: false))
    }

    @Test func takeoverIsRefusedWhereItMakesNoSense() {
        let state = onboardingState()
        state.forcedMode = .dryRun
        state.setTakeover(true)
        #expect(!state.takeoverOn)
    }
}
