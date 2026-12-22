import CoreGraphics
import ColleoCore
import Foundation
import Testing
@testable import ColleoApp
@testable import ColleoClient

/// The work plan in the app: the countdown, holding it, the card and the note.
@MainActor
@Suite struct PlanTests {
    func plan(_ state: String, rev: Int = 1, id: String = "p", steps: Int = 3, active: Int? = nil) -> PlanUpdated {
        func status(_ i: Int) -> String {
            guard let active else { return "pending" }
            return i < active ? "done" : i == active ? "active" : "pending"
        }
        return PlanUpdated(planID: id, taskID: "1", rev: rev, state: state, title: "T",
                           steps: (0..<steps).map { PlanStep(id: "s\($0)", title: "Step \($0)", status: status($0)) })
    }

    @Test func aProposalWaitsUnlessTheUserChoseAutoAccept() {
        let s = onboardingState()
        #expect(!s.planAutoAccept)
        s.planChanged(plan("review"))
        #expect(s.planDeadline == nil && s.planCardShown && s.overlay.model.review != nil)
        s.planChanged(plan("running", active: 0))
        #expect(!s.planCardShown && s.overlay.model.review == nil)
    }

    @Test func autoAcceptCountsDownAndAnyTouchHoldsThatPlan() {
        let s = onboardingState()
        s.planAutoAccept = true
        s.planAutoSeconds = 30
        s.planChanged(plan("review"))
        #expect(s.planDeadline.map { $0.timeIntervalSinceNow > 25 } == true)
        s.holdPlan()
        #expect(s.planDeadline == nil)
        s.planChanged(plan("review", rev: 2))  // the changed proposal waits too
        #expect(s.planDeadline == nil)
        s.planChanged(plan("review", id: "q"))
        #expect(s.planDeadline != nil)
        s.dropPlan()
        #expect(s.planDeadline == nil && s.plan == nil)
    }

    @Test func theCountdownStartsThePlan() async {
        let s = onboardingState()
        s.planAutoAccept = true
        s.planAutoSeconds = 1
        s.planChanged(plan("review"))
        let end = Date().addingTimeInterval(30)  // a busy build machine is slow
        while s.planDeadline != nil, Date() < end { try? await Task.sleep(for: .milliseconds(30)) }
        #expect(s.planDeadline == nil && s.overlay.model.review == nil)
    }

    @Test func aQuestionTakesThePlaceOfTheCard() {
        let s = onboardingState()
        s.planChanged(plan("running", active: 1))
        s.planOpen = true
        #expect(s.planCardShown)
        s.overlay.model.requestDecision(id: "d", prompt: "?", options: ["a", "b"], countdown: 30)
        #expect(!s.planCardShown)
    }

    @Test func theNoteFollowsWorkAndNotProposals() {
        #expect(!PlanNoteWindow.shows(plan("review"), on: true))
        #expect(PlanNoteWindow.shows(plan("running", active: 0), on: true))
        #expect(!PlanNoteWindow.shows(plan("running", steps: 2, active: 0), on: true))  // small work
        #expect(!PlanNoteWindow.shows(plan("running", active: 0), on: false))
        #expect(!PlanNoteWindow.shows(plan("stopped"), on: true))  // cancelled in review
        #expect(PlanNoteWindow.shows(plan("done", active: 3), on: true))
    }

    @Test func aLongPlanShowsTheRunningStep() {
        for at in [0, 5, 11, 19] {
            let p = plan("running", steps: 20, active: at)
            let w = PlanNoteView.window(p.steps)
            #expect(w.shown.count == PlanNoteView.rows && w.shown.contains { $0.status == "active" })
            #expect(w.before + w.after + w.shown.count == 20)
        }
    }

    @Test func theDialogueMakesRoomForTheNoteAndGrowsDownward() {
        let area = CGRect(x: 0, y: 0, width: 1400, height: 850)
        let saved = CGRect(x: 1018, y: 660, width: 400, height: 184)
        let note = PlanNoteWindow.place(CGSize(width: 266, height: 300), in: area)
        #expect(note.maxX == area.maxX && note.maxY == area.maxY)
        let beside = AppDelegate.dialogueFrame(saved: saved, size: saved.size, note: note, area: area)
        #expect(!beside.insetBy(dx: 36, dy: 0).intersects(note) && beside.maxY == saved.maxY)
        #expect(AppDelegate.dialogueFrame(saved: saved, size: saved.size, note: nil, area: area) == saved)
        let tall = AppDelegate.dialogueFrame(saved: saved, size: IndependentDialogueHostView.planSize, note: nil, area: area)
        #expect(tall.maxY == saved.maxY && tall.maxX == saved.maxX && tall.minY >= area.minY)
        let low = AppDelegate.dialogueFrame(saved: saved.offsetBy(dx: 0, dy: -600), size: IndependentDialogueHostView.planSize, note: nil, area: area)
        #expect(low.minY >= area.minY && low.maxY <= area.maxY)
    }
}
