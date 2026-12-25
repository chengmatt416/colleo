import AVFoundation
import Foundation
import NaturalLanguage

/// Colleagues' voices, on this Mac: one line after another, each in the voice
/// of whoever says it. `synth` and `lines` are touched only on the main queue.
public final class ColleagueVoice: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private let synth = AVSpeechSynthesizer()
    private var lines: [ObjectIdentifier: (who: String, text: String)] = [:]
    /// Who speaks now; nil: silence. On the main queue.
    public var speaking: ((who: String, text: String)?) -> Void = { _ in }

    public override init() {
        super.init()
        synth.delegate = self
    }

    public var busy: Bool { !lines.isEmpty }

    /// `seat`: the colleague's place in the team, so each sounds different.
    public func say(_ text: String, who: String, voice: String?, seat: Int) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        let u = AVSpeechUtterance(string: t)
        u.voice = Self.voice(for: t, picked: voice, seat: seat, installed: AVSpeechSynthesisVoice.speechVoices())
        u.pitchMultiplier = [1.0, 0.92, 1.08, 0.97, 1.04][seat % 5]
        lines[ObjectIdentifier(u)] = (who, t)
        synth.speak(u)
    }

    public func stop() {
        lines.removeAll()
        synth.stopSpeaking(at: .immediate)
        speaking(nil)
    }

    /// The picked voice when it speaks the language of the text, else one of
    /// that language by the colleague's seat.
    static func voice(for text: String, picked: String?, seat: Int, installed: [AVSpeechSynthesisVoice]) -> AVSpeechSynthesisVoice? {
        let detected = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue ?? Locale.current.language.languageCode?.identifier ?? "en"
        let language = String(detected.prefix(2))
        let chosen = picked.flatMap { id in installed.first { $0.identifier == id } }
        if let chosen, chosen.language.hasPrefix(language) { return chosen }
        let region = detected == "zh-Hant" ? "zh-TW" : Locale.current.identifier(.bcp47)
        let fitting = installed.filter { $0.language.hasPrefix(language) && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.identifier.contains("eloquence") }
            .sorted { ($0.language == region ? 0 : 1, -$0.quality.rawValue, $0.identifier) < ($1.language == region ? 0 : 1, -$1.quality.rawValue, $1.identifier) }
        let near = fitting.filter { $0.language == region }
        let pool = near.count > 1 ? near : fitting
        return pool.isEmpty ? AVSpeechSynthesisVoice(language: language) : pool[seat % pool.count]
    }

    public func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        DispatchQueue.main.async { if let l = self.lines[ObjectIdentifier(u)] { self.speaking(l) } }
    }

    public func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { ended(u) }
    public func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { ended(u) }

    private func ended(_ u: AVSpeechUtterance) {
        DispatchQueue.main.async {
            self.lines[ObjectIdentifier(u)] = nil
            if self.lines.isEmpty { self.speaking(nil) }
        }
    }
}
