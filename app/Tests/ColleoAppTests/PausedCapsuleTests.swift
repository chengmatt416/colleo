import ColleoCore
import Testing
@testable import ColleoApp
@testable import ColleoClient

/// While computer use is paused only the orb stays on the screen.
@MainActor @Test func theCapsuleIsAwayWhilePausedAndAClickBringsItBack() {
    let s = onboardingState()
    s.answer = nil
    s.answerIsProblem = false
    let m = s.overlay.model
    m.set(state: .working, text: "Typing")
    s.orbDialogueOpen = true
    #expect(s.dialogueWanted)
    m.set(state: .paused, text: "Paused")
    s.runChanged(RunState(paused: true, reason: "input"))
    #expect(!s.dialogueWanted)
    s.orbDialogueOpen.toggle()  // a click on the orb: Stop and Resume
    #expect(s.dialogueWanted)
    s.orbDialogueOpen.toggle()
    #expect(!s.dialogueWanted)
    m.set(state: .working, text: "Typing")
    s.runChanged(RunState())
    #expect(s.dialogueWanted)
    m.showError("Something went wrong")  // never hidden, not even in a pause
    s.runChanged(RunState(paused: true))
    #expect(s.dialogueWanted)
}

/// A yes or no is asked in the bar at the top, not under the orb as well.
@MainActor @Test func aQuestionIsShownOnce() {
    let s = onboardingState()
    s.answer = nil
    s.answerIsProblem = false
    s.overlay.model.set(state: .waiting, text: "Waiting for you")
    s.overlay.model.requestConfirm(id: "c", summary: "Click 'Submit order'", countdown: 30)
    #expect(s.overlay.model.confirm != nil && !s.dialogueWanted)
}
