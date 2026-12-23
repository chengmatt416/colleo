import AppKit
import Foundation
import Testing

@testable import ColleoClient
@testable import ColleoCore

@MainActor
@Suite struct TakeoverSessionTests {
    func session(tap: Bool = true, mode: InputMode = .background) -> ClientSession {
        var c = SessionConfig()
        c.mode = mode
        c.captureEnabled = false
        let s = ClientSession(config: c, overlay: OverlayController())
        if tap { s.tap = UserInputTap(clock: s.clock) }
        return s
    }

    func say(_ s: ClientSession, _ type: String, _ data: JSONValue) { s.handle(Envelope(type: type, ts: 0, data: data)) }
    func command(_ mode: String) -> WireCommand {
        try! JSONDecoder().decode(WireCommand.self, from: Data(#"{"cmd_id":"c1","line":"wait 1","mode":"\#(mode)"}"#.utf8))
    }

    /// The brain alone can never move this session to the real pointer.
    @Test func onlyTheUsersYesHereTurnsTakeoverOn() {
        let s = session()
        say(s, "run.state", ["paused": false, "takeover": true])
        #expect(!s.takeover && s.executor.mode == .background && s.backend(for: command("drive")) == nil)
        s.setTakeover(true)
        #expect(!s.takeover)  // until the brain says it began
        say(s, "run.state", ["paused": false, "takeover": true])
        #expect(s.takeover && s.executor.mode == .drive)
        #expect(s.backend(for: command("drive")) != nil && s.backend(for: command("background")) == nil)
        say(s, "computer.label.updated", ["label": "Thinking"])
        #expect(s.acceptsTakeover)  // touching the mouse pauses now
        say(s, "run.state", ["paused": false, "takeover": false])  // the task ended
        #expect(!s.takeover && s.executor.mode == .background && s.backend(for: command("drive")) == nil)
        say(s, "run.state", ["paused": false, "takeover": true])  // one task only
        #expect(!s.takeover)
    }

    @Test func aColleagueTheUserAllowedMayUseTheRealPointer() {
        let s = session()
        s.colleagueOnScreen = { true }  // the app noted the user's yes
        #expect(s.blocked(command("drive")) == "mode_changed")
        say(s, "run.state", ["paused": false, "takeover": true])
        #expect(s.takeover && s.backend(for: command("drive")) != nil)
        s.colleagueOnScreen = { false }
        say(s, "run.state", ["paused": false, "takeover": false])
        say(s, "run.state", ["paused": false, "takeover": true])
        #expect(!s.takeover)
    }

    @Test func anOldStopIsNamedAndOnlyTheUserEndsIt() {
        let s = session()
        s.userStop()
        #expect(s.backend(for: command("background")) == nil && s.blocked(command("background")) == "input_stopped")
        s.resumeInput()
        #expect(s.backend(for: command("background")) != nil)
    }

    @Test func theAgentsQuestionIsAPromptAndANoKeepsBackground() {
        let s = session()
        s.start0()
        let ask: JSONValue = ["takeover_id": "t1", "reason": "The canvas ignores background drags", "countdown_s": 60]
        say(s, "takeover.request", ask)
        let shown = s.overlay!.model.confirm
        #expect(shown?.id == "t1" && shown?.summary.contains("canvas") == true)
        let sent = s.connection.sentEvents
        s.overlay!.model.answerConfirm(false)
        #expect(s.connection.sentEvents == sent + 1)
        say(s, "run.state", ["paused": false, "takeover": true])
        #expect(!s.takeover)
    }

    @Test func withoutTheInputTapTakeoverIsNotOffered() {
        let s = session(tap: false)
        #expect(!s.capabilities.contains("takeover") && s.capabilities.contains("task.pause"))
        #expect(session().capabilities.contains("takeover"))
        #expect(!session(mode: .drive).capabilities.contains("takeover"))
        s.setTakeover(true)
        say(s, "run.state", ["paused": false, "takeover": true])
        #expect(!s.takeover)
    }

    /// Without anyone to press Resume, a touch of the mouse still stops.
    @Test func theCommandLineClientNeverOffersPause() {
        let s = ClientSession(config: SessionConfig())
        #expect(!s.capabilities.contains("task.pause") && !s.capabilities.contains("task.steer"))
    }

    @Test func pauseDropsWhatWaitsAndResumeAsksTheBrain() {
        let s = session()
        say(s, "computer.commands", ["cmds": [["cmd_id": "a", "line": "wait 5000", "mode": "background"], ["cmd_id": "b", "line": "wait 1", "mode": "background"]]])
        #expect(s.inputUnfinished)
        s.pauseTask()
        #expect(!s.inputUnfinished)
        var states: [RunState] = []
        s.events.runState = { states.append($0) }
        say(s, "run.state", ["paused": true, "takeover": false, "reason": "user"])
        #expect(states == [RunState(paused: true, takeover: false, reason: "user")] && s.overlay!.model.state == .paused)
        let sent = s.connection.sentEvents
        s.resumeTask()
        #expect(s.connection.sentEvents == sent + 1)
    }

    @Test func heardAudioIsKeptByFrameAndForgotten() {
        let h = ClientSession.HeardAudio()
        for i in 1...10 { h.keep(Data([UInt8(i)]), seq: UInt32(i)) }
        #expect(h.take(3, 5) == Data([3, 4, 5]))
        #expect(h.take(1, 6) == Data([6]))  // 1 and 2 went with the first
        h.clear()
        #expect(h.take(0, 100).isEmpty)
        let chunk = Data(count: 100_000)
        for i in 0..<100 { h.keep(chunk, seq: UInt32(i)) }
        #expect(h.take(0, 100).count <= ClientSession.HeardAudio.maxBytes)
    }

    /// The runner's loop with painted frames: acts, lets go, says how it went.
    @Test func aReflexRunActsReportsAndLetsGo() throws {
        guard case .react(let spec)? = CommandParser.parse(
            "react 5s when object 0 0 40 40 hold right 50 every 100; stop when still 400 0 0 40 40")?.command else { return #expect(Bool(false)) }
        let clock = SessionClock()
        var sent: [Command] = []
        let r = ReflexRunner(spec: spec, mapping: Mapping(shotW: 40, shotH: 40, display: Displays.geometry(for: CGMainDisplayID())),
                             display: Displays.geometry(for: CGMainDisplayID()), clock: clock,
                             act: { sent.append($0); return nil }, cancelled: { false }, front: { nil })
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 40, 40, kCVPixelFormatType_32BGRA, nil, &pb)
        let p = try #require(pb)
        CVPixelBufferLockBaseAddress(p, [])
        memset(CVPixelBufferGetBaseAddress(p)!, 255, CVPixelBufferGetBytesPerRow(p) * 40)
        for y in 10..<20 { memset(CVPixelBufferGetBaseAddress(p)! + y * CVPixelBufferGetBytesPerRow(p) + 40, 0, 40) }
        CVPixelBufferUnlockBaseAddress(p, [])
        let out = r.play(next: { _ in Thread.sleep(forTimeInterval: 0.016); return .init(pixels: p, at: clock.now()) }, failure: { nil })
        #expect(out.ok && out.via == "react" && out.observed["react"]?.contains("stop rule 2 held") == true, "\(out)")
        #expect(sent.first == .hold(key: "right") && sent.last == .release(key: "right"))
        #expect(sent.filter { $0 == .hold(key: "right") }.count == sent.filter { $0 == .release(key: "right") }.count)
    }
}

extension ClientSession {
    /// The overlay callbacks `start` wires, without a connection.
    func start0() { overlay?.model.onConfirm = { [weak self] id, ok in self?.confirmed(id, ok) } }
}
