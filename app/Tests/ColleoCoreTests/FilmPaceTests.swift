import Testing
@testable import ColleoCore

@Suite struct FilmPaceTests {
    /// Pictures of `bytes` over a line of `bits` per second with `delay` one way and back.
    static func run(_ seconds: Double, bits: Double, delay: Double, fps: Double = 30, pace: inout FilmPace) -> (shown: Int, worst: Double) {
        var free = 0.0, coming: [(n: Int, at: Double, left: Double)] = [], n = 0, shown = 0, worst = 0.0, t = 0.0
        while t < seconds {
            t += 1 / 240
            while let c = coming.first, c.at <= t {
                coming.removeFirst()
                shown += 1
                if t > seconds / 2 { worst = max(worst, t - c.left) }
                _ = pace.shown(c.n, at: t)
            }
            guard Int(t * 240) % Int(240 / fps) == 0, pace.ready(at: t) else { continue }
            n += 1
            let bytes = Int(Double(pace.rate) / fps / 8)
            free = max(free, t) + Double(bytes * 8) / bits
            pace.left(n, bytes: bytes, at: t)
            coming.append((n, free + delay, t))
        }
        return (shown, worst)
    }

    @Test func aFastLineGetsMoreAndMore() {
        var p = FilmPace()
        let r = Self.run(10, bits: 60_000_000, delay: 0.03, pace: &p)
        #expect(p.rate > 9_000_000)
        #expect(r.shown > 280)
        #expect(r.worst < 0.1)
    }

    @Test func aSlowLineStaysQuick() {
        var p = FilmPace()
        let r = Self.run(20, bits: 1_200_000, delay: 0.08, pace: &p)
        #expect(p.rate < 1_600_000)
        #expect(r.worst < 0.5)
        #expect(r.shown > 200)
    }

    @Test func nothingMoreLeavesWhileThePhoneIsSilent() {
        var p = FilmPace()
        p.left(1, bytes: 1000, at: 0)
        #expect(p.ready(at: 0.1))
        #expect(!p.ready(at: 1))
        _ = p.shown(1, at: 1.1)
        #expect(p.ready(at: 1.1))
        #expect(p.waiting == 0)
    }

    @Test func aStillScreenDoesNotRaiseTheRate() {
        var p = FilmPace()
        for i in 1...50 {
            p.left(i, bytes: 20, at: Double(i))
            _ = p.shown(i, at: Double(i) + 0.05)
        }
        #expect(p.rate == 3_000_000)
    }
}
