import AVFoundation
import Foundation
import Speech

/// Push to talk's last speech path: Apple's speech recognizer, on this Mac
/// only. The brain tries the configured speech-to-text, then a speech model
/// downloaded on this computer. When neither can transcribe (no key, voice
/// kept local, model not ready, the service failed), its `audio` error carries
/// `speech_fallback`, and the app transcribes its own copy of the recording
/// here. `requiresOnDeviceRecognition` is always set, and a language macOS
/// cannot recognize on device is never sent to Apple's servers instead: the
/// original error stands.
public protocol OnDeviceRecognizer: AnyObject {
    /// macOS can recognize `locale` on this Mac without the network.
    func supportsOnDevice(_ locale: Locale) -> Bool
    /// Speech Recognition is allowed (asks macOS once when undecided).
    func authorize() async -> Bool
    /// 24 kHz mono PCM16 (what push to talk records) to text, on device.
    func transcribe(_ pcm: Data, locale: Locale) async throws -> String
}

public enum SpeechFallback {
    /// What push to talk does after the brain's own speech paths failed.
    public enum Choice: Equatable {
        case appleOnDevice
        /// Nothing on this Mac can transcribe it: show the brain's message,
        /// which names what to set up.
        case setUp
    }

    /// The paths in the order they are tried. The first two run in the brain.
    public enum Path: String, CaseIterable {
        case configured, downloadedLocal, appleOnDevice, setUp
    }

    public static let order: [Path] = [.configured, .downloadedLocal, .appleOnDevice, .setUp]

    /// Said once per session the first time Apple's speech is used.
    public static let notice = "Using Apple's on-device speech until your speech setting works (Settings > Voice)."

    /// The most audio kept for the fallback: the brain's own cap (120 s at
    /// 24 kHz PCM16).
    public static let maxBytes = 120 * 24_000 * 2

    public static func choose(brainAsked: Bool, recognizer: OnDeviceRecognizer?, locale: Locale,
                              hasAudio: Bool) async -> Choice {
        guard brainAsked, hasAudio, let r = recognizer, r.supportsOnDevice(locale) else { return .setUp }
        return await r.authorize() ? .appleOnDevice : .setUp
    }

    /// The language to recognize: the one set in Settings > Voice, else the
    /// Mac's own.
    public static func locale(voiceLanguage: String) -> Locale {
        guard !voiceLanguage.isEmpty else { return Locale.current }
        // "zh" on a Mac set to Traditional Chinese means Traditional Chinese.
        return ([Locale.current] + Locale.preferredLanguages.map(Locale.init(identifier:)))
            .first { $0.language.languageCode?.identifier == voiceLanguage } ?? Locale(identifier: voiceLanguage)
    }
}

public enum OnDeviceSpeechError: Error, Equatable {
    case notOnDevice
    case noAudio
    case nothingHeard
}

/// The real recognizer. Tests use a fake: nothing here touches the microphone,
/// and recognition only runs on audio push to talk already recorded.
public final class AppleOnDeviceSpeech: OnDeviceRecognizer {
    /// No language is set: listen in the Mac's languages and English, and
    /// keep the text the recognizer is surest of (macOS 26 and later).
    private let detect: Bool
    public init(detect: Bool = false) { self.detect = detect }

    /// The languages to try, the Mac's own first.
    static func languages(_ first: Locale, detect: Bool, preferred: [String] = Locale.preferredLanguages) -> [Locale] {
        guard detect else { return [first] }
        var seen = Set<String>()
        return Array(([first] + preferred.map(Locale.init(identifier:)) + [Locale(identifier: "en_US")])
            .filter { seen.insert($0.language.languageCode?.identifier ?? $0.identifier).inserted }.prefix(3))
    }

    /// Gets macOS ready, so the first words are not waiting for a language file.
    public func prepare(_ locale: Locale) async {
        guard #available(macOS 26, *) else { return }
        for l in Self.languages(locale, detect: detect) { _ = try? await AppleSpeech26.prepare(l) }
    }

    public func supportsOnDevice(_ locale: Locale) -> Bool {
        if #available(macOS 26, *), AppleSpeech26.available { return true }
        return SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition ?? false
    }

    public func authorize() async -> Bool {
        if #available(macOS 26, *), AppleSpeech26.available { return true }  // asks for nothing
        return await authorizeOlder()
    }

    private func authorizeOlder() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { c in
                SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }

    /// Never a server request: on device, final result only.
    public static func request() -> SFSpeechAudioBufferRecognitionRequest {
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.requiresOnDeviceRecognition = true
        r.shouldReportPartialResults = false
        return r
    }

    /// Push to talk's PCM16 as a buffer the recognizer takes.
    public static func buffer(_ pcm: Data) -> AVAudioPCMBuffer? {
        let frames = pcm.count / 2
        guard frames > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true),
              let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let dst = b.int16ChannelData?[0] else { return nil }
        b.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { raw in
            for i in 0..<frames { dst[i] = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)) }
        }
        return b
    }

    public func transcribe(_ pcm: Data, locale: Locale) async throws -> String {
        if #available(macOS 26, *), AppleSpeech26.available, let buffer = Self.buffer(pcm) {
            let tried = await withTaskGroup(of: (Int, String, Double)?.self) { g in
                for (i, l) in Self.languages(locale, detect: detect).enumerated() {
                    g.addTask { (try? await AppleSpeech26.transcribe(buffer, l)).flatMap { $0 }.map { (i, $0.text, $0.sure) } }
                }
                return await g.reduce(into: [(Int, String, Double)]()) { if let r = $1 { $0.append(r) } }
            }
            if let best = tried.filter({ !$0.1.isEmpty }).max(by: { ($0.2, $1.0) < ($1.2, $0.0) }) { return best.1 }
            if !tried.isEmpty { throw OnDeviceSpeechError.nothingHeard }
            guard await authorizeOlder() else { throw OnDeviceSpeechError.notOnDevice }  // a language only the older one knows
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw OnDeviceSpeechError.notOnDevice
        }
        guard let buffer = Self.buffer(pcm) else { throw OnDeviceSpeechError.noAudio }
        let request = Self.request()
        request.append(buffer)
        request.endAudio()
        let once = Once()
        return try await withCheckedThrowingContinuation { c in
            _ = recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    if once.take() { c.resume(throwing: error) }
                } else if let result, result.isFinal {
                    let text = result.bestTranscription.formattedString
                    if once.take() {
                        if text.isEmpty { c.resume(throwing: OnDeviceSpeechError.nothingHeard) } else { c.resume(returning: text) }
                    }
                }
            }
        }
    }
}

/// Resumes a continuation once, whichever callback comes first.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
