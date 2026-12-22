import AVFoundation
import Foundation
import Testing
@testable import ColleoClient
@testable import ColleoCore

@MainActor @Suite struct AppleSpeechChoiceTests {
    /// Through the wire form, as the brain sends it.
    private func answer(_ r: SpeechRequest, _ fake: FakeRecognizer) async throws -> JSONValue? {
        let (s, sent, _) = OnDeviceSpeechTests().session(fake)
        s.handle(Envelope(type: EventType.speechRequest, ts: 0, data: try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(r))))
        for _ in 0..<200 where !sent().contains(where: { $0.type == EventType.speechResult }) { try await Task.sleep(for: .milliseconds(10)) }
        return sent().last { $0.type == EventType.speechResult }?.data["text"]
    }

    @Test func aRecordingFromThePhoneIsTranscribedHere() async throws {
        let fake = FakeRecognizer(), pcm = Data([1, 0, 2, 0])
        let r = SpeechRequest(utterance_id: "u_1", from_seq: 0, to_seq: 0, audio: pcm.base64EncodedString(), rate: 24_000)
        #expect(try await answer(r, fake)?.string == "open safari")
        #expect(fake.heard == [pcm])
    }

    @Test func silenceIsAnEmptyAnswerNotAFailure() async throws {
        let fake = FakeRecognizer(result: .failure(OnDeviceSpeechError.nothingHeard))
        let r = SpeechRequest(utterance_id: "u_1", from_seq: 0, to_seq: 0, audio: "AQA=", rate: 24_000)
        #expect(try await answer(r, fake)?.string == "")
    }

    @Test func detectingTriesTheMacsLanguagesThenEnglishOnce() {
        let zh = Locale(identifier: "zh_TW")
        #expect(AppleOnDeviceSpeech.languages(zh, detect: false).map(\.identifier) == ["zh_TW"])
        #expect(AppleOnDeviceSpeech.languages(zh, detect: true, preferred: ["zh-Hant-TW"]).map(\.identifier) == ["zh_TW", "en_US"])
        #expect(AppleOnDeviceSpeech.languages(Locale(identifier: "en_GB"), detect: true, preferred: ["en-GB"]).map(\.identifier) == ["en_GB"])
    }

    @Test func theBuiltInSpeechIsAChoiceWithNothingToDownload() {
        #expect(LocalSpeechModel.named("apple") == .apple && !LocalSpeechModel.all.contains(.apple))
        #expect(BrainLaunch.Voice(model: "apple").serveArguments == ["--stt", "apple"])
        #expect(LocalSpeechModel.suggested(memory: 8 << 30) == "apple" && LocalSpeechModel.suggested(memory: 32 << 30) == "parakeet:v3")
        #expect(Disclosure.recipient(spec: "apple") == nil)
        var install = SpeechInstall()
        let began = install.begin("apple")
        #expect(!began)
    }

    /// Real recognition of spoken files, only when asked for.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["COLLEO_SPEECH_FILES"] != nil))
    func realRecordings() async throws {
        let folder = ProcessInfo.processInfo.environment["COLLEO_SPEECH_FILES"]!
        let r = AppleOnDeviceSpeech(detect: true), here = SpeechFallback.locale(voiceLanguage: "")
        for f in try FileManager.default.contentsOfDirectory(atPath: folder).sorted() where f.hasSuffix(".wav") {
            let data = try Data(contentsOf: URL(fileURLWithPath: folder + "/" + f)), at = data.range(of: Data("data".utf8))!.upperBound + 4
            let t = Date(), text = try await r.transcribe(data[at...].withUnsafeBytes { Data($0) }, locale: here)
            print("REAL", f, String(format: "%.2fs", Date().timeIntervalSince(t)), text)
        }
    }
}
