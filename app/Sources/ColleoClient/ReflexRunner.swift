import AppKit
import CoreMedia
import ColleoCore
import ScreenCaptureKit
import os

/// The newest picture of a small part of the screen, as fast as the display
/// shows it. Pixels stay in this process.
final class RegionWatch: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Shot { let pixels: CVPixelBuffer; let at: Double }
    private let queue = DispatchQueue(label: "colleo.reflex.capture", qos: .userInteractive)
    private let lock = OSAllocatedUnfairLock<Shot?>(uncheckedState: nil)
    private let fresh = DispatchSemaphore(value: 0)
    private let failed = OSAllocatedUnfairLock<String?>(initialState: nil)
    private let clock: SessionClock
    private var stream: SCStream?

    init(clock: SessionClock) { self.clock = clock }

    /// `rect`: the part of the display to watch, in points from its corner.
    func start(filter: SCContentFilter, rect: CGRect, width: Int, height: Int) -> String? {
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = rect
        cfg.width = width
        cfg.height = height
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.colorSpaceName = CGColorSpace.sRGB
        cfg.showsCursor = false
        cfg.queueDepth = 4
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        do { try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue) } catch { return error.localizedDescription }
        let ready = DispatchSemaphore(value: 0)
        s.startCapture { [failed] e in
            if let e { failed.withLock { $0 = e.localizedDescription } }
            ready.signal()
        }
        stream = s
        if ready.wait(timeout: .now() + 3) == .timedOut { return "the screen did not answer" }
        return failure
    }

    var failure: String? { failed.withLock { $0 } }

    /// The newest picture nobody took yet, or nil after `timeout`.
    func next(timeout: Double) -> Shot? {
        _ = fresh.wait(timeout: .now() + timeout)
        return lock.withLockUnchecked { s in defer { s = nil }; return s }
    }

    func stop() {
        stream?.stopCapture { _ in }
        stream = nil
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        failed.withLock { $0 = error.localizedDescription }
        fresh.signal()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid, let pb = sb.imageBuffer else { return }
        let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
        let shown = (info?[.displayTime] as? NSNumber).flatMap { clock.at(hostTicks: $0.uint64Value) } ?? clock.now()
        lock.withLockUnchecked { $0 = Shot(pixels: pb, at: shown) }
        fresh.signal()
    }
}

/// Runs a `react` line on the executor's queue: look, decide, act, until its
/// time is up, a stop rule holds, or the user stops it.
struct ReflexRunner {
    let spec: ReflexSpec
    let mapping: Mapping
    /// The display the filter shows, for the watched rectangle.
    let display: DisplayGeometry
    let clock: SessionClock
    /// Runs one command and says why it could not.
    let act: (Command) -> String?
    let cancelled: () -> Bool
    /// The app in front, when a change must end the run.
    let front: () -> pid_t?

    static func rect(_ b: ReflexSpec.Box, mapping m: Mapping, display d: DisplayGeometry) -> CGRect {
        let sx = m.display.widthPt / Double(m.shotW), sy = m.display.heightPt / Double(m.shotH)
        return CGRect(x: m.display.x - d.x + Double(b.x) * sx, y: m.display.y - d.y + Double(b.y) * sy,
                      width: Double(b.w) * sx, height: Double(b.h) * sy)
    }

    func run(filter: SCContentFilter) -> ExecOutcome {
        let area = spec.area
        let watch = RegionWatch(clock: clock)
        defer { watch.stop() }
        if let why = watch.start(filter: filter, rect: Self.rect(area, mapping: mapping, display: display), width: area.w, height: area.h) {
            return ExecOutcome(ok: false, error: "react could not watch the screen: \(why)", via: "none")
        }
        return play(next: { watch.next(timeout: $0) }, failure: { watch.failure })
    }

    func play(next: (Double) -> RegionWatch.Shot?, failure: () -> String?) -> ExecOutcome {
        let area = spec.area
        var player = ReflexPlayer(spec)
        let start = clock.now(), end = start + Double(spec.seconds)
        let app = front()
        var held: [(key: String, until: Double)] = []
        var counts = [Int](repeating: 0, count: spec.rules.count)
        var delays: [Double] = []
        var frames = 0
        var why = "time is up"
        var error: String?
        defer { for h in held { _ = act(.release(key: h.key)) } }

        loop: while clock.now() < end {
            if cancelled() { error = "stopped"; break }
            if let f = failure() { error = "react lost the screen: \(f)"; break }
            if front() != app { why = "another app came to the front"; break }
            let wait = held.map { $0.until - clock.now() }.min().map { max(0.001, min(0.02, $0)) } ?? 0.02
            let shot = next(wait)
            let due = held.filter { $0.until <= clock.now() }
            held.removeAll { h in due.contains { $0.key == h.key } }
            for h in due { _ = act(.release(key: h.key)) }
            guard let shot else { continue }
            frames += 1
            CVPixelBufferLockBaseAddress(shot.pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(shot.pixels, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(shot.pixels) else { continue }
            let image = ReflexImage(base: UnsafePointer(base.assumingMemoryBound(to: UInt8.self)),
                                    rowBytes: CVPixelBufferGetBytesPerRow(shot.pixels), width: CVPixelBufferGetWidth(shot.pixels),
                                    height: CVPixelBufferGetHeight(shot.pixels), x0: area.x, y0: area.y)
            for (rule, a) in player.step(image, at: shot.at, now: clock.now()) {
                var failed: String?
                switch a {
                case .stop:
                    why = "stop rule \(rule + 1) held"
                    break loop
                case .press(let k): failed = act(.press(keys: [k]))
                case .hold(let k, let ms):
                    if !held.contains(where: { $0.key == k }) { failed = act(.hold(key: k)) }
                    held.removeAll { $0.key == k }
                    if failed == nil { held.append((k, clock.now() + Double(ms) / 1000)) }
                case .click(let x, let y): failed = act(.click(x: x, y: y, button: .left, count: 1))
                }
                if let failed { error = failed; break loop }
                counts[rule] += 1
                delays.append(max(0, clock.now() - shot.at) * 1000)  // a picture can come just before it is shown
            }
        }
        let ran = clock.now() - start
        delays.sort()
        let did = spec.rules.indices.filter { spec.rules[$0].action != .stop }.map { "rule \($0 + 1) acted \(counts[$0])x" }.joined(separator: ", ")
        var seen = "ran \(String(format: "%.1f", ran)) s, ended: \(error ?? why); \(did); \(Int(Double(frames) / max(0.1, ran))) looks/s"
        if !delays.isEmpty { seen += ", \(Int(delays[delays.count / 2])) ms from screen to action" }
        return ExecOutcome(ok: error == nil, error: error, via: "react", postedAt: start, observed: ["react": seen])
    }
}
