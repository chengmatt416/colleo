import ColleoCore
import Foundation
import Testing
@testable import ColleoApp

/// AGY as the main model: only through its own switch, never offered or picked.
@Suite(.serialized) @MainActor struct RiskyAgyTests {
    @Test func theSwitchTurnsItOnAndOffAgain() {
        let suite = "ai.colleo.app.risky-agy-tests"
        let store = UserDefaults(suiteName: suite)!
        store.removePersistentDomain(forName: suite)
        defer { store.removePersistentDomain(forName: suite); AntigravityPlan.planner = false }
        let s = AppState(store: store)
        s.applyBrainSettings = {}
        s.provider = "OpenAI"
        s.setUseAntigravityPlan(true)
        #expect(s.provider == "OpenAI")  // off: no other route turns it on
        #expect(BrainLaunch.childEnvironment(base: [:], keys: [:])[AntigravityPlan.plannerEnv] == nil)

        s.setAgyAsMainModel(true)
        #expect(s.provider == AntigravityPlan.providerName)
        #expect(BrainLaunch.childEnvironment(base: [:], keys: [:])[AntigravityPlan.plannerEnv] == "1")
        #expect(ModelChoice.firstWorking(keySaved: { _ in false }, chatgpt: .missing, antigravity: .signedIn, ollamaModels: []).provider == "Demo")

        s.setAgyAsMainModel(false)
        #expect(s.provider == "OpenAI")
        #expect(!BrainLaunch.providers.contains { $0.name == AntigravityPlan.providerName })
    }
}
