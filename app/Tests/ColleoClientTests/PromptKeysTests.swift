import AppKit
import Foundation
import Testing

@testable import ColleoClient
import ColleoCore

/// Answering prompts from the keyboard: only once the prompt has it, never
/// too early, never with a repeated key or one Colleo posted.
@Suite struct PromptKeysTests {
    final class Box: @unchecked Sendable {
        var t = 100.0
        var injected: String?
        var confirms: [Bool] = []
        var picks: [Int?] = []
    }

    func model() -> (BuddyModel, Box) {
        let m = BuddyModel(), b = Box()
        m.clock = { b.t }
        m.injectedReason = { b.injected }
        m.onConfirm = { _, ok in b.confirms.append(ok) }
        m.onDecision = { _, n, _ in b.picks.append(n) }
        return (m, b)
    }

    @MainActor func wait(_ done: () -> Bool) async {
        let end = Date().addingTimeInterval(5)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @MainActor @Test func returnApprovesOnlyWithTheKeyboardAndAfterTheWait() async {
        let (m, b) = model()
        m.requestConfirm(id: "c", summary: "Press Send", countdown: 20)
        b.t = 103
        #expect(!m.promptKey(.accept))  // no keyboard yet: not the prompt's key
        m.takeKeys()
        #expect(m.highlighted == 1)
        b.t = 103.3
        #expect(m.promptKey(.accept))
        #expect(m.confirm != nil && b.confirms.isEmpty)  // 0.3 s after: swallowed
        b.t = 103.6
        m.promptKey(.accept, isRepeat: true)  // a held Return never approves
        b.injected = "Colleo was posting input"
        m.promptKey(.accept)
        #expect(!m.confirmFlash)
        b.injected = nil
        m.promptKey(.accept)
        await wait { !b.confirms.isEmpty }
        #expect(b.confirms == [true] && m.highlighted == nil && !m.keysTaken)
    }

    @MainActor @Test func arrowsMoveAndEscapeAlwaysDenies() async {
        let (m, b) = model()
        m.requestConfirm(id: "c", summary: "Press Send", countdown: 20)
        m.takeKeys()
        b.t = 101
        m.promptKey(.next)
        #expect(m.highlighted == 0)
        m.promptKey(.accept)
        await wait { !b.confirms.isEmpty }
        #expect(b.confirms == [false])
        m.requestConfirm(id: "d", summary: "Press Send", countdown: 20)
        m.takeKeys()
        m.promptKey(.deny)  // at once
        await wait { b.confirms.count == 2 }
        #expect(b.confirms == [false, false])
    }

    @MainActor @Test func numbersAndArrowsChooseAnOption() async {
        let (m, b) = model()
        for (keys, pick) in [([BuddyModel.PromptKey.choice(3)], 3), ([.next, .accept], 2), ([.previous, .accept], 3), ([.choice(4), .accept], 1)] {
            let n = b.picks.count
            m.requestDecision(id: "d\(n)", prompt: "Which?", options: ["A", "B", "C"], countdown: 20)
            m.takeKeys()
            b.t += 1
            keys.forEach { m.promptKey($0) }
            await wait { b.picks.count > n }
            #expect(b.picks.last == pick)
        }
    }

    @Test func keysAreReadByCodeAndShortcutsAreNot() {
        typealias K = BuddyModel.PromptKey
        #expect(K(keyCode: 36, characters: "\r", modifiers: []) == .accept)
        #expect(K(keyCode: 53, characters: nil, modifiers: []) == .deny)
        #expect(K(keyCode: 48, characters: "\t", modifiers: .shift) == .previous)
        #expect(K(keyCode: 19, characters: "2", modifiers: []) == .choice(2))
        #expect(K(keyCode: 36, characters: "\r", modifiers: .command) == nil)
        #expect(K(keyCode: 0, characters: "a", modifiers: []) == nil)
    }

    @MainActor @Test func theKeyboardWaitsUntilTheUserStopsTyping() {
        let (m, _) = model()
        let k = PromptKeyboard(model: m)
        var quiet = 0.1, posting = false
        k.sinceLastKey = { quiet }
        k.posting = { posting }
        m.requestConfirm(id: "c", summary: "Press Send", countdown: 20)
        k.tick()
        #expect(!m.keysTaken)
        quiet = 1
        posting = true
        k.tick()
        #expect(!m.keysTaken)
        posting = false
        k.tick()
        #expect(m.keysTaken && m.highlighted == 1)
    }

    /// The microphone hearing something is not an answer: the prompt stays.
    @Test func talkingNeverAnswersAPrompt() {
        let (m, b) = model()
        m.requestConfirm(id: "c", summary: "Press Send", countdown: 20)
        m.hear()
        #expect(m.confirm != nil && b.confirms.isEmpty)
    }

    @MainActor @Test func returnStartsAPlanAndEscapeCancelsIt() {
        for (key, expected) in [(BuddyModel.PromptKey.accept, true), (.deny, false)] {
            let (m, b) = model()
            var answers: [Bool] = []
            m.answerReview = { answers.append($0) }
            m.review = "p#1"
            #expect(m.promptID == "p#1")
            m.takeKeys()
            m.promptKey(.accept)
            #expect(answers.isEmpty)  // too early
            b.t += 1
            m.review = "p#2"  // changed since: the wait starts again
            #expect(!m.keysTaken)
            m.takeKeys()
            b.t += 1
            m.promptKey(key)
            #expect(answers == [expected] && m.review == nil && b.confirms.isEmpty)
        }
    }
}
