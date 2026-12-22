import AVFoundation
import Foundation
import Speech

/// Apple's newer recognizer (macOS 26): on this Mac only, with no permission
/// to ask for. macOS keeps one speech file per language and downloads it from
/// Apple the first time a language is used.
@available(macOS 26, *)
enum AppleSpeech26 {
    static var available: Bool { SpeechTranscriber.isAvailable }

    private static func module(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.transcriptionConfidence])
    }

    /// Gets the language's file from Apple when macOS does not have it yet.
    static func prepare(_ locale: Locale) async throws -> Locale? {
        guard available, let known = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return nil }
        if let get = try await AssetInventory.assetInstallationRequest(supporting: [module(known)]) { try await get.downloadAndInstall() }
        return known
    }

    /// The text and how sure the recognizer is (0...1).
    static func transcribe(_ audio: AVAudioPCMBuffer, _ locale: Locale) async throws -> (text: String, sure: Double)? {
        guard let known = try await prepare(locale) else { return nil }
        let module = module(known)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
              let input = convert(audio, to: format) else { return nil }
        let analyzer = SpeechAnalyzer(modules: [module])
        let reading = Task {
            var text = "", sum = 0.0, count = 0.0
            for try await r in module.results {
                for run in r.text.runs {
                    let part = String(r.text[run.range].characters)
                    text += part
                    if let c = run.transcriptionConfidence { sum += c * Double(part.count); count += Double(part.count) }
                }
            }
            return (text, count > 0 ? sum / count : 0)
        }
        do {
            let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream()
            feed.yield(AnalyzerInput(buffer: input))
            feed.finish()
            if let last = try await analyzer.analyzeSequence(stream) { try await analyzer.finalizeAndFinish(through: last) }
            else { await analyzer.cancelAndFinishNow() }
        } catch {
            reading.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        let (text, sure) = try await reading.value
        return (tidy(text), sure)
    }

    static func convert(_ b: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if b.format == format { return b }
        let room = AVAudioFrameCount(Double(b.frameLength) * format.sampleRate / b.format.sampleRate) + 1024
        guard let c = AVAudioConverter(from: b.format, to: format), let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return nil }
        var given = false, problem: NSError?
        c.convert(to: out, error: &problem) { _, status in
            status.pointee = given ? .endOfStream : .haveData
            defer { given = true }
            return given ? nil : b
        }
        return problem == nil && out.frameLength > 0 ? out : nil
    }

    /// "備忘錄 ，寫下" reads "備忘錄，寫下".
    static func tidy(_ s: String) -> String {
        s.replacingOccurrences(of: "\\s+(?=[，。！？、：；])", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
