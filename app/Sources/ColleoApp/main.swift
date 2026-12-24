import AppKit
import Carbon
import Combine
import ColleoClient
import ColleoCore
import SwiftUI

// Colleo: menu-bar app. The Drop lives on screen; this shell is the quiet
// utility around it (popover, onboarding, settings, history).
//
//   Colleo.app                      normal launch
//   ColleoApp --shot popover|onboarding|settings|history [--theme light|dark] [--frame-file PATH]
//                                     render one window with sample data for screenshots
//                                     (no brain connection, no microphone, no prompts)
//   Colleo --self-test DIR          onboarding to the Demo model and a dry run with the
//                                     app's own brain, settings isolated (see SelfTest.swift)
//   ColleoApp --render-onboarding DIR
//                                     every onboarding screen to PNG (ImageRenderer, light
//                                     and dark); needs no visible screen

/// Wrapper view that passes clicks through transparent shadow margins so only
/// the visible Orb (`54 × 54`), Spotlight bar (`640 × 57`), or extended dialogue card intercepts events.
final class SpotlightHitTestView: NSView {
    var activeRectsProvider: () -> [NSRect] = { [] }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard activeRectsProvider().contains(where: { $0.contains(point) }) else { return nil }
        return super.hitTest(point)
    }
}

/// Borderless floating panel for the independent Dialogue Window that explicitly
/// allows keyboard focus (`canBecomeKey = true`) so the inline Reply field always accepts typing.
final class DialoguePanel: NSPanel {
    weak var model: BuddyModel?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if SpotlightPanel.inputTypes.contains(event.type) && InjectedInput.isOurs(event.cgEvent) { return }
        super.sendEvent(event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, let model {  // Escape cancels reply/prompt cleanly
            if model.clarify != nil && !(firstResponder is NSTextView) {
                model.answerClarify(nil, source: .key)
                return
            }
            if model.decision != nil { model.flashAndAnswerDecision(nil, source: .key); return }
            if model.confirm != nil { model.flashAndAnswerConfirm(false, source: .key); return }
        }
        super.keyDown(with: event)
    }
}

/// Transparent borderless always-on-top panel for the unified Orb ↔ Spotlight menu.
/// - Draggable directly by the 54×54 Orb (click vs drag separated at 4 pt).
/// - Auto-hides to the top menu bar when idle and wakes to the front on key press.
/// - Never locks focus: clicking outside compacts & hides when idle.
final class SpotlightPanel: NSPanel {
    weak var model: BuddyModel?
    var isOrbShowing: () -> Bool = { false }
    var activeRectProvider: () -> NSRect = { .zero }
    var onOrbClick: () -> Void = {}
    var onDragEnd: (NSPoint) -> Void = { _ in }
    /// Computes the clamped window origin so the visible Orb stays on-screen.
    var clampOriginForOrb: (NSPoint, NSRect) -> NSPoint = { origin, _ in origin }

    private var dragStartScreen: NSPoint?
    private var dragStartOrigin: NSPoint?
    private var didDrag = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    static let inputTypes: Set<NSEvent.EventType> = [
        .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
        .otherMouseDown, .otherMouseUp,
    ]

    override func sendEvent(_ event: NSEvent) {
        if Self.inputTypes.contains(event.type) && InjectedInput.isOurs(event.cgEvent) { return }

        // Direct native drag handling for the 54×54 Orb (SwiftUI Buttons swallow
        // mouseDragged, so we intercept at the panel level cleanly).
        if isOrbShowing() {
            switch event.type {
            case .leftMouseDown:
                if activeRectProvider().contains(event.locationInWindow) {
                    dragStartScreen = NSEvent.mouseLocation
                    dragStartOrigin = frame.origin
                    didDrag = false
                    return
                }
            case .leftMouseDragged:
                if let start = dragStartScreen, let origin = dragStartOrigin {
                    let current = NSEvent.mouseLocation
                    let dx = current.x - start.x
                    let dy = current.y - start.y
                    if !didDrag && hypot(dx, dy) >= 4.0 {
                        didDrag = true
                    }
                    if didDrag {
                        let candidate = NSPoint(x: origin.x + dx, y: origin.y + dy)
                        let clamped = clampOriginForOrb(candidate, frame)
                        setFrameOrigin(clamped)
                    }
                    return
                }
            case .leftMouseUp:
                if dragStartScreen != nil {
                    let dragged = didDrag
                    dragStartScreen = nil
                    dragStartOrigin = nil
                    didDrag = false
                    if dragged {
                        onDragEnd(frame.origin)
                    } else {
                        onOrbClick()
                    }
                    return
                }
            default:
                break
            }
        } else if dragStartScreen != nil && event.type == .leftMouseUp {
            dragStartScreen = nil
            dragStartOrigin = nil
            didDrag = false
        }

        super.sendEvent(event)
    }

    override func keyDown(with event: NSEvent) {
        if let model {
            if event.keyCode == 53 {  // Escape
                if model.decision != nil { model.flashAndAnswerDecision(nil, source: .key); return }
                if model.confirm != nil { model.flashAndAnswerConfirm(false, source: .key); return }
                if model.clarify != nil { model.answerClarify(nil, source: .key); return }
            }
            if let d = model.decision, let chars = event.charactersIgnoringModifiers,
               let choice = Int(chars), (1...d.options.count).contains(choice) {
                model.flashAndAnswerDecision(choice, source: .key)
                return
            }
        }
        super.keyDown(with: event)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var localKeyMonitor: Any?
    private var promptKeyboard: PromptKeyboard?
    private(set) var pip: PiPWindow?
    private var planNote: PlanNoteWindow?
    private var noteFrame: CGRect?
    private var globalKeyMonitor: Any?
    let state = AppState.shared
    var statusItem: NSStatusItem?
    let popover = NSPopover()
    var windows: [String: NSWindow] = [:]
    var hotkey: Hotkey?
    var stopHotkey: Hotkey?
    var openHotkey: Hotkey?
    /// Additional independent Colleo Spotlight bar windows opened via Cmd+N / New Window.
    private var extraTaskWindows: [NSWindow] = []
    private var extraWindowWatch: [ObjectIdentifier: NSObjectProtocol] = [:]
    /// Separate, independent floating window for the "just texted me" dialogue & doing-now capsule.
    var dialoguePanel: NSPanel?
    private var dialogueHideTask: Task<Void, Never>?
    private static let dialogueOriginXKey = "dialoguePanelOriginX"
    private static let dialogueOriginYKey = "dialoguePanelOriginY"
    /// The command box as a floating window, when the menu-bar icon cannot hold the popover.
    var commandPanel: NSPanel?
    /// The regular app that was active right before Colleo opened its command box.
    var previousFrontApp: NSRunningApplication?
    private var indicatorObserver: AnyCancellable?
    private var teamWindows: TeamWindows?
    private var walkieHotkey: Hotkey?
    var callHotkey: Hotkey?
    private var visibilityObserver: AnyCancellable?
    private var autoHideTask: Task<Void, Never>?
    private var panelRestOrigin: NSPoint?
    private static let orbOriginXKey = "spotlightOrbOriginX"
    private static let orbOriginYKey = "spotlightOrbOriginY"
    /// Built-in updates (design: src/colleo/update.py): nothing is asked until the user clicks
    /// "Check for Updates…" or turns on the daily check.
    var updates: UpdateController?
    let updateItem = NSMenuItem(title: tr("Check for Updates…"), action: nil, keyEquivalent: "")

    /// An accessory app shows no menu bar, but AppKit still finds the editing shortcuts
    /// (Cmd+V, Cmd+C, Cmd+A, Cmd+Z) through the main menu's key equivalents. Without one,
    /// nothing sends them to the focused field, so a key could not be pasted.
    func installMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        updateItem.target = updates
        updateItem.action = #selector(UpdateController.menuAction)
        appMenu.addItem(updateItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: tr("Quit Colleo"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let fileItem = NSMenuItem()
        let file = NSMenu(title: tr("File"))
        let newWin = NSMenuItem(title: tr("New Window"), action: #selector(openNewWindow), keyEquivalent: "n")
        newWin.target = self
        file.addItem(newWin)
        fileItem.submenu = file
        main.addItem(fileItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: tr("Edit"))
        edit.addItem(withTitle: tr("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: tr("Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: tr("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: tr("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: tr("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: tr("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        // Apps a crashed or killed run asked for their accessibility tree go back first.
        try? FileManager.default.createDirectory(at: UpdateController.profile, withIntermediateDirectories: true)
        SecureFieldMask.manualStateFile = UpdateController.profile.appendingPathComponent("manual-accessibility.json")
        SecureFieldMask.restoreAfterCrash()
        let u = UpdateController(state: state)
        u.changed = { [weak self] in self?.refreshUpdateItem() }
        state.openUpdate = { [weak self, weak u] in
            self?.popover.performClose(nil)
            u?.menuAction()
        }
        updates = u
        state.updateStep = { [weak u] in u?.menuAction() }
        state.updateBack = { [weak u] in u?.rollbackAction() }
        refreshUpdateItem()
        state.openHistory = { [weak self] in self?.show("history") }
        installMenu()
        u.start()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = StatusIcon.image(running: false)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.setAccessibilityLabel("Colleo")
        statusItem = item

        popover.behavior = .transient
        popover.delegate = self

        state.overlay.model.visible = state.showBuddy
        state.overlay.model.followPointer = state.followCursor
        state.overlay.show()
        indicatorObserver = state.$status.combineLatest(state.$live, state.$captureMode, state.$privateApp)
            .combineLatest(state.$label, state.$listening, state.$confirmRisky)
            .sink { [weak self] _ in
                // Published emits before the properties are set.
                DispatchQueue.main.async { self?.refreshIndicator() }
            }
        state.showDisclosure = { [weak self] in
            guard let self, self.windows["onboarding"]?.isVisible != true else { return }
            self.show("disclosure")
        }

        state.runOnboarding = { [weak self] in self?.rerunOnboarding() }
        state.shortcutsChanged = { [weak self] in self?.registerShortcuts() }
        state.onDismissCommandBox = { [weak self] in self?.dismissCommandBox(restoreFocus: true) }
        state.onExpandSpotlight = { [weak self] in self?.focusSpotlightForTyping() }
        state.onCollapseSpotlight = { [weak self] in self?.collapseSpotlight(restoreFocus: true) }
        installKeyboardMonitors()
        promptKeyboard = PromptKeyboard(model: state.overlay.model)
        state.screens.start()
        state.team.open = { [weak self] name in
            guard let self else { return }
            if name == "dashboard", self.teamWindows?.focusDashboardScreen() == true { return }
            self.show(name)
        }
        state.stage.dashboardShows = { [weak self] who in
            guard let self, let w = windows["dashboard"], w.isVisible, !w.isMiniaturized, w.occlusionState.contains(.visible) else { return false }
            return !state.team.home && state.team.desk(of: who, in: state.team.project) != nil
        }
        state.team.chatOnScreen = { [weak self] in
            guard let w = self?.windows["chat"] else { return false }
            return w.isVisible && !w.isMiniaturized && w.occlusionState.contains(.visible)
        }
        teamWindows = TeamWindows(state: state)
        teamWindows?.openSettings = { [weak self] in self?.openTeamSettings() }
        pip = PiPWindow(state: state)
        planNote = PlanNoteWindow(state: state)
        planNote?.changed = { [weak self] frame in
            self?.noteFrame = frame
            self?.updateIndependentDialogueWindow()
        }
        registerShortcuts()
        startSpotlightVisibilityObserver()
        state.recordStatus()  // what `colleo-client doctor` reports for this app, not for a terminal
        // Look for signed-in Antigravity or Codex CLIs up front, so a user on the Demo model
        // or without a key is offered their plan without opening Settings.
        // A provider the user never chose is the first model that works here
        // (ModelChoice.firstWorking); the slow checks finish before connecting.
        if !state.onboarded {
            state.pickFirstModel {}
            show("onboarding")
        } else {
            // Auto-hide to the top bar when idle: only activate on key press,
            // menu-bar click, or active agent task/prompt.
            state.pickFirstModel { [weak self] in
                guard let self else { return }
                if self.state.modelOffer != nil {
                    if self.state.antigravitySignIn == .unchecked { self.state.checkAntigravityPlan(withQuota: true) }
                    if self.state.chatgptSignIn == .unchecked { self.state.checkChatGPTPlan() }
                } else if self.state.useAntigravityPlan {
                    self.state.checkAntigravityPlan(withQuota: true)
                }
                self.state.connect()
            }
        }
    }

    /// Settings > General > Run onboarding again: a fresh flow from the welcome.
    /// The consent already given stays; the disclosure page asks again only for a new company.
    func rerunOnboarding() {
        windows["settings"]?.close()
        windows["onboarding"]?.close()
        windows["onboarding"] = nil
        show("onboarding")
    }

    /// Opening Colleo again (Dock, Finder, Spotlight) opens the command box,
    /// so it is reachable even when the menu-bar icon hides behind the notch.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !state.onboarded { show("onboarding") } else { openCommandBox() }
        return false
    }

    /// Remember which app the user was working in before Colleo takes keyboard focus.
    func rememberFrontApp() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ownPID, front.activationPolicy == .regular {
            previousFrontApp = front
            state.targetAppContext = front.localizedName
        } else if let prev = previousFrontApp, !prev.isTerminated {
            state.targetAppContext = prev.localizedName
        } else {
            previousFrontApp = nil
            state.targetAppContext = nil
        }
    }

    func dismissCommandBox(restoreFocus: Bool) {
        if popover.isShown { popover.performClose(nil) }
        collapseSpotlight(restoreFocus: restoreFocus)
    }

    /// Raises Colleo to the front above other apps so key presses & hotkey summons
    /// always appear immediately and accept keyboard input reliably.
    func bringPanelToFront(makeKey: Bool) {
        autoHideTask?.cancel()
        autoHideTask = nil
        ensureFloatingPanel()
        guard let p = commandPanel else { return }
        p.level = .statusBar
        syncPanelFrameToTopBar(p)
        state.overlay.model.commandBoxShowing = true
        if makeKey {
            NSApp.activate(ignoringOtherApps: true)
        }
        if !p.isVisible || p.alphaValue < 0.99 {
            if let rest = panelRestOrigin {
                p.setFrameOrigin(rest)
            }
            p.alphaValue = Theme.Motion.reduce ? 1 : 0
            p.orderFrontRegardless()
            if makeKey { p.makeKeyAndOrderFront(nil) }
            if !Theme.Motion.reduce {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.18
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                    p.animator().alphaValue = 1
                }
            }
        } else {
            p.orderFrontRegardless()
            if makeKey { p.makeKeyAndOrderFront(nil) }
        }
    }

    func focusSpotlightForTyping() {
        rememberFrontApp()
        state.orbDialogueOpen = false
        state.spotlightExpanded = true
        bringPanelToFront(makeKey: true)
        state.requestAskFocus()
    }

    func collapseSpotlight(restoreFocus: Bool) {
        state.spotlightExpanded = false
        state.orbDialogueOpen = false
        commandPanel?.resignKey()
        if !needsSpotlightVisible && !isDoneOrErrorPeek {
            scheduleHideToTopBar(delay: 0.04)
        } else {
            updateSpotlightVisibility()
        }
        guard restoreFocus else { return }
        if let prev = previousFrontApp, !prev.isTerminated {
            prev.activate()
        } else {
            NSApp.deactivate()
        }
    }

    /// The command box: summons Colleo from the top bar into the frontmost Spotlight bar
    /// (or compacts & hides back to the top bar when already expanded and focused).
    func openCommandBox() {
        if state.spotlightExpanded && (commandPanel?.isVisible == true) && (commandPanel?.isKeyWindow == true) {
            collapseSpotlight(restoreFocus: true)
            return
        }
        focusSpotlightForTyping()
    }

    func showCommandBox() {
        openCommandBox()
    }

    func showFloatingOrb() {
        bringPanelToFront(makeKey: false)
    }

    private var needsSpotlightVisible: Bool {
        let model = state.overlay.model
        if state.spotlightExpanded || state.listening || state.live { return true }
        if model.confirm != nil || model.decision != nil || model.clarify != nil { return true }
        switch model.state {
        case .listening, .thinking, .working, .waiting, .paused:
            return true
        case .idle, .done, .error:
            return false
        }
    }

    private var isDialogueShowing: Bool {
        state.dialogueWanted
    }

    private var isDoneOrErrorPeek: Bool {
        state.overlay.model.state == .done || state.overlay.model.state == .error
    }

    private func startSpotlightVisibilityObserver() {
        let m = state.overlay.model
        visibilityObserver = Publishers.MergeMany(
            state.$spotlightExpanded.map { _ in () }.eraseToAnyPublisher(),
            state.$orbDialogueOpen.map { _ in () }.eraseToAnyPublisher(),
            state.$listening.map { _ in () }.eraseToAnyPublisher(),
            state.$live.map { _ in () }.eraseToAnyPublisher(),
            state.$runState.map { _ in () }.eraseToAnyPublisher(),
            state.$plan.map { _ in () }.eraseToAnyPublisher(),
            state.$planOpen.map { _ in () }.eraseToAnyPublisher(),
            state.$answer.map { _ in () }.eraseToAnyPublisher(),
            state.$answerIsProblem.map { _ in () }.eraseToAnyPublisher(),
            m.$state.map { _ in () }.eraseToAnyPublisher(),
            m.$confirm.map { _ in () }.eraseToAnyPublisher(),
            m.$decision.map { _ in () }.eraseToAnyPublisher(),
            m.$clarify.map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in
            self?.updateSpotlightVisibility()
        }
    }

    private func updateSpotlightVisibility() {
        if let p = commandPanel {
            syncPanelFrameToTopBar(p)
        }
        // 1. Update independent Dialogue Window (completely separate from the Orb!)
        updateIndependentDialogueWindow()

        // 2. Update top-bar Orb / Spotlight Search Bar window
        if needsSpotlightVisible {
            let wantsFocus = state.spotlightExpanded
            bringPanelToFront(makeKey: wantsFocus)
            return
        }
        if isDoneOrErrorPeek {
            bringPanelToFront(makeKey: false)
            scheduleHideToTopBar(delay: 2.2)
            return
        }
        // Idle & not needed: auto-hide smoothly back into the top menu bar.
        if commandPanel?.isVisible == true {
            scheduleHideToTopBar(delay: 0.14)
        }
    }

    // MARK: - Independent Dialogue Window (Separate from Orb)

    private func ensureDialoguePanel() {
        guard dialoguePanel == nil else { return }
        let size = IndependentDialogueHostView.panelSize
        let view = IndependentDialogueHostView(
            state: state,
            overlayModel: state.overlay.model,
            onAsk: { [weak self] in self?.focusSpotlightForTyping() },
            onStop: { [weak self] in self?.state.stop() },
            onOpenHistory: { [weak self] in self?.show("history") },
            onCollapse: { [weak self] in
                guard let self else { return }
                self.state.orbDialogueOpen = false
                self.hideDialogueWindow()
            },
            onDismissError: { [weak self] in
                guard let self else { return }
                self.state.answer = nil
                self.state.answerIsProblem = false
                self.state.overlay.model.state = .idle
                self.state.orbDialogueOpen = false
                self.hideDialogueWindow()
            },
            onRequestReplyFocus: { [weak self] in
                guard let self, let p = self.dialoguePanel else { return }
                NSApp.activate(ignoringOtherApps: true)
                p.orderFrontRegardless()
                p.makeKeyAndOrderFront(nil)
            }
        )
        let host = NSHostingController(rootView: view)
        let p = DialoguePanel(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless, .nonactivatingPanel],
                              backing: .buffered, defer: false)
        p.model = state.overlay.model
        p.contentViewController = host
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityLabel("Colleo Dialogue")
        p.setFrameOrigin(savedDialogueOrigin(size: size))
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { [weak self, weak p] _ in
            MainActor.assumeIsolated {
                // Only where the user dragged it, not where it made room.
                guard let self, let p, NSEvent.pressedMouseButtons != 0 else { return }
                let y = p.frame.maxY - IndependentDialogueHostView.panelSize.height
                self.state.defaults.set(Double(p.frame.origin.x), forKey: Self.dialogueOriginXKey)
                self.state.defaults.set(Double(y), forKey: Self.dialogueOriginYKey)
            }
        }
        dialoguePanel = p
    }

    private func savedDialogueOrigin(size: CGSize) -> NSPoint {
        let d = state.defaults
        if d.object(forKey: Self.dialogueOriginXKey) != nil && d.object(forKey: Self.dialogueOriginYKey) != nil {
            return NSPoint(x: d.double(forKey: Self.dialogueOriginXKey), y: d.double(forKey: Self.dialogueOriginYKey))
        }
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        // Default independent position: top-right corner below the menu bar (like a text message).
        return NSPoint(x: visible.maxX - size.width + 18, y: visible.maxY - size.height - 6)
    }

    /// The dialogue grows downward for the plan card and stays beside the
    /// sticky note, which keeps the corner.
    private func placeDialogue(_ p: NSPanel) {
        guard NSEvent.pressedMouseButtons == 0 || !p.isVisible else { return }  // never under a drag
        let rest = IndependentDialogueHostView.panelSize
        let size = IndependentDialogueHostView.size(state)
        let origin = savedDialogueOrigin(size: rest)
        let saved = CGRect(origin: origin, size: rest)
        let area = (NSScreen.screens.first { $0.frame.intersects(saved) } ?? NSScreen.main)?.visibleFrame
        let frame = Self.dialogueFrame(saved: saved, size: size, note: noteFrame, area: area)
        if p.frame != frame { p.setFrame(frame, display: true) }
    }

    static func dialogueFrame(saved: CGRect, size: CGSize, note: CGRect?, area: CGRect?) -> CGRect {
        // The right edge stays where it was; the page is wider than the capsule.
        var f = CGRect(x: saved.maxX - size.width, y: saved.maxY - size.height, width: size.width, height: size.height)
        if let area, size.height > saved.height, f.minY < area.minY { f.origin.y = min(area.minY, area.maxY - size.height) }
        if let area { f.origin.x = max(f.minX, area.minX - 36) }
        // 36 points on each side of the dialogue are empty.
        if let note, f.insetBy(dx: 36, dy: 0).intersects(note) { f.origin.x = note.minX - size.width + 36 }
        return f
    }

    private func updateIndependentDialogueWindow() {
        if let p = dialoguePanel, isDialogueShowing || isDoneOrErrorPeek { placeDialogue(p) }
        if isDialogueShowing {
            dialogueHideTask?.cancel()
            dialogueHideTask = nil
            ensureDialoguePanel()
            guard let p = dialoguePanel else { return }
            placeDialogue(p)
            let wantsReplyFocus = state.overlay.model.clarify != nil && !state.spotlightExpanded
            if wantsReplyFocus {
                NSApp.activate(ignoringOtherApps: true)
            }
            if !p.isVisible || p.alphaValue < 0.99 {
                p.alphaValue = Theme.Motion.reduce ? 1 : 0
                p.orderFrontRegardless()
                if wantsReplyFocus { p.makeKeyAndOrderFront(nil) }
                if !Theme.Motion.reduce {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.20
                        ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                        p.animator().alphaValue = 1
                    }
                }
            } else {
                p.orderFrontRegardless()
                if wantsReplyFocus { p.makeKeyAndOrderFront(nil) }
            }
        } else if isDoneOrErrorPeek {
            dialogueHideTask?.cancel()
            ensureDialoguePanel()
            dialoguePanel?.orderFrontRegardless()
            dialogueHideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2.2))
                guard let self, !Task.isCancelled, !self.isDialogueShowing else { return }
                self.hideDialogueWindow()
            }
        } else if dialoguePanel?.isVisible == true {
            hideDialogueWindow()
        }
    }

    private func hideDialogueWindow() {
        guard let p = dialoguePanel, p.isVisible else { return }
        if Theme.Motion.reduce {
            p.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.6, 1.0)
            p.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                if !self.isDialogueShowing {
                    p.orderOut(nil)
                    p.alphaValue = 1
                }
            }
        })
    }

    private static let topBarOrbGap: CGFloat = 10

    /// The Orb / Spotlight Search Bar window keeps its pure Spotlight height (never grows a card inside it).
    private var barHeight: CGFloat {
        state.overlay.model.decision.map { SpotlightMetrics.menuHeight(options: $0.options.count) } ?? SpotlightMetrics.height
    }

    /// The bar is at its full width: the user is typing or a prompt is up.
    private var showsBar: Bool {
        let m = state.overlay.model
        return state.spotlightExpanded || state.listening || m.confirm != nil || m.decision != nil || m.clarify != nil
    }

    private func desiredPanelSize() -> CGSize {
        let pad = SpotlightMetrics.shadowPadding
        return CGSize(
            width: SpotlightMetrics.totalWidth + pad.leading + pad.trailing,
            height: barHeight + pad.top + pad.bottom
        )
    }

    /// Keeps the Orb firmly attached near the top bar (`maxY` locked just below
    /// `visibleFrame.maxY`) while allowing the dialogue screen to extend cleanly downward.
    private func syncPanelFrameToTopBar(_ p: NSPanel) {
        let size = desiredPanelSize()
        let pad = SpotlightMetrics.shadowPadding
        let screens = NSScreen.screens
        let screen = p.screen ?? screens.first(where: { $0.frame.contains(NSPoint(x: p.frame.midX, y: p.frame.maxY - 20)) }) ?? NSScreen.main
        guard let screen else { return }
        let visible = screen.visibleFrame
        let topY = visible.maxY - Self.topBarOrbGap + pad.top
        let targetY = topY - size.height

        var targetX = p.frame.origin.x
        if showsBar {
            let minX = visible.minX - pad.leading + 8
            let maxX = visible.maxX - pad.leading - SpotlightMetrics.totalWidth - 8
            targetX = min(max(targetX, minX), max(minX, maxX))
        } else {
            let orbD = CompactTopOrbView.diameter
            let orbOffsetX = pad.leading + (SpotlightMetrics.totalWidth - orbD) * 0.5
            let minX = visible.minX - orbOffsetX + 8
            let maxX = visible.maxX - orbOffsetX - orbD - 8
            targetX = min(max(targetX, minX), max(minX, maxX))
        }

        let targetFrame = NSRect(x: targetX, y: targetY, width: size.width, height: size.height)
        if p.frame != targetFrame {
            p.setFrame(targetFrame, display: true)
            panelRestOrigin = targetFrame.origin
        }
    }

    private func scheduleHideToTopBar(delay: TimeInterval) {
        autoHideTask?.cancel()
        autoHideTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard let self, !Task.isCancelled else { return }
            guard !self.needsSpotlightVisible else { return }
            self.hidePanelToTopBar()
        }
    }

    private func hidePanelToTopBar() {
        guard let p = commandPanel, p.isVisible else { return }
        let rest = p.frame.origin
        panelRestOrigin = rest
        let finish = { [weak self, weak p] in
            guard let self, let p, !self.needsSpotlightVisible else { return }
            p.orderOut(nil)
            p.setFrameOrigin(rest)
            p.alphaValue = 1
            self.state.overlay.model.commandBoxShowing = false
        }
        if Theme.Motion.reduce {
            finish()
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.6, 1.0)
            p.animator().alphaValue = 0
            p.animator().setFrameOrigin(NSPoint(x: rest.x, y: rest.y + 12))
        }, completionHandler: {
            MainActor.assumeIsolated { finish() }
        })
    }

    private func isOrbOnlyMode() -> Bool {
        let m = state.overlay.model
        return !state.spotlightExpanded && !state.listening
            && m.confirm == nil && m.decision == nil && m.clarify == nil
    }

    private func savedOrbOrigin(for screen: NSScreen, size: CGSize) -> NSPoint {
        let d = state.defaults
        let pad = SpotlightMetrics.shadowPadding
        let visible = screen.visibleFrame
        let topY = visible.maxY - Self.topBarOrbGap + pad.top
        let anchoredY = topY - size.height
        if d.object(forKey: Self.orbOriginXKey) != nil {
            let savedX = d.double(forKey: Self.orbOriginXKey)
            return clampOriginForVisibleOrb(NSPoint(x: savedX, y: anchoredY), frameSize: size)
        }
        let centeredX = visible.midX - size.width * 0.5
        return NSPoint(x: centeredX, y: anchoredY)
    }

    private func persistOrbOrigin(_ origin: NSPoint) {
        let size = commandPanel?.frame.size ?? desiredPanelSize()
        let snapped = clampOriginForVisibleOrb(origin, frameSize: size, snapVertically: true)
        panelRestOrigin = snapped
        commandPanel?.setFrameOrigin(snapped)
        state.defaults.set(Double(snapped.x), forKey: Self.orbOriginXKey)
        state.defaults.set(Double(snapped.y), forKey: Self.orbOriginYKey)
    }

    /// Always keeps the Orb tethered near the top bar: free horizontal drag along
    /// the top bar with gentle vertical elasticity that snaps back right below the menu bar.
    private func clampOriginForVisibleOrb(_ origin: NSPoint, frameSize: CGSize, snapVertically: Bool = false) -> NSPoint {
        let pad = SpotlightMetrics.shadowPadding
        let orbD = CompactTopOrbView.diameter
        let orbOffsetX = pad.leading + (SpotlightMetrics.totalWidth - orbD) * 0.5
        let orbCenterX = origin.x + orbOffsetX + orbD * 0.5
        let screens = NSScreen.screens
        let targetScreen = screens.first { $0.frame.minX <= orbCenterX && orbCenterX <= $0.frame.maxX }
            ?? NSScreen.main
        guard let visible = targetScreen?.visibleFrame else { return origin }
        let minX = visible.minX - orbOffsetX + 8
        let maxX = visible.maxX - orbOffsetX - orbD - 8
        let topY = visible.maxY - Self.topBarOrbGap + pad.top
        let restY = topY - frameSize.height
        let clampedY = snapVertically ? restY : min(max(origin.y, restY - 26), restY + 4)
        return NSPoint(
            x: min(max(origin.x, minX), max(minX, maxX)),
            y: clampedY
        )
    }

    private func clampPanelOriginForBar(_ origin: NSPoint, size: CGSize, screen: NSScreen) -> NSPoint {
        let pad = SpotlightMetrics.shadowPadding
        let visible = screen.visibleFrame
        let barW = SpotlightMetrics.totalWidth
        let barH = SpotlightMetrics.height
        let minX = visible.minX - pad.leading + 8
        let maxX = visible.maxX - pad.leading - barW - 8
        let minY = visible.minY - pad.bottom + 8
        let maxY = visible.maxY - pad.bottom - barH - 8
        return NSPoint(
            x: min(max(origin.x, minX), max(minX, maxX)),
            y: min(max(origin.y, minY), max(minY, maxY))
        )
    }

    /// Global + local keyboard monitors so prompts and typing work seamlessly
    /// even when the user expects to click the menu and the panel isn't focused.
    private func installKeyboardMonitors() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !InjectedInput.isOurs(event.cgEvent) else { return event }
            if self.handleSpotlightKey(event, requireHover: false) { return nil }
            return event
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !InjectedInput.isOurs(event.cgEvent) else { return }
            MainActor.assumeIsolated {
                _ = self.handleSpotlightKey(event, requireHover: true)
            }
        }
    }

    private func handleSpotlightKey(_ event: NSEvent, requireHover: Bool) -> Bool {
        let model = state.overlay.model
        let overMenu = state.spotlightHovered || isPointerInsideActiveSpotlightRect()
        if requireHover && !overMenu { return false }

        // The prompt has the keyboard: arrows, 1-4, Return and Esc answer it.
        if !requireHover, model.keysTaken {
            if let key = BuddyModel.PromptKey(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
                                              modifiers: event.modifierFlags) {
                model.promptKey(key, isRepeat: event.isARepeat)
            }
            return true
        }

        // Only act on prompts when no text input is being edited, or for Escape.
        if model.decision != nil {
            if event.keyCode == 53 {  // Escape cancels
                model.flashAndAnswerDecision(nil, source: .key)
                return true
            }
            if let d = model.decision,
               event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
               let chars = event.charactersIgnoringModifiers,
               let choice = Int(chars), (1...d.options.count).contains(choice) {
                model.flashAndAnswerDecision(choice, source: .key)
                return true
            }
            return false
        }
        if model.confirm != nil {
            if event.keyCode == 53 {  // Escape cancels; Return waits until the prompt has the keyboard
                model.flashAndAnswerConfirm(false, source: .key)
                return true
            }
            return false
        }
        if model.clarify != nil {
            if event.keyCode == 53 && !(NSApp.keyWindow?.firstResponder is NSTextView) {
                model.answerClarify(nil, source: .key)
                return true
            }
            return false
        }

        // Local-only fallback: if the Spotlight window is focused/expanded or hovered
        // and the user types without clicking the text field (e.g. from Voice mode or
        // pill edge), expand into Cursor mode and capture the keystroke straight in UI.
        guard !requireHover else { return false }
        guard let panel = commandPanel, panel.isKeyWindow || state.spotlightExpanded else { return false }
        if event.keyCode == 53 {  // Escape collapses back to Orb
            if !state.draft.isEmpty {
                state.draft = ""
            } else {
                collapseSpotlight(restoreFocus: true)
            }
            return true
        }
        if NSApp.keyWindow?.firstResponder is NSTextView { return false }
        if let chars = event.characters, !chars.isEmpty,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
            state.spotlightExpanded = true
            state.draft.append(chars)
            state.requestAskFocus()
            caretToEnd()
            return true
        }
        return false
    }

    /// A field that gets the keyboard selects its text: the next letter would
    /// replace the one just captured.
    private func caretToEnd(tries: Int = 10) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in
            if let v = self?.commandPanel?.firstResponder as? NSTextView {
                v.setSelectedRange(NSRange(location: (v.string as NSString).length, length: 0))
            } else if tries > 0 {
                self?.caretToEnd(tries: tries - 1)
            }
        }
    }

    private func isPointerInsideActiveSpotlightRect() -> Bool {
        guard let p = commandPanel, p.isVisible else { return false }
        let screenPoint = NSEvent.mouseLocation
        let windowPoint = p.convertPoint(fromScreen: screenPoint)
        return activeSpotlightRect(in: p.contentView?.bounds ?? .zero).contains(windowPoint)
    }

    private func activeOrbOrBarRect(in bounds: NSRect) -> NSRect {
        let isBar = showsBar
        let pad = SpotlightMetrics.shadowPadding
        let w = isBar ? SpotlightMetrics.totalWidth : CompactTopOrbView.diameter
        let h = isBar ? SpotlightMetrics.height : CompactTopOrbView.diameter
        let cx = pad.leading + SpotlightMetrics.totalWidth * 0.5
        let topOfContent = bounds.maxY - pad.top
        let cy = topOfContent - SpotlightMetrics.height * 0.5
        let below = isBar ? barHeight - SpotlightMetrics.height : 0  // the choice menu's rows
        return NSRect(x: cx - w * 0.5 - 4, y: cy - h * 0.5 - 4 - below, width: w + 8, height: h + 8 + below)
    }

    private func activeSpotlightRects(in bounds: NSRect) -> [NSRect] {
        [activeOrbOrBarRect(in: bounds)]
    }

    private func activeSpotlightRect(in bounds: NSRect) -> NSRect {
        activeOrbOrBarRect(in: bounds)
    }

    func commandView(on screen: NSScreen) -> PopoverView {
        PopoverView(state: state, openSettings: { [weak self] in self?.show("settings") },
                    openHistory: { [weak self] in self?.show("history") },
                    maximumHeight: CommandBox.maxHeight(visibleFrame: screen.visibleFrame),
                    includeShadowPadding: true)
    }

    /// Watches the shown popover's window; AppKit can move or grow it after
    /// it opens (the opening animation, content that grows).
    private var popoverWatch: [NSObjectProtocol] = []

    func popoverDidShow(_ notification: Notification) {
        guard let w = popover.contentViewController?.view.window else { return }
        let check: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.keepPopoverOnScreen() }
        }
        popoverWatch = [NSWindow.didResizeNotification, NSWindow.didMoveNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: w, queue: .main, using: check)
        }
        keepPopoverOnScreen()
    }

    func popoverDidClose(_ notification: Notification) {
        popoverWatch.forEach(NotificationCenter.default.removeObserver)
        popoverWatch = []
    }

    /// The popover's content (the box under its arrow) must lie inside the
    /// visible frame of its screen; otherwise it gives way to the floating
    /// window there, which is always placed inside it.
    func keepPopoverOnScreen() {
        guard popover.isShown, let v = popover.contentViewController?.view, let w = v.window,
              let screen = w.screen ?? statusItem?.button?.window?.screen else { return }
        let content = w.convertToScreen(v.convert(v.bounds, to: nil))
        if CommandBox.fits(content, in: screen.visibleFrame) { return }
        popover.performClose(nil)
        showCommandPanel(on: screen)
    }

    /// macOS acts on this shortcut itself: an input-source shortcut
    /// (symbolic hotkeys 60 and 61) with more than one keyboard input source.
    func systemHolds(_ s: Shortcut) -> Bool {
        SystemShortcuts.holds(s, symbolicHotKeys: AppState.symbolicHotKeys, keyboardSources: AppState.keyboardSources)
    }

    var commandBoxPresentation: CommandBox.Presentation {
        guard let b = statusItem?.button, let w = b.window else { return .floating }
        let frame = w.convertToScreen(b.convert(b.bounds, to: nil))
        let screen = w.screen
        let notch = screen.flatMap { CommandBox.notch(leftArea: $0.auxiliaryTopLeftArea, rightArea: $0.auxiliaryTopRightArea) }
        return CommandBox.presentation(button: frame, visible: w.occlusionState.contains(.visible),
                                       screen: screen?.frame, notch: notch)
    }

    /// Keeps the floating window inside its screen's visible frame as its
    /// content grows (an NSWindow grows up from its bottom edge); removed
    /// when the window closes.
    private var panelWatch: [NSObjectProtocol] = []

    /// Creates (if needed) the borderless always-on-top Spotlight panel.
    /// Does not force itself visible while idle; `bringPanelToFront` / visibility observer
    /// shows it on key press or active agent state and auto-hides it back to the top bar.
    func ensureFloatingPanel(on screen: NSScreen? = nil) {
        popover.performClose(nil)
        if commandPanel != nil {
            return
        }
        let screens = NSScreen.screens
        let pointer = CommandBox.visibleFrame(at: NSEvent.mouseLocation, screens: screens.map { ($0.frame, $0.visibleFrame) })
        guard let screen = screen ?? screens.first(where: { $0.visibleFrame == pointer }) ?? NSScreen.main else { return }
        let host = NSHostingController(rootView: commandView(on: screen))
        host.sizingOptions = [.preferredContentSize]
        let pad = SpotlightMetrics.shadowPadding
        let size = CGSize(
            width: SpotlightMetrics.totalWidth + pad.leading + pad.trailing,
            height: SpotlightMetrics.height + pad.top + pad.bottom
        )
        let container = SpotlightHitTestView(frame: NSRect(origin: .zero, size: size))
        host.view.frame = container.bounds
        host.view.autoresizingMask = [.width, .height]
        container.addSubview(host.view)

        let p = SpotlightPanel(contentRect: NSRect(origin: .zero, size: size),
                               styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        p.model = state.overlay.model
        p.contentView = container
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityLabel("Colleo")
        p.isOrbShowing = { [weak self] in self?.isOrbOnlyMode() ?? false }
        p.activeRectProvider = { [weak self, weak container] in
            guard let self, let container else { return .zero }
            return self.activeSpotlightRect(in: container.bounds)
        }
        p.onOrbClick = { [weak self] in
            guard let self else { return }
            withAnimation(SpotlightMotion.morph) {
                self.state.orbDialogueOpen.toggle()
            }
        }
        p.onDragEnd = { [weak self] origin in self?.persistOrbOrigin(origin) }
        p.clampOriginForOrb = { [weak self] origin, frame in
            guard let self else { return origin }
            return self.clampOriginForVisibleOrb(origin, frameSize: frame.size)
        }
        container.activeRectsProvider = { [weak self, weak container] in
            guard let self, let container else { return [] }
            return self.activeSpotlightRects(in: container.bounds)
        }
        let origin = savedOrbOrigin(for: screen, size: size)
        panelRestOrigin = origin
        p.setFrameOrigin(origin)
        stopPanelWatch()
        let center = NotificationCenter.default
        panelWatch = [
            center.addObserver(forName: NSWindow.didResizeNotification, object: p, queue: .main) { [weak self, weak p] _ in
                MainActor.assumeIsolated {
                    guard let self, let p, let s = p.screen ?? NSScreen.main else { return }
                    let inside = self.isOrbOnlyMode()
                        ? self.clampOriginForVisibleOrb(p.frame.origin, frameSize: p.frame.size)
                        : self.clampPanelOriginForBar(p.frame.origin, size: p.frame.size, screen: s)
                    if inside != p.frame.origin { p.setFrameOrigin(inside) }
                }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: p, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Never lock focus: clicking outside compacts & auto-hides to top bar when idle.
                    if self.state.spotlightExpanded && !self.state.listening && !self.state.live
                        && self.state.overlay.model.confirm == nil && self.state.overlay.model.decision == nil
                        && self.state.overlay.model.clarify == nil {
                        self.state.spotlightExpanded = false
                        self.scheduleHideToTopBar(delay: 0.08)
                    }
                }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: p, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, (note.object as? NSWindow) === self.commandPanel else { return }
                    self.state.overlay.model.commandBoxShowing = false
                    self.stopPanelWatch()
                }
            },
        ]
        commandPanel = p
    }

    func showCommandPanel(on screen: NSScreen? = nil) {
        ensureFloatingPanel(on: screen)
    }

    func stopPanelWatch() {
        panelWatch.forEach(NotificationCenter.default.removeObserver)
        panelWatch = []
    }

    /// Talk (hold), open the command box, and the optional extra stop
    /// shortcut, from Settings. Esc twice is separate (the input tap) and always on.
    func registerShortcuts() {
        hotkey = nil
        stopHotkey = nil
        openHotkey = nil
        var taken: [String] = []
        let talk = state.companion.talk
        refreshIndicator()  // the tooltip names the chosen talk shortcut
        let h = Hotkey(id: 1, keyCode: UInt32(talk.keyCode), modifiers: talk.carbonModifiers,
                       down: { [weak self] in self?.state.startListening() },
                       up: { [weak self] in self?.state.stopListening() })
        if h.registered { hotkey = h } else { taken.append(talk.display) }
        if let stop = state.companion.stop {
            let s = Hotkey(id: 2, keyCode: UInt32(stop.keyCode), modifiers: stop.carbonModifiers,
                           down: { [weak self] in self?.state.stop() }, up: {})
            if s.registered { stopHotkey = s } else { taken.append(stop.display) }
        }
        // The open shortcut: refused when it is the talk or stop shortcut, or
        // one macOS holds itself; said so in Settings and onboarding.
        let c = state.companion
        var openProblem = CommandBox.openShortcutProblem(open: c.open, talk: c.talk, stop: c.stop,
                                                         systemHeld: c.open.map(systemHolds) ?? false)
        if let open = c.open, openProblem == nil {
            let o = Hotkey(id: 3, keyCode: UInt32(open.keyCode), modifiers: open.carbonModifiers,
                           down: { [weak self] in self?.openCommandBox() }, up: {})
            if o.registered {
                openHotkey = o
            } else {
                openProblem = CommandBox.openShortcutProblem(open: open, talk: c.talk, stop: c.stop,
                                                             systemHeld: false, registered: false)
            }
        }
        state.openShortcutNote = openProblem
        walkieHotkey = nil
        if let walkie = c.walkie {
            let w = Hotkey(id: 4, keyCode: UInt32(walkie.keyCode), modifiers: walkie.carbonModifiers,
                           down: { [weak self] in self?.state.team.startWalkie() },
                           up: { [weak self] in self?.state.team.stopWalkie() })
            if w.registered { walkieHotkey = w } else { taken.append(walkie.display) }
        }
        callHotkey = nil
        if let call = c.call {
            let q = Hotkey(id: 5, keyCode: UInt32(call.keyCode), modifiers: call.carbonModifiers,
                           down: { [weak self] in self?.state.toggleCall() }, up: {})
            if q.registered { callHotkey = q } else { taken.append(call.display) }
        }
        let held = systemHolds(talk)
        state.shortcutNote = !taken.isEmpty
            ? "\(taken.joined(separator: " and ")) is already used by another app. Pick another shortcut."
            : (held ? SystemShortcuts.note(talk) : nil)
    }

    func applicationWillTerminate(_ n: Notification) {
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let m = globalKeyMonitor { NSEvent.removeMonitor(m); globalKeyMonitor = nil }
        state.session?.close()
        state.cancelChatGPTSignIn?()  // a `codex login` still waiting stops with the app
        state.cancelAntigravitySignIn?()  // an `agy login` still waiting stops with the app
        state.brain.stop()  // only stops a brain this app started
        SecureFieldMask.restoreManualAccessibility()  // Electron apps and browsers go back as they were
    }

    /// Compact top menu-bar item: always ONE single dot, never widens with text.
    func refreshIndicator() {
        guard let item = statusItem, let b = item.button else { return }
        let activity = state.menuBarActivity
        let autoMode = !state.confirmRisky
        b.image = StatusIcon.image(running: activity.isActive, autoMode: autoMode)
        item.length = NSStatusItem.squareLength
        b.title = ""
        b.imagePosition = .imageOnly
        let modeName = autoMode ? "Auto mode" : "Permission mode"
        let label = activity.displayLabel
        let word = label == .idle ? "" : ", \(label.word)"
        let typeHint = state.workingOpenShortcut.map { " Press \($0.display) to type," } ?? ""
        if state.status == .connected {
            b.toolTip = tr("Colleo · \(modeName) — \(state.sendingText).\(typeHint) hold \(state.companion.talk.display) to talk. Right-click for the menu.")
            b.setAccessibilityLabel("Colleo, \(modeName)\(word). \(state.sendingText)")
        } else {
            b.toolTip = tr("Colleo · \(modeName).\(typeHint) hold \(state.companion.talk.display) to talk. Right-click for the menu.")
            b.setAccessibilityLabel("Colleo, \(modeName)\(word)")
        }
    }

    @objc func togglePopover() {
        guard let b = statusItem?.button else { return }
        if let e = NSApp.currentEvent, e.type == .rightMouseUp || e.modifierFlags.contains(.control) {
            popover.performClose(nil)
            statusMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
            return
        }
        // Always expand the top-bar dot into the draggable 54×54 Orb (or tuck it back).
        if let p = commandPanel, p.isVisible {
            if state.spotlightExpanded {
                collapseSpotlight(restoreFocus: true)
            } else {
                hidePanelToTopBar()
            }
        } else {
            showFloatingOrb()
        }
    }

    /// One line of the menu-bar menu.
    struct MenuLine: Equatable {
        enum Does: String { case finishSetup, answer, pause, resume, installUpdate, ask, call, team, settings, quit }
        var title: String
        var does: Does
    }

    /// What the menu offers: first the one thing that matters now, if there is
    /// one, then always the same five. Everything else lives in Settings, the
    /// search bar or the dashboard.
    static func menuLines(setUp: Bool, question: String?, running: Bool, paused: Bool, update: String?, inCall: Bool = false) -> [MenuLine] {
        var first: MenuLine?
        if !setUp { first = MenuLine(title: "Finish setting up…", does: .finishSetup) }
        else if let who = question { first = MenuLine(title: "Answer \(who)…", does: .answer) }
        else if paused { first = MenuLine(title: "Resume", does: .resume) }
        else if running { first = MenuLine(title: "Pause", does: .pause) }
        else if let update { first = MenuLine(title: update, does: .installUpdate) }
        return (first.map { [$0] } ?? []) + [
            MenuLine(title: "Ask Colleo…", does: .ask),
            MenuLine(title: inCall ? "Hang up" : "Start a call", does: .call), MenuLine(title: "Your team…", does: .team),
            MenuLine(title: "Settings…", does: .settings), MenuLine(title: "Quit Colleo", does: .quit),
        ]
    }

    /// Right-click (or Control-click) on the menu-bar dot.
    func statusMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        var ready: String?
        if let u = updates, case .ready = u.phase { ready = u.menuTitle }
        let lines = Self.menuLines(setUp: state.onboarded, question: state.team.pendingAsk.map { state.team.name($0.who) },
                                   running: state.current?.state == "active", paused: state.runState.paused, update: ready, inCall: state.inCall)
        for l in lines {
            let i = NSMenuItem(title: tr(l.title), action: #selector(menuChosen(_:)), keyEquivalent: l.does == .settings ? "," : l.does == .quit ? "q" : "")
            i.target = self
            i.representedObject = l.does.rawValue
            m.addItem(i)
            if lines.count == 6, l == lines[0] { m.addItem(.separator()) }
        }
        return m
    }

    @objc func menuChosen(_ item: NSMenuItem) {
        switch (item.representedObject as? String).flatMap(MenuLine.Does.init) {
        case .finishSetup: show("onboarding")
        case .answer: if let a = state.team.pendingAsk { state.team.answer(a) }
        case .pause: state.pauseTask()
        case .resume: state.resumeTask()
        case .installUpdate: updates?.menuAction()
        case .ask: focusSpotlightForTyping()
        case .call: state.toggleCall()
        case .team: state.team.open("dashboard")
        case .settings: show("settings")
        case .quit: NSApp.terminate(nil)
        case nil: break
        }
    }

    func openTeamSettings() {
        windows["settings"]?.close()
        windows["settings"] = nil
        show("settings", pane: .colleagues)
    }

    /// Opens an additional independent Spotlight search bar window on top of other apps.
    @objc func openNewWindow() {
        let screens = NSScreen.screens
        guard let screen = NSScreen.main ?? screens.first else { return }
        let pad = SpotlightMetrics.shadowPadding
        let size = CGSize(
            width: SpotlightMetrics.totalWidth + pad.leading + pad.trailing,
            height: SpotlightMetrics.height + pad.top + pad.bottom
        )
        let view = PopoverView(
            state: state,
            openSettings: { [weak self] in self?.show("settings") },
            openHistory: { [weak self] in self?.show("history") },
            maximumHeight: CommandBox.maxHeight(visibleFrame: screen.visibleFrame),
            initialExpanded: true,
            includeShadowPadding: true
        )
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        let p = SpotlightPanel(contentRect: NSRect(origin: .zero, size: size),
                               styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        p.model = state.overlay.model
        p.contentViewController = host
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityLabel("Colleo bar")

        let offset = CGFloat(extraTaskWindows.count + 1) * 70.0
        let visible = screen.visibleFrame
        let x = visible.midX - size.width * 0.5
        let y = max(visible.minY + 40, visible.maxY - size.height - 96 - offset)
        p.setFrameOrigin(NSPoint(x: x, y: y))

        extraTaskWindows.append(p)
        let id = ObjectIdentifier(p)
        extraWindowWatch[id] = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: p, queue: .main
        ) { [weak self, weak p] _ in
            MainActor.assumeIsolated {
                guard let self, let p else { return }
                if let tok = self.extraWindowWatch.removeValue(forKey: ObjectIdentifier(p)) {
                    NotificationCenter.default.removeObserver(tok)
                }
                self.extraTaskWindows.removeAll { $0 === p }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        p.orderFrontRegardless()
        p.makeKeyAndOrderFront(nil)
    }

    /// The app menu's update item follows the update phase (title, progress, enabled).
    func refreshUpdateItem() {
        guard let u = updates else { return }
        updateItem.title = tr(u.menuTitle)
        updateItem.isEnabled = u.menuEnabled
        state.updateLine = AppState.UpdateLine(title: u.menuTitle, enabled: u.menuEnabled, back: u.installer.rollbackVersion)
    }

    /// The chat opens next to the dashboard, on the side with room for it.
    static func place(_ w: NSWindow, beside d: NSWindow?) {
        guard let d, d.isVisible, let area = d.screen?.visibleFrame else { return }
        let f = d.frame, s = w.frame.size
        let x = f.maxX + 12 + s.width <= area.maxX ? f.maxX + 12 : f.minX - 12 - s.width >= area.minX ? f.minX - 12 - s.width : area.maxX - s.width - 12
        w.setFrameOrigin(NSPoint(x: x, y: max(area.minY, f.maxY - s.height)))
    }

    func show(_ name: String, pane: SettingsView.Pane = .general) {
        popover.performClose(nil)
        if let w = windows[name] {
            NSApp.activate(ignoringOtherApps: true)
            w.orderFrontRegardless()
            w.makeKeyAndOrderFront(nil)
            return
        }
        let w = AppWindows.make(name, state: state, pane: pane) { [weak self] in
            self?.windows[name]?.close()
            if name != "disclosure" { self?.state.connect() }  // accepting connects by itself
        }
        w.isReleasedWhenClosed = false
        w.center()
        if name == "chat" { Self.place(w, beside: windows["dashboard"]) }
        windows[name] = w
        NSApp.activate(ignoringOtherApps: true)
        w.orderFrontRegardless()
        w.makeKeyAndOrderFront(nil)
    }
}

enum AppWindows {
    static func make(_ name: String, state: AppState, pane: SettingsView.Pane = .general, onboardingDone: @escaping () -> Void = {}) -> NSWindow {
        let view: AnyView
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        var title = "Colleo"
        switch name {
        case "onboarding":
            // A first run picks up where it left off (a relaunch for Screen
            // Recording); Run onboarding again starts from the agent page.
            let flow = state.onboarded ? OnboardingFlow()
                : OnboardingFlow.resume(saved: state.onboardingResumeStep,
                                        .init(consentCovered: state.disclosureAccepted,
                                              permissionsGranted: PermissionsModel.allGranted))
            view = AnyView(OnboardingView(state: state, flow: flow, finish: onboardingDone))
            style.insert(.fullSizeContentView)
        case "settings":
            view = AnyView(SettingsView(state: state, initialPane: pane))
            title = "Settings"
            style.insert(.fullSizeContentView)
        case "dashboard":
            view = AnyView(DashboardView(team: state.team, openSettings: { (NSApp.delegate as? AppDelegate)?.openTeamSettings() }).exactPlaces())
            title = "Dashboard"
            style.formUnion([.fullSizeContentView, .resizable])
        case "chat":
            view = AnyView(TeamChat(team: state.team))
            title = "Team chat"
            style.formUnion([.fullSizeContentView, .resizable])
        case "meeting":
            view = AnyView(MeetingView(team: state.team).exactPlaces())
            title = "Meeting"
            style.formUnion([.fullSizeContentView, .resizable])
        case "history":
            view = AnyView(HistoryView(state: state))
            title = "History"
            style.insert(.fullSizeContentView)
        case "disclosure":
            view = AnyView(DisclosureView(state: state, done: onboardingDone))
            title = "What Colleo sends"
        default:
            view = AnyView(PopoverView(state: state).background(.regularMaterial))
        }
        let host = NSHostingController(rootView: view)
        let w = name == "dashboard" ? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1240, height: 780), styleMask: style, backing: .buffered, defer: false) : NSWindow(contentViewController: host)
        if name == "dashboard" {
            w.contentView = QuietPointerHost(rootView: view)
            w.isReleasedWhenClosed = false
        }
        w.styleMask = style
        w.title = tr(title)
        if name == "onboarding" {
            // The page runs under the title bar: without this the window is higher than the page.
            host.sizingOptions = []
            w.setContentSize(OnboardingView.size)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
        }
        if name == "dashboard" || name == "meeting" || name == "chat" {
            w.isOpaque = false
            w.backgroundColor = .clear
            w.setContentSize(name == "dashboard" ? NSSize(width: 1240, height: 780) : name == "chat" ? NSSize(width: 380, height: 640) : NSSize(width: 980, height: 600))
        }
        if ["settings", "history", "dashboard", "meeting", "chat"].contains(name) {
            // Quiet chrome like the mock: no visible title, content runs under the bar.
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
        }
        return w
    }
}

/// Compact single-dot menu-bar icon:
/// - Active/running: crisp emerald filled dot
/// - Auto mode (idle): solid monochrome template dot
/// - Permission mode (idle): hollow ring template dot
enum StatusIcon {
    static func image(running: Bool, autoMode: Bool = false) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: true) { _ in
            // The marble from the icon: green while it works, solid in Auto mode, a ring when it asks first.
            let ball = NSBezierPath(ovalIn: NSRect(x: 2.2, y: 2.2, width: 13.6, height: 13.6))
            for x in [6.3, 9.7] {  // two eyes, cut out or drawn
                ball.append(NSBezierPath(roundedRect: NSRect(x: x, y: 6, width: 2, height: 4.4), xRadius: 1, yRadius: 1))
            }
            ball.windingRule = .evenOdd
            if running {
                NSColor(srgbRed: 0.08, green: 0.66, blue: 0.43, alpha: 1).setFill()
                ball.fill()
            } else if autoMode {
                NSColor.black.setFill()
                ball.fill()
            } else {
                NSColor.black.set()
                let ring = NSBezierPath(ovalIn: NSRect(x: 3, y: 3, width: 12, height: 12))
                ring.lineWidth = 1.6
                ring.stroke()
                for x in [6.3, 9.7] { NSBezierPath(roundedRect: NSRect(x: x, y: 6, width: 2, height: 4.4), xRadius: 1, yRadius: 1).fill() }
            }
            return true
        }
        img.isTemplate = !running
        return img
    }
}

/// Global hotkey with press and release (push to talk), via Carbon.
final class Hotkey {
    var ref: EventHotKeyRef?
    var handler: EventHandlerRef?
    let id: UInt32
    let down: () -> Void
    let up: () -> Void
    /// False when another app already registered the same shortcut.
    private(set) var registered = false

    init(id: UInt32, keyCode: UInt32, modifiers: UInt32, down: @escaping () -> Void, up: @escaping () -> Void) {
        self.id = id
        self.down = down
        self.up = up
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, data in
            guard let data, let event else { return OSStatus(eventNotHandledErr) }
            let hk = Unmanaged<Hotkey>.fromOpaque(data).takeUnretainedValue()
            var hid = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hid)
            // Each shortcut has its own handler: pass the others' events on.
            guard hid.id == hk.id else { return OSStatus(eventNotHandledErr) }
            if GetEventKind(event) == UInt32(kEventHotKeyPressed) { hk.down() } else { hk.up() }
            return noErr
        }, 2, &types, me, &handler)
        let status = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: OSType(0x4646_4C4C), id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        registered = status == noErr
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}

// MARK: - Entry

let argv = CommandLine.arguments
Language.start()
// Colleo's WebKit browser comes with the app; every program started from here finds it.
setenv("COLLEO_WEBKIT", Bundle.main.bundlePath + "/Contents/Helpers/Colleo Browser.app/Contents/MacOS/colleo-webkit", 0)
let app = NSApplication.shared
if let i = argv.firstIndex(of: "--render-onboarding"), i + 1 < argv.count {
    exit(MainActor.assumeIsolated { OnboardingRender.run(to: argv[i + 1]) } ? 0 : 1)
} else if let i = argv.firstIndex(of: "--render-settings"), i + 1 < argv.count {
    exit(MainActor.assumeIsolated { SettingsRender.run(to: argv[i + 1]) } ? 0 : 1)
} else if let i = argv.firstIndex(of: "--shot"), i + 1 < argv.count {
    Shots.run(name: argv[i + 1], argv: argv)
} else if let i = argv.firstIndex(of: "--self-test"), i + 1 < argv.count {
    SelfTest.run(outDir: argv[i + 1])
} else {
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
