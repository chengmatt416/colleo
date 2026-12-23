import Foundation

/// How much of the screen a phone's connection carries right now. Every
/// picture has a number, the phone says which one it has shown, and the time
/// between is all this needs: a line that fills up answers later and later.
public struct FilmPace: Sendable {
    public static let least = 300_000, most = 12_000_000
    /// Bits per second for the encoder.
    public private(set) var rate = 3_000_000
    /// The quickest answer lately, in seconds: the line when it is empty.
    public private(set) var base = 0.3
    private var sent: [(n: Int, at: Double, bytes: Int)] = []
    private var quick: [(at: Double, took: Double)] = []
    private var changed = -1.0
    private var full = false

    public init() {}

    /// Pictures the phone has not shown yet.
    public var waiting: Int { sent.count }

    /// Whether another picture may leave now. When not, the newest one waits for the next answer.
    public func ready(at now: Double) -> Bool {
        guard let first = sent.first else { return true }
        return now - first.at < base + 0.12 && sent.count < 24
    }

    public mutating func left(_ n: Int, bytes: Int, at now: Double) { sent.append((n, now, bytes)) }

    /// Everything on its way is lost or does not matter any more.
    public mutating func forget() { sent = [] }

    /// The phone has shown picture `n`. True: the encoder needs the new `rate`.
    public mutating func shown(_ n: Int, at now: Double) -> Bool {
        guard let i = sent.firstIndex(where: { $0.n == n }) else { return false }
        let took = now - sent[i].at
        let bits = Double(sent[0...i].reduce(0) { $0 + $1.bytes } * 8)
        // Only a line that had something to carry says what it can carry.
        full = bits > Double(rate) * 0.02
        sent.removeSubrange(0...i)
        quick.append((now, took))
        quick.removeAll { now - $0.at > 10 }
        base = min(1.5, quick.map(\.took).min() ?? took)
        let late = took - base, was = rate
        if late > 0.12, now - changed > 0.3 {
            rate = max(Self.least, rate * 7 / 10); changed = now
        } else if late < 0.05, full, now - changed > 0.4 {
            rate = min(Self.most, rate * 6 / 5); changed = now
        }
        return rate != was
    }
}
