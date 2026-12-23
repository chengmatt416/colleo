import Testing
@testable import ColleoCore

struct ModelFamilyTests {
    let list = [("n-low", "Gemini Neon (Low)"), ("n-med", "Gemini Neon (Medium)"), ("h-low", "Gemini Helium (Low)"), ("n-high", "Gemini Neon (High)"),
                ("opus", "Opus 5.6"), ("beta", "Something (Beta)")]

    @Test func levelsOfOneModelBecomeOneLine() {
        let f = ModelFamily.group(list.map { (id: $0.0, title: $0.1) }, sees: ["opus": true])
        #expect(f.map(\.title) == ["Gemini Neon", "Gemini Helium", "Opus 5.6", "Something (Beta)"])
        #expect(f[0].variants.map(\.level) == ["Low", "Medium", "High"])
        #expect(f[2].sees == true && f[0].sees == nil)
    }

    @Test func searchFindsEveryWord() {
        let f = ModelFamily.group(list.map { (id: $0.0, title: $0.1) })
        #expect(f.filter { $0.matches("neon HIGH") }.map(\.title) == ["Gemini Neon"])
        #expect(f.filter { $0.matches("opus neon") }.isEmpty)
    }

    @Test func aNewModelKeepsTheThinkingLevel() {
        let f = ModelFamily.group(list.map { (id: $0.0, title: $0.1) })
        #expect(f[0].start(from: "High").id == "n-high" && f[0].start(from: nil).id == "n-med" && f[1].start(from: "High").id == "h-low")
    }
}

struct ChoreModelTests {
    @Test func eachHelperUsesTheModelTheUserChose() {
        let all = ChoreOrder.available(provider: "OpenRouter", model: "m", claude: true, chatGPT: false, agy: true,
                                       models: [ChoreOrder.agy: "gemini-4-neon-low"], keySaved: { _ in false })
        #expect(all.first { $0.id == ChoreOrder.agy }?.spec == "agent:agy:gemini-4-neon-low")
        #expect(all.first { $0.id == ChoreOrder.claude }?.spec == "agent:claude:haiku")
        let env = ChoreOrder.environment(all, payAllowed: false)
        #expect(env["COLLEO_CLAUDE_CHORES"] == "1" && env["COLLEO_RISKY_CLAUDE"] == nil)
    }

    @Test func riskyKeepsTheChosenModel() {
        let all = ChoreOrder.available(provider: "OpenRouter", model: "m", claude: true, chatGPT: false, agy: true, risky: [ChoreOrder.agy, ChoreOrder.claude],
                                       models: [ChoreOrder.claude: "sonnet"], keySaved: { _ in false })
        #expect(all.first { $0.id == ChoreOrder.agy }?.spec == "antigravity:gemini-helium-low")
        #expect(all.first { $0.id == ChoreOrder.claude }?.spec == "claude-plan:sonnet")
        #expect(ChoreOrder.environment(all, payAllowed: false)[AntigravityPlan.plannerEnv] == "1")
    }
}
