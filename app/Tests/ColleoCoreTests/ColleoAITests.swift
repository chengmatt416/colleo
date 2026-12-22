import Foundation
import Testing
@testable import ColleoCore

struct ColleoAITests {
    @Test func warnsOnceWhenLowAndOnceWhenEmpty() {
        #expect(!ColleoAI.warn(before: nil, now: 5))
        #expect(!ColleoAI.warn(before: 60, now: 21))
        #expect(ColleoAI.warn(before: 21, now: 20))
        #expect(!ColleoAI.warn(before: 20, now: 3))
        #expect(ColleoAI.warn(before: 3, now: 0))
        #expect(!ColleoAI.warn(before: 0, now: 100))
    }

    @Test func saysWhatIsLeft() {
        #expect(ColleoAI.summary(left: 64, next: 10) { _ in "30 Dec" } == "64% of this week's AI is left. More comes on 30 Dec.")
        #expect(ColleoAI.summary(left: 0, next: 0) { _ in "" } == "This week's AI is used up. More comes with your next payment.")
    }

    @Test func aPlanThatEndedNeverSpendsTheUsersOwnKey() {
        #expect(BrainLaunch.provider(named: ColleoAI.providerName).vendor == "colleo")
        #expect(ModelChoice.needsRealModel(provider: ColleoAI.providerName) { _ in true })
        let offer = ModelChoice.offer(provider: ColleoAI.providerName, chatgpt: .unchecked) { _ in false }
        #expect(offer?.note == "Your account has no included AI now. Pick another model in Settings > Models.")
    }

    @Test func isOfferedOnlyToAccountsThatHaveIt() {
        #expect(!BrainLaunch.providers.contains { $0.name == ColleoAI.providerName })
        #expect(BrainLaunch.everyProvider.contains { $0.vendor == "colleo" && $0.keyAccount == nil })
        #expect(Disclosure.company(vendor: "colleo") == "Colleo and OpenRouter")
    }
}
