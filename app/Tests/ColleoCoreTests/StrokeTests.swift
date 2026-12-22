import Foundation
import Testing
@testable import ColleoCore

@Suite struct StrokeTests {
    struct Case: Decodable {
        var line: String
        var count: Int
        var samples: [[Double?]]
    }

    func parse(_ line: String) -> Command? { CommandParser.parse(line, width: 400, height: 400)?.command }

    /// tests/test_strokes.py writes this file from the Python geometry.
    @Test func theGeometryIsTheBrainsGeometry() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("tests/fixtures/strokes/samples.json")
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
        #expect(cases.count >= 10)
        for c in cases {
            let spec: StrokeSpec
            switch parse(c.line) {
            case .stroke(let s)?: spec = s
            case .drag(let x1, let y1, let x2, let y2)?: spec = StrokeSpec(points: [.init(x1, y1), .init(x2, y2)])
            default: Issue.record("not a stroke: \(c.line)"); continue
            }
            let path = spec.samples(spec.points.map { (Double($0.x), Double($0.y)) })
            #expect(path.count == c.count, "\(c.line)")
            let step = max(1, path.count / 12)
            let kept = stride(from: 0, to: path.count, by: step).map { path[$0] } + [path[path.count - 1]]
            #expect(kept.count == c.samples.count)
            for (got, want) in zip(kept, c.samples) {
                #expect(abs(got.x - want[0]!) < 0.01 && abs(got.y - want[1]!) < 0.01, "\(c.line)")
                #expect((got.pressure == nil) == (want[2] == nil))
                if let p = got.pressure, let w = want[2] { #expect(abs(p - w) < 0.001) }
            }
        }
    }

    @Test func badStrokesAreRefused() {
        for line in ["drag 1 2 3 4 5", "drag 1 2 3 4 sideways", "drag 5 5 5 5 smooth", "drag 1 2 3 4 pressure=101",
                     "drag 1 2 3 4 pressure=5--6", "drag 1 2 3 4 speed=99999", "drag 1 2 900 4 7 8"] {
            #expect(parse(line) == nil, "\(line)")
        }
        #expect(parse("drag 1 2 3 4") == .drag(x1: 1, y1: 2, x2: 3, y2: 4))
    }

    @Test func aStrokePressesOnceAndEndsWhereItShould() throws {
        var held = HeldState()
        let m = Mapping(shotW: 400, shotH: 400, display: DisplayGeometry(id: 1, x: 0, y: 0, widthPt: 400, heightPt: 400, scale: 1))
        let evs = try EventPlanner.plan(parse("drag 10 100 80 20 150 100 pressure=10-90 pause=120")!, mapping: m, held: &held)
        #expect(evs.filter { $0.kind == .mouseDown }.count == 1 && evs.last?.kind == .mouseUp && held.isEmpty)
        #expect(evs.last { $0.kind == .mouseDrag }?.pressure == 0.9)
        #expect(evs.allSatisfy { $0.ms <= 50 })  // a stop never waits for a long sleep
    }
}
