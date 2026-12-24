import AppKit
import CoreVideo
import Foundation
import ScreenCaptureKit
import Testing
@testable import ColleoClient
@testable import ColleoCore

@Suite(.serialized) struct PhoneFilmTests {
    static func paper(_ w: Int, _ h: Int, step: Int) -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        CVPixelBufferLockBaseAddress(pb!, [])
        let g = CGContext(data: CVPixelBufferGetBaseAddress(pb!), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb!),
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        g.setFillColor(.white); g.fill(CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
        for y in 0..<(h / 34) {
            NSAttributedString(string: "Line \(y + step): the quick brown fox jumps over 0123456789 lazy dogs, again and again and again.",
                               attributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black]).draw(at: CGPoint(x: 40, y: h - 34 * (y + 1)))
        }
        NSGraphicsContext.restoreGraphicsState()
        CVPixelBufferUnlockBaseAddress(pb!, [])
        return pb!
    }

    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var packets: [Data] = []
        func add(_ d: Data) { lock.withLock { packets.append(d) } }
        var all: [Data] { lock.withLock { packets } }
    }

    static func head(_ d: Data) -> [String: Any] {
        let n = Int(d[0]) << 8 | Int(d[1])
        return (try? JSONSerialization.jsonObject(with: d.dropFirst(2).prefix(n)) as? [String: Any]) ?? [:]
    }

    static func capturer(_ verdict: SecureFieldMask.Verdict = .mask([])) -> ScreenCapturer {
        let c = ScreenCapturer(options: CaptureOptions(), clock: SessionClock()) { _ in }
        c.snapshotFilter = SCContentFilter()
        c.secureFields = { _ in verdict }
        return c
    }

    @Test func theFilmStartsWithAWholePictureAndGoesOnWithSmallOnes() async throws {
        let box = Box(), source = Self.capturer()
        let film = try #require(PhoneFilm(capturer: source, fps: 60, out: { box.add($0) }, failed: {}))
        #expect(film.startEncoder(2560, 1600))
        let papers = (0..<20).map { Self.paper(2560, 1600, step: $0) }
        // A busy machine drops pictures on purpose: go on until enough arrived, not for a fixed time.
        let end = ContinuousClock.now + .seconds(30)
        for i in 0... where i < papers.count || (box.all.count < 12 && ContinuousClock.now < end) {
            film.give(papers[i % papers.count])
            try await Task.sleep(nanoseconds: 33_000_000)
            for d in box.all { film.seen(Self.head(d)["n"] as? Int, key: false) }
            if i >= papers.count - 1, box.all.count >= 12 || ContinuousClock.now >= end { break }
        }
        try await Task.sleep(nanoseconds: 900_000_000)
        let heads = box.all.map(Self.head)
        #expect(heads.count >= 12)
        #expect(heads.map { $0["n"] as? Int } == Array(1...max(1, heads.count)))
        #expect(heads.first?["key"] as? Bool == true)
        #expect((heads.first?["codec"] as? String)?.hasPrefix("avc1.64") == true)
        #expect(heads.first?["w"] as? Int == 2560)
        #expect(heads.dropFirst().allSatisfy { $0["key"] as? Bool == false })
        film.seen(nil, key: true)
        let whole = { box.all.dropFirst(heads.count).contains { Self.head($0)["key"] as? Bool == true } }
        let until = ContinuousClock.now + .seconds(20)  // a slow machine takes its time for a whole picture
        while !whole(), ContinuousClock.now < until { try await Task.sleep(nanoseconds: 50_000_000) }
        #expect(whole())
        film.stop()
        if let to = ProcessInfo.processInfo.environment["COLLEO_FILM_OUT"] {
            var d = Data()
            for p in box.all { var n = UInt32(p.count).bigEndian; d.append(Data(bytes: &n, count: 4)); d.append(p) }
            try d.write(to: URL(fileURLWithPath: to + ".film"))
            let last = CIContext().pngRepresentation(of: CIImage(cvPixelBuffer: papers.last!), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            try last?.write(to: URL(fileURLWithPath: to + ".png"))
        }
    }

    @Test func nothingLeavesWhilePasswordsCannotBeFound() async throws {
        let box = Box(), source = Self.capturer(.hold(.noAccess))
        let film = try #require(PhoneFilm(capturer: source, fps: 60, out: { box.add($0) }, failed: {}))
        #expect(film.startEncoder(640, 400))
        film.give(Self.paper(640, 400, step: 0))
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(box.all.isEmpty)
        film.stop()
    }

    @Test func privateModeHasNoFilm() {
        var o = CaptureOptions()
        o.mode = .app
        o.targetApp = "TextEdit"
        let c = ScreenCapturer(options: o, clock: SessionClock()) { _ in }
        c.snapshotFilter = SCContentFilter()
        #expect(PhoneFilm(capturer: c, fps: 30, out: { _ in }, failed: {}) == nil)
    }

    @Test func aLargeScreenIsMadeToFit() {
        let d = DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1440, heightPt: 900, scale: 2)
        #expect(PhoneFilm.size(d) == (2560, 1600))
        #expect(PhoneFilm.size(DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 1365, heightPt: 767, scale: 1)) == (1364, 766))
    }

    /// By hand, with COLLEO_FILM_LIVE=1: how quick the real screen is. Prints numbers, keeps no picture.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["COLLEO_FILM_LIVE"] == "1" && ScreenCapturer.hasPermission))
    func theRealScreenIsQuick() async throws {
        let source = ScreenCapturer(options: CaptureOptions(), clock: SessionClock()) { _ in }
        try await source.start()
        try await Task.sleep(nanoseconds: 500_000_000)
        let box = Box(), film = try #require(PhoneFilm(capturer: source, fps: 60, out: { box.add($0) }, failed: { print("FILM failed") }))
        film.timed = { ms in print("FILM ms", ms) }
        let began = Date()
        film.start()
        for _ in 0..<200 {
            try await Task.sleep(nanoseconds: 15_000_000)
            if let d = box.all.last { film.seen(Self.head(d)["n"] as? Int, key: false) }
        }
        let sizes = box.all.map(\.count)
        print("FILM pictures", sizes.count, "bytes", sizes.reduce(0, +), "first", sizes.first ?? 0, "seconds", Date().timeIntervalSince(began))
        film.stop(); source.stop()
        #expect(!sizes.isEmpty)
    }
}
