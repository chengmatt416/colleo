import ColleoCore
import Foundation
import Testing
@testable import ColleoApp

/// Picking Drive is one choice: no second switch, and it is kept.
@MainActor @Suite struct ModeChoiceTests {
    private func store() -> UserDefaults { UserDefaults(suiteName: "mode-\(UUID().uuidString)")! }

    @Test func pickingDriveIsTheConsent() {
        let d = store(), s = AppState(store: d)
        #expect(s.mode == .background && !s.driveConsent && s.effectiveMode != .drive)
        s.provider = "OpenAI"
        s.chooseMode(.drive)
        #expect(s.driveConsent && s.effectiveMode == .drive)
        let again = AppState(store: d)
        #expect(again.mode == .drive && again.driveConsent && again.effectiveMode == .drive)
    }

    @Test func backgroundIsTheDefaultAndCanBePickedAgain() {
        let s = AppState(store: store())
        s.provider = "OpenAI"
        s.chooseMode(.drive)
        s.chooseMode(.background)
        #expect(s.effectiveMode == .background)
    }

    @Test func consentTakenAwayEndsDrive() {
        let s = AppState(store: store())
        s.provider = "OpenAI"
        s.chooseMode(.drive)
        s.driveConsent = false
        #expect(s.mode == .background && s.effectiveMode == .background)
    }
}
