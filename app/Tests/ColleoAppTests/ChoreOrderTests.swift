import ColleoCore
import Foundation
import Testing
@testable import ColleoApp

@Suite(.serialized) @MainActor struct ChoreOrderTests {
    private func state(_ body: (AppState) -> Void) {
        let suite = "ai.colleo.app.chore-order-tests"
        let store = UserDefaults(suiteName: suite)!
        store.removePersistentDomain(forName: suite)
        defer { store.removePersistentDomain(forName: suite); ChoreOrder.environment = [:] }
        let s = AppState(store: store)
        s.applyBrainSettings = {}
        s.keyIsSaved = { $0 == "OPENROUTER_API_KEY" }
        s.provider = "OpenAI"
        s.model = "gpt-6-luna"
        body(s)
        #expect(AppState(store: store).choreOrder == s.choreOrder)
    }

    @Test func onlyTheMainModelUntilTheUserAddsOne() {
        state { s in
            #expect(s.choreList.map(\.id) == [ChoreOrder.main])
            s.updateChoreEnvironment()
            #expect(ChoreOrder.environment.isEmpty)
        }
    }

    @Test func theUsersOrderReachesTheBrain() {
        state { s in
            s.agentAccounts = [.antigravity: .signedIn]
            s.setChoreOrder([ChoreOrder.main, ChoreOrder.agy, "OpenRouter"])
            s.moveChore(ChoreOrder.agy, by: -1)
            let env = BrainLaunch.childEnvironment(base: [:], keys: [:])
            #expect(env["COLLEO_CHORE_ORDER"] == "agent:agy,openai:gpt-6-luna,openrouter:anthropic/claude-haiku-5.5")
            #expect(env["COLLEO_PAID_FALLBACK"] == "ask")
            #expect(env["COLLEO_CLAUDE_CHORES"] == nil)
            #expect(s.keyAccountsForBrain.contains("OPENROUTER_API_KEY"))
            #expect(s.recipients(includeLive: false).contains("Google"))  // the disclosure names it first
        }
    }

    @Test func claudeNeedsItsRiskySwitch() {
        state { s in
            #expect(!s.choreEntries.contains { $0.id == ChoreOrder.claude })
            s.setChoreOrder([ChoreOrder.claude, ChoreOrder.main])
            #expect(s.choreList.map(\.id) == [ChoreOrder.main])
            s.setClaudeChores(true)
            #expect(ChoreOrder.environment["COLLEO_CLAUDE_CHORES"] == "1")
            #expect(s.recipients(includeLive: false).contains("Anthropic"))
            s.setClaudeChores(false)
            #expect(ChoreOrder.environment.isEmpty)
        }
    }
}
