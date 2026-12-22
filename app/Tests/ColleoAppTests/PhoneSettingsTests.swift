import Foundation
import Testing
@testable import ColleoApp
@testable import ColleoClient
@testable import ColleoCore

/// A paired phone sees and changes only what `settingsForPhone` lists.
@MainActor
@Test func aPhoneChangesOnlyListedSettingsToOfferedValues() throws {
    let suite = "ai.colleo.phone-settings-tests"
    let store = try #require(UserDefaults(suiteName: suite))
    store.removePersistentDomain(forName: suite)
    defer { store.removePersistentDomain(forName: suite) }
    let s = AppState(store: store)
    s.keyIsSaved = { _ in false }
    s.mode = .background
    s.confirmRisky = true
    let keys = Set(s.settingsForPhone.compactMap { $0["key"]?.string })
    #expect(keys.isSuperset(of: ["mode", "provider", "speed", "countdown", "showIsland", "voiceOn", "memory"]))
    #expect(keys.isDisjoint(with: ["driveConsent", "confirmRisky", "captureMode", "brainURL"]))

    s.applyFromPhone(SettingsSet(key: "showPlanNote", value: false))
    s.applyFromPhone(SettingsSet(key: "countdown", value: "60"))
    s.applyFromPhone(SettingsSet(key: "mode", value: "guide"))
    #expect(!s.showPlanNote && s.countdown == 60 && s.mode == .guide)

    s.applyFromPhone(SettingsSet(key: "mode", value: "drive"))
    s.applyFromPhone(SettingsSet(key: "driveConsent", value: true))
    s.applyFromPhone(SettingsSet(key: "confirmRisky", value: false))
    s.applyFromPhone(SettingsSet(key: "countdown", value: "5"))
    let before = s.provider
    s.applyFromPhone(SettingsSet(key: "provider", value: before == "Gemini" ? "OpenAI" : "Gemini"))  // no key saved: not offered
    #expect(s.provider == before)
    #expect(s.mode == .guide && !s.driveConsent && s.confirmRisky && s.countdown == 60)
}

/// The brain asks the model on this Mac only when the app offers one.
@Test func theJudgeCapabilityFollowsTheSetting() {
    var cfg = SessionConfig()
    #expect(!ClientSession(config: cfg).capabilities.contains("judge"))
    cfg.judge = { _, _ in "ordinary" }
    #expect(ClientSession(config: cfg).capabilities.contains("judge"))
}
