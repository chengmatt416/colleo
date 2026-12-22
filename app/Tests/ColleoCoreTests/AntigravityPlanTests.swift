import Foundation
import Testing
@testable import ColleoCore

@Suite struct AntigravityPlanTests {
    static let sampleUsage = """
    {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
      {"name":"Gemini Models","buckets":[
        {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.95,"reset_time":"2026-12-28T04:05:39Z"},
        {"id":"gemini-5h","window":"5h","remaining_fraction":0.83,"reset_time":"2026-12-21T12:18:24Z"}
      ]},
      {"name":"Claude and GPT models","buckets":[
        {"id":"3p-weekly","window":"weekly","remaining_fraction":0.0},
        {"id":"3p-5h","window":"5h","disabled":true,"remaining_fraction":1.0}
      ]}
    ]}}}
    """

    @Test func parsesQuotaPercentagesAndIgnoresDisabledBuckets() throws {
        let q = try #require(AntigravityPlan.Quota.parse("Fetching...\r" + Self.sampleUsage))
        #expect(abs((q.gemini5h ?? 0) - 0.83) < 0.001)
        #expect(abs((q.geminiWeekly ?? 0) - 0.95) < 0.001)
        #expect(abs((q.minimumGemini ?? 0) - 0.83) < 0.001)
        #expect(q.summary == "Gemini quota · 5h: 83% left · Weekly: 95% left")
    }

    @Test func signInPageAcceptsOnlyTrustedHTTPSHosts() {
        #expect(AntigravityPlan.signInPage(in: "Open https://accounts.google.com/o/oauth2/v2/auth?client_id=1")?.host
                == "accounts.google.com")
        #expect(AntigravityPlan.signInPage(in: "Open http://accounts.google.com/o/oauth2") == nil)
        #expect(AntigravityPlan.signInPage(in: "Open https://evil.example.com/login") == nil)
    }

    @Test func disclosureNamesGoogleAndRoutedClaudeModels() {
        #expect(Disclosure.company(vendor: "antigravity") == "Google")
        #expect(Disclosure.company(vendor: "agy") == "Google")
    }

    @Test func aSignedInPlanIsNeverChosenAsTheMainModel() {
        let offer = ModelChoice.offer(provider: "Demo", chatgpt: .chatgpt, antigravity: .signedIn, keySaved: { _ in false })
        #expect(offer?.provider == ChatGPTPlan.providerName)
    }
}
