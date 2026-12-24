import Foundation
import Testing
@testable import ColleoApp

/// A plugin whose tool is a small shell script instead of the brain.
@MainActor private func plugin(_ script: String) -> BrowserPlugin {
    let p = BrowserPlugin()
    p.tool = { ("/bin/sh", ["-c", script, "sh"] + $0) }
    return p
}

@MainActor private func settled(_ p: BrowserPlugin, _ done: @MainActor () -> Bool) async {
    for _ in 0..<400 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
    #expect(done())
}

private let ready = #"{"supported": true, "ready": true, "ardia": true, "update": false, "use": "own", "window": false, "size_mb": 224}"#

@MainActor @Test func installFollowsTheToolAndReadsTheNewState() async {
    let p = plugin("if [ \"$2\" = install ]; then echo 'progress 0.40'; echo ready; else echo '\(ready)'; fi")
    p.install()
    #expect(p.work == .installing(0))
    await settled(p) { p.status?.ready == true && p.idle }
    #expect(p.use == .own && p.problem == nil)
}

@MainActor @Test func aFailedInstallSaysWhyAndChangesNothing() async {
    let p = plugin("echo 'error No space left'; exit 1")
    p.install()
    await settled(p) { p.idle }
    #expect(p.problem == "No space left" && p.status == nil)
}

@MainActor @Test func choosingArdiaFetchesOnlyTheControlProgram() async {
    let log = NSTemporaryDirectory() + UUID().uuidString
    let p = plugin("echo \"$*\" >> \(log); echo '\(ready.replacingOccurrences(of: "\"own\"", with: "\"ardia\""))'")
    p.choose(.ardia)
    await settled(p) { p.use == .ardia && p.idle && (try? String(contentsOfFile: log, encoding: .utf8))?.contains("use ardia") == true }
    #expect((try? String(contentsOfFile: log, encoding: .utf8)) == "browser install ardia\nbrowser use ardia\n")
}

@MainActor @Test func theTransferSendsOnlyWhatWasPicked() async {
    let p = plugin("""
        case "$2" in
        sources) echo '{"sources": [{"id": "chrome/Default", "name": "Google Chrome"}]}';;
        sites) echo '{"sites": [{"site": "a.example"}, {"site": "b.example"}]}';;
        copy) printf '{"copied": '; cat; echo '}';;
        esac
        """)
    p.startTransfer()
    await settled(p) { p.sources?.count == 1 && p.idle }
    p.look(in: p.sources![0])
    await settled(p) { p.sites.count == 2 && p.idle }
    #expect(p.picked.isEmpty)  // nothing is chosen in advance
    p.copy()
    #expect(p.idle)  // and nothing chosen copies nothing
    p.picked = ["b.example"]
    p.copy()
    await settled(p) { p.copied != nil && p.idle }
    #expect(p.copied == ["b.example"])
    p.endTransfer()
    #expect(p.sources == nil && p.sites.isEmpty)
}

@MainActor @Test func theOtherEngineIsChosenAndChromiumIsFetchedFirst() async {
    let log = NSTemporaryDirectory() + UUID().uuidString
    let state = ready.replacingOccurrences(of: "\"window\"", with: "\"webkit\": true, \"chromium\": false, \"core\": \"webkit\", \"window\"")
    let p = plugin("echo \"$*\" >> \(log); echo '\(state)'")
    p.choose(.webkit)
    #expect(p.work == .changing)
    await settled(p) { p.core == .webkit && p.idle }
    p.take(state)
    p.choose(.chromium)
    #expect(p.work == .installing(0))  // it is not there yet
    await settled(p) { p.idle }
    #expect((try? String(contentsOfFile: log, encoding: .utf8))?.hasPrefix("browser core webkit\nbrowser install\n") == true)
}
