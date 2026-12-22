import Foundation
import ColleoClient
import ColleoCore
import SwiftUI

/// The on-device speech models: asks the brain's `speech-model` command to
/// check, download or remove them, one at a time, and follows its output.
/// The states live in `SpeechInstall` (ColleoCore), which is tested.
/// Used by Settings > Voice and by the Voice step of onboarding.
final class SpeechModels: ObservableObject {
    @Published private(set) var flow = SpeechInstall()
    @Published var available = true
    @Published var needsRuntime = false  // this brain has no local-stt extra: nothing to download into
    @Published private(set) var removing: String?  // the model being removed
    @Published private(set) var removalErrors: [String: String] = [:]  // why the last remove failed, by model
    private var process: Process?
    /// The brain's command line for `speech-model ...`; a fake tool in tests.
    var tool: ([String]) throws -> (executable: String, arguments: [String]) = {
        let c = try BrainProcess.tool($0)
        return (c.executable, c.arguments)
    }

    init(preview: SpeechInstall? = nil) {
        if let preview { flow = preview }
    }

    func state(_ id: String) -> SpeechModelState { flow.state(id) }
    /// The model being downloaded or removed.
    var working: String? { flow.working ?? removing }

    func refresh() {
        needsRuntime = false
        run(["status"]) { [weak self] line in
            if line == "unavailable" { self?.available = false }
            if line == "needs-runtime" { self?.needsRuntime = true }
            if LocalSpeechModel.status(line: line) != nil { self?.available = true; self?.flow.status(line: line) }
        } end: { _ in }
    }

    /// Downloads one model (only when the user picked it); `done` gets it once ready.
    func install(_ id: String, then done: @escaping () -> Void) {
        guard process == nil, flow.begin(id) else { return }
        removalErrors[id] = nil
        run(["install", id]) { [weak self] line in
            self?.flow.install(line: line)
        } end: { [weak self] _ in
            if self?.flow.ended() == id { done() }
        }
    }

    func remove(_ id: String) {
        guard process == nil, working == nil else { return }
        removing = id
        removalErrors[id] = nil
        var output: [String] = []
        run(["remove", id]) { output.append($0) } end: { [weak self] ok in
            self?.removing = nil
            if let why = SpeechModelState.removalError(succeeded: ok, output: output) {
                // Files may remain: show why, and re-read what is really on disk.
                self?.removalErrors[id] = why
                self?.refresh()
            } else {
                self?.flow.removed(id)
            }
        }
    }

    func cancel() {
        process?.terminate()
        process = nil
        removing = nil
        flow.cancel()
    }

    /// Runs the tool off the main thread; `line` and `end` come on it, and
    /// not at all once cancelled.
    private func run(_ action: [String], line: @escaping (String) -> Void, end: @escaping (Bool) -> Void) {
        guard process == nil else { return }
        guard let cmd = try? tool(["speech-model"] + action) else {
            available = false
            return end(false)
        }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: cmd.executable)
        p.arguments = cmd.arguments
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        process = p
        func onMain(_ f: @escaping () -> Void) {
            DispatchQueue.main.async { [weak self] in if self?.process === p { f() } }
        }
        DispatchQueue.global().async {
            var ok = false
            if (try? p.run()) != nil {
                var buffer = Data()
                while case let d = out.fileHandleForReading.availableData, !d.isEmpty {
                    buffer.append(d)
                    while let nl = buffer.firstIndex(of: 10) {
                        let text = String(decoding: buffer[..<nl], as: UTF8.self)
                        buffer.removeSubrange(...nl)
                        onMain { line(text) }
                    }
                }
                p.waitUntilExit()
                ok = p.terminationStatus == 0
            }
            onMain { [weak self] in
                self?.process = nil
                end(ok)
            }
        }
    }
}

/// Settings > Voice: who turns speech into text (card-friendly layout).
struct SpeechRecognitionSection: View {
    @ObservedObject var state: AppState
    @StateObject private var models = SpeechModels()
    @Environment(\.onboardingStatic) private var isStatic

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("Understand speech with")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(OB.ink)
                Spacer(minLength: 8)
                if isStatic {
                    OBFieldLook(text: state.speechModel.isEmpty ? "Cloud" : (LocalSpeechModel.named(state.speechModel)?.name ?? state.speechModel), menu: true)
                        .frame(width: 170)
                } else {
                    Picker("Understand speech with", selection: $state.speechModel) {
                        Text("Cloud").tag("")
                        Text(LocalSpeechModel.apple.name + " (on this Mac)").tag(LocalSpeechModel.apple.id)
                        ForEach(LocalSpeechModel.all.filter { models.state($0.id) == .ready || $0.id == state.speechModel }) {
                            Text($0.name + " (on this Mac)").tag($0.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Text(note)
                .font(.caption)
                .foregroundStyle(OB.ink2)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)

            SettingsDivider()

            appleRow
            SettingsDivider()

            if models.available {
                if models.needsRuntime {
                    Text("On-device speech is not part of this brain. Colleo.dmg includes it.")
                        .font(.caption).foregroundStyle(OB.ink2)
                        .padding(.horizontal, 14).padding(.vertical, 10)
                }
                ForEach(Array(LocalSpeechModel.all.enumerated()), id: \.element.id) { idx, m in
                    if idx > 0 { SettingsDivider() }
                    row(m)
                }
            } else {
                Text("On-device speech needs Python 3.12 or 3.13.")
                    .font(.caption).foregroundStyle(OB.ink2)
                    .padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
        .onAppear { if !isStatic { models.refresh() } }
    }

    var appleRow: some View {
        let m = LocalSpeechModel.apple
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(m.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(OB.ink)
                Text(LocalSpeechModel.suggested() == m.id ? "Recommended for this Mac" : m.size).font(.caption).foregroundStyle(OB.ink2)
                Spacer()
                if state.speechModel == m.id { OBStatusTag(on: true, onText: "In use") } else {
                    Button("Use") { state.speechModel = m.id }.buttonStyle(OBSecondaryButton())
                }
            }
            Text(m.note).font(.caption).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    func row(_ m: LocalSpeechModel) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(m.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(OB.ink)
                Text(LocalSpeechModel.suggested() == m.id ? "Recommended · \(m.size)" : m.size).font(.caption).foregroundStyle(OB.ink2)
                Spacer()
                switch models.state(m.id) {
                case .checking, .unavailable:
                    if !isStatic { ProgressView().controlSize(.small) }
                case .missing, .failed:
                    Button("Download") { models.install(m.id) { state.speechModel = m.id } }
                        .buttonStyle(OBSecondaryButton())
                        .disabled(models.working != nil || models.needsRuntime)
                case .downloading(let p):
                    OBProgressBar(value: p).frame(width: 100)
                    Text("\(Int(p * 100))%").font(.caption.monospacedDigit()).foregroundStyle(OB.ink2)
                    Button("Cancel") { models.cancel() }.buttonStyle(OBSecondaryButton())
                case .ready:
                    if state.speechModel == m.id { OBStatusTag(on: true, onText: "In use") }
                    Button("Remove") {
                        if state.speechModel == m.id { state.speechModel = "" }
                        models.remove(m.id)
                    }
                    .buttonStyle(OBTextButton())
                    .disabled(models.working != nil)
                }
            }
            Text(m.note).font(.caption).foregroundStyle(OB.ink2).lineLimit(1)
            if case .failed(let why) = models.state(m.id) { Text(why).font(.caption).foregroundStyle(Theme.Palette.cutaway) }
            if let why = models.removalErrors[m.id] { Text(why).font(.caption).foregroundStyle(Theme.Palette.cutaway) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    var note: String {
        state.speechModel.isEmpty
            ? "Your voice goes to a cloud service. Pick Apple Speech, or download a model below (from Hugging Face), to transcribe on this Mac instead, with no key."
            : "Used for the talk keys, voice conversation and your phone. Your voice stays on this Mac; the text of what you say still goes to your model. Live mode stays off while a model here is in use, because it streams your voice to its model."
    }
}
