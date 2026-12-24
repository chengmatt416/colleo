import Foundation
import Testing
@testable import ColleoClient
@testable import ColleoCore

/// The screen is read only while the brain needs it (`screen.need`).
@Suite struct ScreenRestTests {
    @Test func restsWhenToldAndOnlyWithCapture() {
        var cfg = SessionConfig()
        #expect(ClientSession(config: cfg).capabilities.contains("screen.rest"))
        let s = ClientSession(config: cfg), c = s.newCapturer()
        s.capturer = c
        s.capturing = true
        s.screenNeed(ScreenNeed(on: true, fps: 1))
        c.queue.sync {}
        #expect(c.fps == 1 && !s.screenResting)
        s.screenNeed(ScreenNeed(on: true))
        c.queue.sync {}
        #expect(c.fps == nil)
        s.screenNeed(ScreenNeed(on: false))
        #expect(s.screenResting && c.stopped && !s.capturing)
        cfg.captureEnabled = false
        let off = ClientSession(config: cfg)
        off.screenNeed(ScreenNeed(on: false))
        #expect(!off.capabilities.contains("screen.rest") && !off.screenResting)
    }

    @Test func thePreviewReadsHalfAsOftenInLowPowerMode() {
        #expect(PiPFeed.pace(large: true, saving: false) == 30 && PiPFeed.pace(large: true, saving: true) == 15)
        #expect(PiPFeed.pace(large: false, saving: false) == 12 && PiPFeed.pace(large: false, saving: true) == 6)
    }
}
