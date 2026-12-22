import CoreGraphics
import Foundation
import Testing
@testable import ColleoClient
@testable import ColleoCore

/// The user's mouse and keyboard from a phone: where a touch lands, what is
/// held, and that nothing stays pressed.
@Suite struct RemoteHandsTests {
    final class Desk {
        let poster = RecordingPoster()
        var plain: [Bool] = []
        lazy var hands = RemoteHands(poster: poster, plain: { [unowned self] in plain.append($0) }) {
            DisplayGeometry(id: 2, x: 1000, y: 100, widthPt: 801, heightPt: 401, scale: 2)
        }
        func play(_ json: String) throws { hands.play(try JSONDecoder().decode([[JSONValue]].self, from: Data(json.utf8))) }
        var kinds: [OSEvent.Kind] { poster.log.map(\.0.kind) }
        var events: [OSEvent] { poster.log.map(\.0) }
    }

    @Test func aTouchLandsWhereThePictureShowsIt() throws {
        let d = Desk()
        try d.play(#"[["m",0.5,0.5],["d",0,0.5,0.5,1],["m",1,2],["u",0,1,1,1]]"#)
        #expect(d.kinds == [.mouseMove, .mouseDown, .mouseDrag, .mouseUp])
        #expect(d.events[0].x == 1400 && d.events[0].y == 300)
        #expect(d.events[2].x == 1800 && d.events[2].y == 500)  // kept on that screen
        #expect(d.poster.log.allSatisfy { $0.1 == .system })
    }

    @Test func aDoubleClickAndARightClick() throws {
        let d = Desk()
        try d.play(#"[["d",0,0,0,2],["u",0,0,0,2],["d",1,0,0,1],["u",1,0,0,1]]"#)
        #expect(d.events.map(\.clickState) == [1, 2, 2, 1, 1])
        #expect(d.events.last?.button == .right)
    }

    @Test func modifiersGoWithTheNextKey() throws {
        let d = Desk()
        try d.play(#"[["k","cmd",1],["k","c",1],["k","c",0],["k","cmd",0]]"#)
        let cmd = Keys.modifierFlags["cmd"]!
        #expect(d.events.map(\.flags) == [cmd, cmd, cmd, 0])
        #expect(d.plain == [false, false])  // real keys want the user's own input method
    }

    @Test func textArrivesWholeWithTheInputMethodAtRest() throws {
        let d = Desk()
        try d.play(#"[["t","你好 👩‍👩‍👧\nabcdefghijklmnopqrstuvwxyz"]]"#)
        #expect(d.events.compactMap(\.text).joined() == "你好 👩‍👩‍👧abcdefghijklmnopqrstuvwxyz")
        #expect(d.kinds.filter { $0 == .keyDown }.count == 1)
        #expect(d.events.compactMap(\.text).allSatisfy { $0.utf16.count <= 20 })
        #expect(d.plain == [true])
    }

    @Test func nothingStaysPressed() throws {
        let d = Desk()
        try d.play(#"[["d",0,0.5,0.5,1],["k","shift",1],["k","a",1]]"#)
        d.poster.clear()
        d.hands.release()
        #expect(d.kinds == [.mouseUp, .keyUp, .keyUp])
        #expect(d.events.last?.flags == 0 && d.plain.last == false)
        d.poster.clear()
        d.hands.release()
        #expect(d.kinds.isEmpty)
    }

    @Test func nonsenseIsLeftOut() throws {
        let d = Desk()
        try d.play(#"[["m",0.5],["x",1,2],["k","hyperdrive",1],["d",9,0,0,1],["u",0,0,0,1],["s",0,0,99999,0],["m","a","b"]]"#)
        #expect(d.kinds.isEmpty)
    }

    @Test func itCountsAsTheUserNotTheAgent() throws {
        for (poster, agent) in [(CGEventPoster(mark: RemoteHands.mark), false), (CGEventPoster(), true)] {
            let ev = try #require(CGEvent(keyboardEventSource: poster.source, virtualKey: 0, keyDown: true))
            poster.tag(ev, flags: 0)
            #expect(ev.getIntegerValueField(.eventSourceUserData) == (agent ? Colleo.eventTag : RemoteHands.mark))
            #expect(InjectedInput.isOurs(ev) == agent)
        }
    }

    @Test func scrollingIsCountedInPoints() throws {
        let d = Desk()
        try d.play(#"[["s",0.5,0.5,0,-37.4]]"#)
        #expect(d.kinds == [.mouseMove, .scroll] && d.events[1].pixels && d.events[1].dy == -37)
    }
}
