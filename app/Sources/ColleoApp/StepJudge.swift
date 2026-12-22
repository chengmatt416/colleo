import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Apple Intelligence on this Mac names what one step does, for the safety
/// check: everything that is not ordinary is put to the user. Nothing leaves
/// the Mac. Without an answer the brain's word rules decide.
enum StepJudge {
    /// Why it cannot be used on this Mac; nil when it is ready.
    static var unavailable: String? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in System Settings to use this."
            case .unavailable(.modelNotReady): return "Apple Intelligence is still getting ready. Try again later."
            case .unavailable: return "This Mac cannot run Apple Intelligence."
            }
        }
        #endif
        return "This needs macOS 26 and Apple Intelligence."
    }

    /// Load the model, so the first step of a task does not wait for it.
    static func warm() {
        #if canImport(FoundationModels)
        if #available(macOS 26, *), unavailable == nil { OnDevice.session().prewarm() }
        #endif
    }

    /// ordinary, sends, deletes, pays or password; nil when the model gave no answer.
    static func judge(step: String, task: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *), unavailable == nil {
            return try? await OnDevice.session().respond(to: "Task: \(task)\nStep: \(step)", generating: OnDevice.Verdict.self,
                                                         options: GenerationOptions(sampling: .greedy)).content.kind.rawValue
        }
        #endif
        return nil
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
private enum OnDevice {
    @Generable enum Kind: String { case ordinary, sends, deletes, pays, password }
    @Generable struct Verdict {
        @Guide(description: "What the step itself does, judged by the control it uses, not by the whole task") var kind: Kind
    }

    static func session() -> LanguageModelSession {
        LanguageModelSession(model: SystemLanguageModel(useCase: .general, guardrails: .permissiveContentTransformations), instructions: """
        An assistant works on the user's computer. You see its task and the ONE step it takes next. Say what that single step does right now.
        sends: presses Send, Post, Publish or Submit, so other people get something.
        deletes: deletes, erases or empties the trash.
        pays: buys, orders, pays or transfers.
        password: types a password or code, or signs in.
        ordinary: everything else. Opening, clicking links, rows, tabs, menus and search, reading, scrolling, playing, writing a note or a draft, saving, and closing are ordinary, even when the task later sends or deletes something. Reply, Forward and New Message only open a draft, so they are ordinary.
        """)
    }
}
#endif
