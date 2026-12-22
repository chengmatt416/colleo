import Foundation
import Testing
@testable import ColleoCore

/// A picture the tests paint, in screenshot pixels.
private final class Canvas {
    let w: Int, h: Int
    var px: [UInt8]
    init(_ w: Int, _ h: Int) { self.w = w; self.h = h; px = [UInt8](repeating: 255, count: w * h * 4) }
    func fill(_ x: Int, _ y: Int, _ fw: Int, _ fh: Int, _ c: ReflexSpec.RGB) {
        let a = max(0, x), n = min(w, x + fw) - a
        guard n > 0 else { return }
        var color = [UInt8(c.b), UInt8(c.g), UInt8(c.r), 255]
        px.withUnsafeMutableBytes { p in
            for j in stride(from: max(0, y), to: min(h, y + fh), by: 1) {
                memset_pattern4(p.baseAddress! + (j * w + a) * 4, &color, n * 4)
            }
        }
    }
    func see<T>(_ body: (ReflexImage) -> T) -> T {
        px.withUnsafeBufferPointer { body(ReflexImage(base: $0.baseAddress!, rowBytes: w * 4, width: w, height: h, x0: 0, y0: 0)) }
    }
}

@Suite struct ReflexTests {
    static let white = ReflexSpec.RGB(255, 255, 255), dark = ReflexSpec.RGB(83, 83, 83)

    func spec(_ line: String) -> ReflexSpec {
        guard case .react(let s)? = CommandParser.parse(line)?.command else { fatalError("not a react line: \(line)") }
        return s
    }

    struct Samples: Decodable {
        struct Good: Decodable { var line: String; var canonical: String }
        var ok: [Good]
        var bad: [String]
    }

    @Test func theGrammarIsTheBrainsGrammar() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("tests/fixtures/reflex/samples.json")
        let s = try JSONDecoder().decode(Samples.self, from: Data(contentsOf: url))
        #expect(s.ok.count >= 7 && s.bad.count >= 15)
        for g in s.ok { #expect(spec(g.line) == spec(g.canonical), "\(g.line)") }
        for b in s.bad { #expect(CommandParser.parse(b)?.command == nil, "\(b)") }
        #expect(CommandParser.parse("react 5s when object 90 1 40 9 press up", width: 100, height: 100)?.command == nil)
    }

    /// A runner game at a speed that grows: jump over every obstacle.
    /// Actions reach the game 60 ms after the picture, like the real loop.
    @Test(arguments: [360.0, 600, 900]) func itPlaysARunner(speed: Double) {
        var player = ReflexPlayer(spec("react 30s when arrives 170 120 100 380 50 from right press up every 200"))
        var things: [Double] = [600]
        var y = 0.0, vy = 0.0  // height above the ground
        var keys: [Double] = []
        var t = 0.0, passed = 0, crashed = false
        let dt = 1.0 / 60
        var seed = 7.0
        while t < 12, !crashed {
            t += dt
            for i in things.indices { things[i] -= speed * dt }
            if let f = things.first, f < -30 { things.removeFirst(); passed += 1 }
            if (things.last ?? -999) < 600 - speed * 0.95 {
                seed = (seed * 16807).truncatingRemainder(dividingBy: 2_147_483_647)
                things.append(600 + seed / 2_147_483_647 * speed * 0.6)
            }
            if let k = keys.first, k <= t { keys.removeFirst(); if y == 0 { vy = 620 } }
            y = max(0, y + vy * dt)
            vy = y > 0 ? vy - 2400 * dt : 0
            for x in things where x < 115 && x + 18 > 80 && y < 34 { crashed = true }
            let c = Canvas(600, 160)
            c.fill(0, 150, 600, 2, Self.dark)
            c.fill(80, 110 - Int(y), 35, 40, Self.dark)
            for x in things { c.fill(Int(x), 116, 18, 34, Self.dark) }
            let acts = c.see { player.step($0, at: t, now: t + 0.04) }
            if !acts.isEmpty { keys.append(t + 0.06) }
        }
        #expect(!crashed, "crashed at \(t) s after \(passed)")
        #expect(passed >= 6)
    }

    /// A bird through moving gaps: flap whenever it is below the gap's middle.
    @Test func itPlaysABirdThroughGaps() {
        let bird = ReflexSpec.RGB(248, 231, 28), pipe = ReflexSpec.RGB(115, 191, 46), sky = ReflexSpec.RGB(78, 192, 202)
        var player = ReflexPlayer(spec("react 60s when #F8E71C below gap #73BF2E 40 0 320 400 press space every 200"))
        var pipes: [(x: Double, gap: Double)] = [(420, 200)]
        let gaps = [120.0, 260, 180, 300, 140, 220, 100, 280]
        var n = 0, y = 200.0, vy = 0.0, t = 0.0, passed = 0, crashed = false
        var keys: [Double] = []
        let dt = 1.0 / 60
        while t < 20, !crashed {
            t += dt
            for i in pipes.indices { pipes[i].x -= 120 * dt }
            if pipes.last!.x < 210 { n += 1; pipes.append((420, gaps[n % gaps.count])) }
            if pipes[0].x < -52 { pipes.removeFirst(); passed += 1 }
            if let k = keys.first, k <= t { keys.removeFirst(); vy = -270 }
            vy += 900 * dt
            y += vy * dt
            if y < 0 || y > 390 { crashed = true }
            for p in pipes where p.x < 84 && p.x + 52 > 60 && (y - 9 < p.gap - 70 || y + 9 > p.gap + 70) { crashed = true }
            let c = Canvas(360, 400)
            c.fill(0, 0, 360, 400, sky)
            for p in pipes {
                c.fill(Int(p.x), 0, 52, Int(p.gap) - 70, pipe)
                c.fill(Int(p.x), Int(p.gap) + 70, 52, 400, pipe)
            }
            c.fill(60, Int(y) - 9, 24, 18, bird)
            if !c.see({ player.step($0, at: t, now: t + 0.04) }).isEmpty { keys.append(t + 0.06) }
        }
        #expect(!crashed, "crashed at \(t) s, \(passed) pipes")
        #expect(passed >= 7)
    }

    /// Snake on a grid: reach many apples without hitting itself or a wall.
    @Test func itSteersASnake() {
        let green = ReflexSpec.RGB(0, 200, 0), red = ReflexSpec.RGB(230, 0, 0), black = ReflexSpec.RGB(0, 0, 0)
        var player = ReflexPlayer(spec("react 60s when color #00C800 0 0 300 300 steer #00C800 to #E60000 step 20 every 30"))
        let side = 15
        var snake = [(7, 7), (6, 7), (5, 7)]
        var way = (1, 0), next = (1, 0), apple = (11, 3), eaten = 0, crashed = false, seed = 11
        var keys: [(Double, (Int, Int))] = []
        var t = 0.0, tick = 0.0
        while t < 90, eaten < 12, !crashed {
            t += 1.0 / 60
            while let k = keys.first, k.0 <= t {
                keys.removeFirst()
                if (k.1.0, k.1.1) != (-way.0, -way.1) { next = k.1 }
            }
            tick += 1.0 / 60
            if tick >= 0.12 {
                tick = 0
                way = next
                let head = (snake[0].0 + way.0, snake[0].1 + way.1)
                if head.0 < 0 || head.1 < 0 || head.0 >= side || head.1 >= side || snake.dropLast().contains(where: { $0 == head }) {
                    crashed = true
                    break
                }
                snake.insert(head, at: 0)
                if head == apple {
                    eaten += 1
                    repeat {
                        seed = seed * 16807 % 2_147_483_647
                        apple = (seed % side, seed / side % side)
                    } while snake.contains { $0 == apple }
                } else {
                    snake.removeLast()
                }
            }
            let c = Canvas(300, 300)
            c.fill(0, 0, 300, 300, black)
            for s in snake { c.fill(s.0 * 20 + 1, s.1 * 20 + 1, 18, 18, green) }
            c.fill(apple.0 * 20 + 1, apple.1 * 20 + 1, 18, 18, red)
            for a in c.see({ player.step($0, at: t, now: t + 0.03) }) {
                guard case .press(let k) = a.act else { continue }
                keys.append((t + 0.05, ["up": (0, -1), "down": (0, 1), "left": (-1, 0), "right": (1, 0)][k]!))
            }
        }
        #expect(!crashed, "crashed after \(eaten) apples at \(t) s")
        #expect(eaten >= 12)
    }

    @Test func stillStopsOnlyAfterTheWait() {
        var player = ReflexPlayer(spec("react 9s when color #FF0000 0 0 40 40 press up; stop when still 500 0 0 100 100"))
        let c = Canvas(100, 100)
        for i in 0..<20 {  // moving
            c.fill(0, 0, 100, 100, Self.white)
            c.fill(i * 3, 50, 10, 10, Self.dark)
            #expect(c.see { player.step($0, at: Double(i) * 0.05, now: Double(i) * 0.05) }.isEmpty)
        }
        var stopped: Double?
        for i in 20..<40 where stopped == nil {
            if c.see({ player.step($0, at: Double(i) * 0.05, now: Double(i) * 0.05) }).contains(where: { $0.act == .stop }) { stopped = Double(i) * 0.05 }
        }
        #expect(stopped.map { $0 >= 1.44 && $0 <= 1.56 } == true, "\(String(describing: stopped))")
    }

    @Test func clickItAimsAtWhatItSaw() {
        var player = ReflexPlayer(spec("react 9s when object 0 0 200 100 click it every 500"))
        let c = Canvas(200, 100)
        #expect(c.see { player.step($0, at: 0, now: 0) }.isEmpty)
        c.fill(140, 60, 20, 20, Self.dark)
        #expect(c.see { player.step($0, at: 0.1, now: 0.1) }.map(\.act) == [.click(x: 150, y: 70)])
        #expect(c.see { player.step($0, at: 0.2, now: 0.2) }.isEmpty)  // not again within `every`
        #expect(c.see { player.step($0, at: 0.7, now: 0.7) }.count == 1)
    }
}
