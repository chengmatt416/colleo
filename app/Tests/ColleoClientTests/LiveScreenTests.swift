import AppKit
import Foundation
import ScreenCaptureKit
import Testing

@testable import ColleoClient
@testable import ColleoCore

/// The real screen and real events, against FixtureApp in a corner. In
/// Background mode, so the user's pointer and keyboard are not touched.
/// Needs Screen Recording and Accessibility for the terminal. Opt in:
///
///   COLLEO_LIVE_SCREEN=1 app/scripts/test.sh --filter LiveScreenTests
@Suite(.serialized) struct LiveScreenTests {
    static var on: Bool {
        ProcessInfo.processInfo.environment["COLLEO_LIVE_SCREEN"] == "1" && CGPreflightScreenCaptureAccess() && AXIsProcessTrusted()
    }

    final class Fixture: @unchecked Sendable {
        let p = Process()
        private let lock = NSLock()
        private var text = ""
        var lines: [String] { lock.withLock { text.split(separator: "\n").map(String.init) } }

        init(_ scenario: String) throws {
            let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let bin = [".build/debug/FixtureApp", ".build/out/Products/Debug/FixtureApp"].map { dir.appendingPathComponent($0) }
                .first { FileManager.default.isExecutableFile(atPath: $0.path) }
            p.executableURL = try #require(bin)
            p.environment = ProcessInfo.processInfo.environment.merging(["FIXTURE_SCENARIO": scenario]) { $1 }
            let pipe = Pipe()
            p.standardError = pipe
            pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                let s = String(decoding: h.availableData, as: UTF8.self)
                guard let self else { return }
                self.lock.withLock { self.text += s }
            }
            try p.run()
        }
        deinit { p.terminate() }

        /// The window's content in global points (top-left origin).
        func content() async throws -> CGRect {
            for _ in 0..<60 {
                if let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]],
                   let w = info.first(where: { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == p.processIdentifier }),
                   let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b), r.width == 520 {
                    return CGRect(x: r.minX, y: r.maxY - 260, width: 520, height: 260)
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw CancellationError()
        }
    }

    func setUp(_ f: Fixture) async throws -> (Executor, Mapping, CGRect) {
        let r = try await f.content()
        try await Task.sleep(for: .milliseconds(500))
        let d = Displays.geometry(for: CGMainDisplayID())
        let ex = Executor(mode: .background)
        ex.resolveOpen = { _ in .app(path: "/tmp/FixtureApp.app") }
        ex.performOpen = { _, _ in nil }
        ex.runningPID = { _ in f.p.processIdentifier }
        _ = ex.execute(.open(target: "FixtureApp"), mapping: nil)
        // Never act on anything but the fixture.
        for (dx, dy) in [(10.0, 10.0), (510, 10), (10, 250), (510, 250), (260, 130)] {
            try #require(ex.targetPID(at: CGPoint(x: r.minX + dx, y: r.minY + dy)) == f.p.processIdentifier)
        }
        return (ex, Mapping(shotW: Int(d.widthPt), shotH: Int(d.heightPt), display: d), r.offsetBy(dx: -d.x, dy: -d.y))
    }

    @Test(.enabled(if: on), arguments: ["game", "web"]) func aRunnerGameIsPlayedWithoutAModel(_ kind: String) async throws {
        let f = try Fixture(kind)
        let (ex, map, r) = try await setUp(f)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let display = try #require(content.displays.first { $0.displayID == CGMainDisplayID() })
        let x = Int(r.minX), y = Int(r.minY)
        let line = "react 20s when arrives 150ms \(x + 92) \(y + 168) 400 28 from right press up every 250"
        let parsed = CommandParser.parse(line)
        guard case .react(let spec)? = parsed?.command else { Issue.record("\(line)"); return }
        let clock = SessionClock()
        let run = ReflexRunner(spec: spec, mapping: map, display: map.display, clock: clock,
                               act: { ex.execute($0, mapping: map).error }, cancelled: { false }, front: { nil })
        let out = await Task.detached { run.run(filter: SCContentFilter(display: display, excludingWindows: [])) }.value
        let game = f.lines.filter { $0.contains("game") }
        print("LIVE", kind, "game:", out.observed["react"] ?? "\(out)", "| last:", game.last ?? "-", "| over:", game.contains { $0.contains("over") })
        #expect(out.ok && !game.contains { $0.contains("over") } && game.filter { $0.contains("passed") }.count >= 8)
    }

    /// Not "web": WebKit drops pointer events in an inactive window, so a web
    /// canvas needs mouse takeover (checked 2026-12-22, macOS 27.2).
    @Test(.enabled(if: on), arguments: ["canvas"]) func aCurvedStrokeArrivesWhole(_ kind: String) async throws {
        let f = try Fixture(kind)
        let (ex, map, r) = try await setUp(f)
        let x = Int(r.minX), y = Int(r.minY)
        let line = "drag \(x + 60) \(y + 200) \(x + 160) \(y + 40) \(x + 300) \(y + 210) \(x + 440) \(y + 60) smooth pressure=10-100-20"
        guard let cmd = CommandParser.parse(line)?.command else { Issue.record("\(line)"); return }
        let before = NSEvent.mouseLocation
        let out = await Task.detached { ex.execute(cmd, mapping: map) }.value
        try await Task.sleep(for: .milliseconds(400))
        let pen = f.lines.compactMap { l -> [String]? in
            guard let i = l.range(of: "pen ") else { return nil }
            return l[i.upperBound...].split(separator: " ").map(String.init)
        }
        let pts = pen.compactMap { p in Double(p[1]).flatMap { a in Double(p[2]).map { CGPoint(x: a, y: $0) } } }
        let force = pen.compactMap { Double($0[3]) }, times = pen.compactMap { Double($0[5]) }
        let gap = zip(times.dropFirst(), times).map { $0 - $1 }.max() ?? 0
        print("LIVE", kind, "stroke:", out.via, out.error ?? "", pen.count, "events, pressure", force.min() ?? 0, force.max() ?? 0,
              "tablet", pen.filter { $0[4] == "true" }.count, "longest gap", Int(gap * 1000), "ms, moved pointer", NSEvent.mouseLocation != before)
        #expect(out.ok && pen.first?[0] == "down" && pen.last?[0] == "up" && pen.count > 40)
        // It passes every point asked for, and bends instead of cutting across.
        for q in [CGPoint(x: 60, y: 200), CGPoint(x: 160, y: 40), CGPoint(x: 300, y: 210), CGPoint(x: 440, y: 60)] {
            #expect(pts.contains { hypot($0.x - q.x, $0.y - q.y) < 6 }, "\(q)")
        }
        #expect((force.max() ?? 0) > 0.8 && (force.first ?? 1) < 0.4)
    }

    @MainActor @Test(.enabled(if: on)) func thePreviewShowsTheRealWindow() async throws {
        let f = try Fixture("behind")
        _ = try await f.content()
        let feed = PiPFeed()
        let t = Date()
        feed.show(pid: f.p.processIdentifier)
        while !feed.hasPicture, Date().timeIntervalSince(t) < 5 { try await Task.sleep(for: .milliseconds(20)) }
        let surface = try #require(feed.layer.contents as? IOSurface)
        print("LIVE preview: first picture after", Int(Date().timeIntervalSince(t) * 1000), "ms,", surface.width, "x", surface.height)
        #expect(feed.window?.width == 520 && surface.width > 500)
        feed.large = true
        try await Task.sleep(for: .milliseconds(800))
        let big = try #require(feed.layer.contents as? IOSurface)
        print("LIVE preview large:", big.width, "x", big.height)
        #expect(big.width > surface.width)
        feed.stop()
        #expect(feed.layer.contents == nil)
    }
}
