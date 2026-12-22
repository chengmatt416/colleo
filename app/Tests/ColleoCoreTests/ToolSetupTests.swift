import Foundation
import Testing
@testable import ColleoCore

@Test func anAntigravityPlanIsNotOfferedAsTheMainModel() {
    #expect(!BrainLaunch.providers.contains { $0.vendor == "antigravity" })
    #expect(!LiveProviders.isAntigravity(LiveProviders.forApp("antigravity-live:auto")))
    let first = ModelChoice.firstWorking(keySaved: { _ in false }, chatgpt: .missing, antigravity: .signedIn, ollamaModels: [])
    #expect(first.provider == "Demo")
}

@Test func everyServiceHasAKeyPageAndACheck() {
    for p in BrainLaunch.providers where p.keyAccount != nil {
        #expect(p.keyPage?.scheme == "https" && p.keyPage?.host?.contains(".") == true, "\(p.name)")
        #expect(KeyCheck.request(provider: p.name, key: "k") != nil, "\(p.name)")
        #expect(KeyCheck.vendor(provider: p.name) == p.vendor)
        #expect(Disclosure.company(vendor: p.vendor) != nil, "\(p.name) has no company to name")
    }
}

@Test func setupInstallsOnlyWhatIsMissingAndThenSignsIn() throws {
    for cli in AgentCLI.allCases {
        let s = ToolSetup.script(cli)
        #expect(ToolSetup.installer(cli).hasPrefix("https://") && s.contains(ToolSetup.installer(cli)))
        #expect(try #require(s.range(of: "command -v \(cli.binary)")).lowerBound < s.range(of: "curl")!.lowerBound)
        #expect(s.range(of: "curl")!.lowerBound < s.range(of: ToolSetup.signIn(cli))!.lowerBound)
        let p = Process()  // zsh reads it without running it
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-n", "-c", s]
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
    }
    #expect(ToolSetup.need(.missing) == .install && ToolSetup.need(.signedOut) == .signIn && ToolSetup.need(.signedIn) == .nothing)
}

@Test func modelListsPutTheOnesThatReadTheScreenFirst() {
    let json = """
    {"data":[{"id":"text-one","architecture":{"input_modalities":["text"]}},{"id":"a/seer","architecture":{"input_modalities":["text","image"]}},
    {"id":"m-vision-off","capabilities":{"vision":false}},{"id":"k","supports_image_in":true},{"id":"whisper-large"},{"id":"a/seer"}]}
    """
    let list = ModelList.parse(Data(json.utf8))
    #expect(list.map(\.id) == ["a/seer", "k", "text-one", "m-vision-off"])
    #expect(list[2].sees == false)
    #expect(ModelList.parse(Data("[{\"id\":\"meta/llama-4-x\",\"type\":\"chat\"},{\"id\":\"b\",\"type\":\"embedding\"}]".utf8)).map(\.sees) == [true])
    #expect(ModelList.parse(Data("no".utf8)).isEmpty)
    let r = ModelList.request(provider: "OpenRouter", key: "k", baseURL: nil, allowCleartext: false)
    #expect(r?.url?.absoluteString == "https://openrouter.ai/api/v1/models")
}
