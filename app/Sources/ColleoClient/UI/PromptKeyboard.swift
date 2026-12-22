import AppKit
import Combine
import ColleoCore

/// Lets the user answer a prompt from the keyboard the moment it shows,
/// whatever app they are in, without that app losing its place: a tiny
/// invisible panel takes key focus (Colleo does not become the active app)
/// and gives it back when the prompt ends.
///
/// It waits until the user has stopped typing, so a Return meant for the app
/// they are in never answers. Keys Colleo posts never count (BuddyModel).
@MainActor
public final class PromptKeyboard {
    final class Panel: NSPanel {
        weak var model: BuddyModel?
        var lost: () -> Void = {}
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }

        override func sendEvent(_ event: NSEvent) {
            if event.type == .keyDown || event.type == .keyUp {
                guard event.type == .keyDown, !InjectedInput.isOurs(event.cgEvent) else { return }
                if let key = BuddyModel.PromptKey(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                                  modifiers: event.modifierFlags) {
                    model?.promptKey(key, isRepeat: event.isARepeat)
                }
                return  // nothing else happens with a key typed at a prompt
            }
            super.sendEvent(event)
        }
        override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
        override func resignKey() {
            super.resignKey()
            lost()
        }
    }

    /// How long the user must have been off the keyboard.
    public static let quiet = 0.6
    private let model: BuddyModel
    private var panel: Panel?
    private var timer: Timer?
    private var taken: String?
    private var watch: AnyCancellable?
    /// Seconds since the user's last key press. Replaceable in tests.
    var sinceLastKey: () -> Double = {
        CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown)
    }
    var posting: () -> Bool = { InjectedInput.shared.posting }

    public init(model: BuddyModel) {
        self.model = model
        watch = model.$confirm.map { $0?.id }.combineLatest(model.$decision.map { $0?.id }, model.$review)
            .map { $0 ?? $1 ?? $2 }.removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] id in MainActor.assumeIsolated { self?.changed(id) } }
    }

    private func changed(_ id: String?) {
        timer?.invalidate()
        timer = nil
        taken = nil
        guard id != nil else {
            release()
            return
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func tick() {
        guard let id = model.promptID, taken != id else { return }
        guard sinceLastKey() >= Self.quiet, !posting() else { return }
        timer?.invalidate()
        timer = nil
        taken = id
        let p = panel ?? make()
        panel = p
        p.orderFrontRegardless()
        p.makeKey()
        model.takeKeys()
    }

    private func make() -> Panel {
        let p = Panel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: false)
        p.model = model
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityElement(false)
        // The user clicked somewhere else: their keys are theirs again.
        p.lost = { [weak model] in model?.dropKeys() }
        return p
    }

    private func release() {
        guard let p = panel, p.isVisible else { return }
        p.orderOut(nil)  // key focus goes back to the app the user was in
    }
}
