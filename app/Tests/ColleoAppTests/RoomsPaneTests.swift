import Foundation
import Testing
@testable import ColleoApp

private let state = #"{"why_not": "", "ready": true, "size_mb": 0, "settings": {"level": "closed", "size": "small", "off": false, "idle_minutes": 10, "delete_after_days": 0}, "cores": 8, "memory_mb": 4096, "sizes": {"small": [2, 2048, 10], "medium": [4, 8192, 30]}, "rooms": [{"id": "r1", "name": "try", "owner": "ada", "level": "local", "image": "debian", "cpus": 2, "memory_mb": 2048, "disk_gb": 10, "archived": 0, "used": 1.5, "disk_used": 1048576, "allowed": [], "on": true}], "said": ""}"#

/// A model whose tool is a small shell script instead of the brain.
@MainActor private func model(_ script: String) -> RoomsModel {
    let m = RoomsModel()
    m.tool = { ("/bin/sh", ["-c", script, "sh"] + $0) }
    return m
}

@MainActor private func settled(_ m: RoomsModel, _ done: @MainActor () -> Bool) async {
    for _ in 0..<400 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
    #expect(done())
}

@MainActor @Test func roomsAreReadAndOnlySizesThatFitAreOffered() async {
    let m = model("echo '\(state)'")
    m.refresh()
    await settled(m) { m.status != nil && m.idle }
    #expect(m.status?.rooms.first?.level == "local" && m.status?.rooms.first?.on == true)
    #expect(m.sizes == ["small"])
}

@MainActor @Test func aWishIsOneStepForTheBrain() async {
    let log = NSTemporaryDirectory() + UUID().uuidString
    let m = model("echo \"$*\" >> \(log); echo '\(state)'")
    m.create(name: "a", image: "debian", level: "open", size: "small")
    await settled(m) { m.status != nil && m.idle }
    #expect((try? String(contentsOfFile: log, encoding: .utf8)) == "rooms do {\"do\":\"create\",\"image\":\"debian\",\"kind\":\"sandbox\",\"level\":\"open\",\"name\":\"a\",\"size\":\"small\"}\n")
}

@MainActor @Test func aFailedRoomsInstallSaysWhy() async {
    let m = model("echo 'progress 0.40'; echo 'error No space left'; exit 1")
    m.install()
    #expect(m.work == .installing(0))
    await settled(m) { m.idle }
    #expect(m.problem == "No space left" && m.status == nil)
}
