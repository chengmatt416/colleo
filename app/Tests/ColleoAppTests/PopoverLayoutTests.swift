import AppKit
import SwiftUI
import Testing
@testable import ColleoApp
@testable import ColleoClient

/// Verifies the unified Figma Spotlight menu keeps its exact 640×57 footprint
/// across expanded, confirm, and decision states, and that decision prompts
/// enforce the same 0.5 s settle window and injected-input protection as confirmations.
@MainActor
@Test func spotlightMenuMatchesFigmaDimensionsAcrossStates() async throws {
    _ = NSApplication.shared
    let suite = "ai.colleo.popover-layout-tests"
    let store = try #require(UserDefaults(suiteName: suite))
    store.removePersistentDomain(forName: suite)
    defer { store.removePersistentDomain(forName: suite) }
    let state = AppState(store: store)
    state.keyIsSaved = { _ in true }
    state.chatgptSignIn = .missing
    state.antigravitySignIn = .missing
    state.status = .connected
    state.tasks = []
    state.overlay.model.confirm = nil
    state.overlay.model.decision = nil

    let host = PopoverView(state: state).makeController()
    #expect(host.preferredContentSize.width == SpotlightMetrics.totalWidth)
    #expect(host.preferredContentSize.height == SpotlightMetrics.height)
    #expect(host.view.frame.width == SpotlightMetrics.totalWidth)
    #expect(host.view.frame.height == SpotlightMetrics.height)

    // Pill widths match design/*.svg exactly
    #expect(SpotlightMetrics.pillWidth(for: .expanded) == 640)
    #expect(SpotlightMetrics.pillWidth(for: .confirm) == 512)
    #expect(SpotlightMetrics.pillWidth(for: .decision(optionCount: 4)) == 384)
    #expect(SpotlightMetrics.pillWidth(for: .decision(optionCount: 3)) == 448)
    #expect(SpotlightMetrics.pillWidth(for: .decision(optionCount: 2)) == 512)

    // Confirm state fits cleanly in the same 640×57 container
    state.overlay.model.requestConfirm(id: "c1", summary: "Send email?", countdown: 30)
    host.view.layoutSubtreeIfNeeded()
    let confirmSize = host.sizeThatFits(in: CGSize(width: 640, height: 57))
    #expect(confirmSize.width == 640 && confirmSize.height == 57)

    // The choice menu keeps the bar and adds one 57-high row for each option
    state.overlay.model.answerConfirm(false)
    state.overlay.model.requestDecision(id: "d1", prompt: "Which folder?", options: ["Work", "Personal", "Archive", "Desktop"], countdown: 30)
    host.view.layoutSubtreeIfNeeded()
    let decisionSize = host.sizeThatFits(in: CGSize(width: 640, height: 900))
    #expect(decisionSize.width == 640 && decisionSize.height == 57 + 4 * 67)
    state.overlay.model.answerDecision(nil)
}

@Test func decisionPromptEnforcesSettleAndInjectedInputGuard() {
    final class Box: @unchecked Sendable {
        var t = 200.0
        var injected: String?
        var replies: [(String, Int?, String?)] = []
        var log: [String] = []
    }
    let m = BuddyModel()
    let b = Box()
    m.clock = { b.t }
    m.injectedReason = { b.injected }
    m.onDecision = { id, choice, label in b.replies.append((id, choice, label)) }
    m.onLog = { b.log.append($0) }

    m.requestDecision(id: "d1", prompt: "Pick one", options: ["A", "B", "C"], countdown: 30)

    // First 0.5 s ignores choosing an option
    b.t = 200.2
    m.answerDecision(2, source: .click)
    #expect(m.decision != nil && b.replies.isEmpty)

    // Injected input ignores choosing an option
    b.t = 205.0
    b.injected = "the event was posted by Colleo"
    m.answerDecision(2, source: .key)
    #expect(m.decision != nil && b.replies.isEmpty)

    // Valid user click succeeds with label
    b.injected = nil
    m.answerDecision(2, source: .click)
    #expect(m.decision == nil)
    #expect(b.replies.count == 1)
    #expect(b.replies[0].0 == "d1")
    #expect(b.replies[0].1 == 2)
    #expect(b.replies[0].2 == "B")
    #expect(b.log.last == "decision d1 chose 2 (click)")
}

@Test func keyboardFlashRespectsGuardsAndShowsFeedback() {
    final class Box: @unchecked Sendable {
        var t = 300.0
        var injected: String?
        var decisions: [(String, Int?, String?)] = []
        var confirms: [(String, Bool)] = []
    }
    let m = BuddyModel()
    let b = Box()
    m.clock = { b.t }
    m.injectedReason = { b.injected }
    m.onDecision = { id, choice, label in b.decisions.append((id, choice, label)) }
    m.onConfirm = { id, ok in b.confirms.append((id, ok)) }

    #expect(SpotlightMetrics.orbDiameter == 54)
    #expect(SpotlightMetrics.pillWidth(for: .orb) == 54)
    #expect(SpotlightOrbStatus(buddyState: .working) == .working)
    #expect(SpotlightOrbStatus(buddyState: .listening) == .listening)
    #expect(SpotlightOrbStatus(buddyState: .error) == .error)
    #expect(SpotlightOrbStatus(buddyState: .done) == .done)

    // Decision flash refuses early input without flashing
    m.requestDecision(id: "d2", prompt: "Choose", options: ["One", "Two"], countdown: 30)
    b.t = 300.1
    m.flashAndAnswerDecision(1, source: .key, delay: 0)
    #expect(m.activeOptionFlash == nil && b.decisions.isEmpty && m.decision != nil)

    // Valid keyboard press completes immediately when delay == 0
    b.t = 301.0
    m.flashAndAnswerDecision(1, source: .key, delay: 0)
    #expect(b.decisions.count == 1 && b.decisions[0].1 == 1 && b.decisions[0].2 == "One")

    // Confirm flash refuses injected input without flashing
    m.requestConfirm(id: "c2", summary: "Delete file?", countdown: 30)
    b.t = 305.0
    b.injected = "the event was posted by Colleo"
    m.flashAndAnswerConfirm(true, source: .key, delay: 0)
    #expect(!m.confirmFlash && b.confirms.isEmpty && m.confirm != nil)

    // Cancel always succeeds
    m.flashAndAnswerConfirm(false, source: .key, delay: 0)
    #expect(b.confirms.count == 1 && b.confirms[0].1 == false)
}

@Test func clarifyPromptLifecycleAndCancellation() {
    final class Box: @unchecked Sendable {
        var replies: [(String, String?)] = []
    }
    let m = BuddyModel()
    let b = Box()
    m.onClarify = { id, text in b.replies.append((id, text)) }

    // Answering trims text and moves state back to .working
    m.requestClarify(id: "q1", prompt: "What subject?", countdown: 120)
    #expect(m.clarify?.prompt == "What subject?" && m.state == .waiting)
    m.answerClarify("  Q4 roadmap  ", source: .key)
    #expect(m.clarify == nil && m.state == .working)
    #expect(b.replies.count == 1 && b.replies[0].0 == "q1" && b.replies[0].1 == "Q4 roadmap")

    // Leaving .waiting cancels a pending clarify so the brain never blocks
    m.requestClarify(id: "q2", prompt: "Which folder?", countdown: 120)
    m.set(state: .idle)
    #expect(m.clarify == nil)
    #expect(b.replies.count == 2 && b.replies[1].0 == "q2" && b.replies[1].1 == nil)
}
