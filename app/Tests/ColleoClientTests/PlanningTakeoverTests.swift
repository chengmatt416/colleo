import Foundation
import Testing
@testable import ColleoClient
@testable import ColleoCore

@Suite struct PlanningTakeoverTests {
    @MainActor @Test func stopPendingPlanningBeforeTheFirstCommand() {
        var cfg = SessionConfig()
        cfg.mode = .drive
        cfg.driveConsent = true
        cfg.captureEnabled = false
        let session = ClientSession(config: cfg)
        session.handle(Envelope(type: EventType.labelUpdated, ts: 0, data: ["label": "Thinking"]))
        #expect(session.inFlight == nil && session.queue.isEmpty)
        session.userInput(.interrupt)
        #expect(session.connection.sentEvents == 1)
        session.userInput(.interrupt)
        #expect(session.connection.sentEvents == 1)
        session.handle(Envelope(type: EventType.labelUpdated, ts: 0, data: ["label": "Paused"]))
        session.handle(Envelope(type: EventType.labelUpdated, ts: 1, data: ["label": "Thinking"]))
        session.userInput(.interrupt)
        #expect(session.connection.sentEvents == 2)
    }

    @MainActor @Test func takeoverUsesTheExistingInputThresholdAndStopsLateCommands() {
        var config = SessionConfig()
        config.mode = .dryRun
        let s = ClientSession(config: config)
        let tap = UserInputTap(clock: s.clock)
        tap.agentBusy = { s.acceptsTakeover }
        tap.onDecision = { d, _ in s.userInput(d) }
        s.handle(Envelope(type: EventType.labelUpdated, ts: 0, data: ["label": "Thinking"]))
        #expect(s.acceptsTakeover)
        #expect(tap.handle(ObservedInput(kind: .keyDown, userData: Colleo.eventTag, time: 0)) == .ignore)
        for i in 0..<8 {
            tap.handle(ObservedInput(kind: .mouseMove, time: 0.01 * Double(i), x: 12 * Double(i), y: 0))
        }
        #expect(!s.acceptsTakeover && s.connection.sentEvents == 1)
        s.handle(Envelope(type: EventType.labelUpdated, ts: 1, data: ["label": "Working"]))
        s.handle(Envelope(type: EventType.commands, ts: 1,
                          data: ["cmds": [["cmd_id": "late", "line": "click 10 10", "mode": "dry-run"]]]))
        #expect(!s.acceptsTakeover && !s.busy && s.queue.isEmpty && s.connection.sentEvents == 1)
        s.handle(Envelope(type: EventType.labelUpdated, ts: 2, data: ["label": "Paused"]))
        #expect(!s.acceptsTakeover)
        s.handle(Envelope(type: EventType.labelUpdated, ts: 3, data: ["label": "Working"]))
        #expect(s.acceptsTakeover)
    }

    @MainActor @Test func typingDuringGuideBackgroundOrConfirmationDoesNotCancelTheTask() {
        for mode in InputMode.allCases {
            var config = SessionConfig()
            config.mode = mode
            let s = ClientSession(config: config)
            #expect(!s.acceptsTakeover)
            s.handle(Envelope(type: EventType.labelUpdated, ts: 0, data: ["label": "Thinking"]))
            #expect(s.acceptsTakeover == (mode == .dryRun || mode == .drive))
            s.handle(Envelope(type: EventType.labelUpdated, ts: 1, data: ["label": "Waiting for you"]))
            #expect(!s.acceptsTakeover)
            s.handle(Envelope(type: EventType.labelUpdated, ts: 2, data: ["label": "Listening"]))
            #expect(!s.acceptsTakeover)
        }
    }

    /// Work in the background browser goes on while the user uses the Mac.
    /// The first step on the screen after it waits when the user is busy.
    @MainActor @Test func inputWhileTheBrowserWorksTakesNothingOver() {
        for busy in [false, true] {
            var cfg = SessionConfig()
            cfg.mode = .drive
            cfg.driveConsent = true
            cfg.captureEnabled = false
            cfg.inputTap = false
            let s = ClientSession(config: cfg)
            s.sinceInput = { busy ? 0.3 : 60 }
            s.handle(Envelope(type: EventType.labelUpdated, ts: 0, data: ["label": "Working", "offscreen": true]))
            #expect(!s.acceptsTakeover)
            s.userInput(.interrupt)
            #expect(s.connection.sentEvents == 0)
            s.handle(Envelope(type: EventType.labelUpdated, ts: 1, data: ["label": "Working", "offscreen": true]))
            s.handle(Envelope(type: EventType.commands, ts: 2, data: ["cmds": [["cmd_id": "a", "line": "wait 1", "mode": "drive"]]]))
            #expect(s.connection.sentEvents == (busy ? 1 : 0))
            #expect(s.acceptsTakeover == !busy)
        }
    }

    /// While a plan is only written, the user's mouse is just their mouse:
    /// the question that comes next must be shown.
    @MainActor @Test func inputWhileAPlanIsWrittenTakesNothingOver() throws {
        var cfg = SessionConfig()
        cfg.mode = .drive
        cfg.driveConsent = true
        cfg.captureEnabled = false
        cfg.inputTap = false
        let s = ClientSession(config: cfg, overlay: OverlayController())
        func plan(_ state: String) {
            s.handle(Envelope(type: EventType.planUpdated, ts: 0, data: [
                "plan_id": "p", "task_id": "1", "rev": 0, "state": .string(state), "title": "t", "summary": "",
                "assumptions": .array([]), "steps": .array([]),
            ]))
        }
        plan("drafting")
        s.handle(Envelope(type: EventType.labelUpdated, ts: 0, data: ["label": "Thinking"]))
        #expect(!s.acceptsTakeover)
        s.userInput(.interrupt)
        #expect(s.connection.sentEvents == 0)
        s.handle(Envelope(type: EventType.decisionRequest, ts: 1, data: [
            "decision_id": "d", "prompt": "Which colours?", "options": .array(["Warm", "Cool"]), "countdown_s": 300,
        ]))
        #expect(s.overlay?.model.decision?.prompt == "Which colours?")
        plan("running")
        s.handle(Envelope(type: EventType.labelUpdated, ts: 2, data: ["label": "Working"]))
        #expect(s.acceptsTakeover)
    }
}
