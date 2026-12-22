import Foundation

/// Cuts a running microphone into utterances by loudness, for meetings. The
/// room's own noise sets the threshold. Audio is 24 kHz mono PCM16.
public struct UtteranceGate: Sendable {
    public static let rate = 24_000.0
    public var pause = 0.8
    public var shortest = 0.3
    public var longest = 30.0
    public private(set) var speaking = false
    private var noise = 0.006
    private var before = Data()  // a little from before the first loud chunk
    private var said = Data()
    private var loud = 0.0
    private var quiet = 0.0

    public init() {}

    public static func level(_ pcm: Data) -> Double {
        let n = pcm.count / 2
        guard n > 0 else { return 0 }
        var sum = 0.0
        pcm.withUnsafeBytes { raw in
            for i in 0..<n {
                let v = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / 32768
                sum += v * v
            }
        }
        return (sum / Double(n)).squareRoot()
    }

    /// The next chunk; an utterance when one just ended.
    public mutating func feed(_ pcm: Data) -> Data? {
        let level = Self.level(pcm), seconds = Double(pcm.count / 2) / Self.rate
        let isLoud = level > max(0.012, noise * 3)
        if !speaking {
            before.append(pcm)
            let keep = Int(Self.rate * 0.35) * 2
            if before.count > keep { before = Data(before.suffix(keep)) }
            guard isLoud else {
                noise = min(0.05, noise * 0.95 + level * 0.05)
                return nil
            }
            speaking = true
            said = before
            before = Data()
            loud = seconds
            quiet = 0
            return nil
        }
        said.append(pcm)
        if isLoud { loud += seconds; quiet = 0 } else { quiet += seconds }
        guard quiet >= pause || Double(said.count / 2) / Self.rate >= longest else { return nil }
        let out = said, enough = loud >= shortest
        reset()
        return enough ? out : nil
    }

    public mutating func reset() {
        speaking = false
        said = Data()
        before = Data()
        loud = 0
        quiet = 0
    }
}
