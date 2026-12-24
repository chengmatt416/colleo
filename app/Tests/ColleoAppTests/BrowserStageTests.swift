import AppKit
import SwiftUI
import Testing
@testable import ColleoApp
import ColleoCore

private let jpeg: String = {
    let i = NSImage(size: NSSize(width: 160, height: 100), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
    let b = NSBitmapImageRep(data: i.tiffRepresentation!)!
    return b.representation(using: .jpeg, properties: [:])!.base64EncodedString()
}()

@MainActor private func stage() -> (BrowserStage, () -> [BrowserInput], AppState) {
    let defaults = UserDefaults(suiteName: "stage-" + UUID().uuidString)!
    let state = AppState(store: defaults), s = BrowserStage(state: state)
    s.windowless = true
    final class Box { var sent: [BrowserInput] = [] }
    let box = Box()
    s.send = { box.sent.append($0) }
    return (s, { box.sent }, state)
}

@MainActor @Test func picturesAreAskedForOnlyWhileSomebodyLooks() {
    let (s, sent, state) = stage()
    withExtendedLifetime(state) {
        s.arrived(BrowserView(url: "https://a.example/", title: "A", jpeg: jpeg, who: "mia"))
        #expect(sent().isEmpty)
        s.look("mia")
        s.look("mia")  // the dashboard and the stage at once
        s.away("mia")
        #expect(sent().map(\.kind) == ["show"])
        s.away("mia")
        s.away("mia")
        #expect(sent().map(\.kind) == ["show", "hide"])
        #expect(sent().allSatisfy { $0.who == "mia" })
    }
}

@MainActor @Test func doneLetsTheHelperGoOn() {
    let (s, sent, state) = stage()
    withExtendedLifetime(state) {
        s.arrived(BrowserView(url: "https://a.example/", title: "A", jpeg: jpeg, place: "stage", asks: "Please sign in"))
        #expect(s.pages["colleo"]?.view.asks == "Please sign in")
        s.done("colleo")
        #expect(s.pages["colleo"]?.view.asks == nil)
        #expect(sent() == [BrowserInput("done")])
    }
}

@MainActor @Test func theDashboardShowsThePageWhenItIsInFront() {
    let (s, _, state) = stage()
    withExtendedLifetime(state) {
        s.windowless = false
        s.dashboardShows = { $0 == "mia" }
        s.arrived(BrowserView(url: "https://a.example/", title: "A", jpeg: jpeg, who: "mia", place: "stage"))
        #expect(state.team.onStage == "mia" && state.team.tab == .showcase && s.open == nil)
    }
}

@MainActor @Test func aClickLandsWhereItWasMade() {
    let page = CGSize(width: 160, height: 100), view = CGSize(width: 160, height: 200)  // bars of 50 above and below
    #expect(StageNSView.place(CGPoint(x: 80, y: 100), page: page, in: view) == CGPoint(x: 0.5, y: 0.5))
    #expect(StageNSView.place(CGPoint(x: 80, y: 20), page: page, in: view) == nil)
    #expect(StageNSView.mods([.shift, .command]) == ["command", "shift"])
}

@MainActor @Test func typingWorksWithEveryInputMethod() {
    let v = StageNSView(frame: .zero)
    var sent: [BrowserInput] = []
    v.act = { sent.append($0) }
    v.setMarkedText("ㄋㄧ", selectedRange: NSRange(), replacementRange: NSRange())
    #expect(sent.isEmpty && v.hasMarkedText())  // nothing goes out before it is chosen
    v.insertText("你好", replacementRange: NSRange())
    v.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    v.doCommand(by: #selector(NSResponder.moveLeftAndModifySelection(_:)))
    #expect(sent == [BrowserInput("text", text: "你好"), BrowserInput("key", text: "Enter"), BrowserInput("key", text: "ArrowLeft", mods: ["shift"])])
    #expect(!v.hasMarkedText())
}

@MainActor @Test func theTeamPicksTheEngineUnlessTheUserFixedOne() async {
    let p = BrowserPlugin(preview: .init(ready: true, use: "own", chromium: true, webkit: true, core: "chromium", picks: true))
    #expect(p.fixed == nil)
    p.take(#"{"supported": true, "ready": true, "ardia": true, "update": false, "use": "own", "window": false, "size_mb": 0, "webkit": true, "chromium": true, "core": "webkit", "picks": false}"#)
    #expect(p.fixed == .webkit)
}

@Suite struct FaceClockTests {
    @Test func aCalmFaceIsDrawnTwicePerBlink() {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let e = Array(FaceClock(blinks: true).entries(from: start, mode: .normal).prefix(9))
        #expect(e.first == start)
        #expect(zip(e, e.dropFirst()).allSatisfy { $0 < $1 })
        #expect(e.last!.timeIntervalSince(start) > 13)
        for (i, d) in e.dropFirst().enumerated() {
            #expect((d.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4.6) < 0.13) == (i % 2 == 0))
        }
    }
}
