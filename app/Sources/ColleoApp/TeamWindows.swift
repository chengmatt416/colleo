import AppKit
import Combine
import ColleoClient
import ColleoCore
import SwiftUI

/// The connected displays and what the user set each aside for.
final class ScreenModel: ObservableObject {
    struct Info: Identifiable, Equatable {
        var id: UInt32
        var key: String
        var name: String
        var frame: CGRect  // AppKit points
        var isPad: Bool { ScreenPlan.Display.isPad(named: name) }
    }

    static let key = "screenRoles"
    private let defaults: UserDefaults
    @Published private(set) var displays: [Info] = []
    @Published private(set) var plan = ScreenPlan([], chosen: [:])
    @Published private(set) var chosen: [String: ScreenRole]
    private var watch: NSObjectProtocol?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        chosen = ((defaults.dictionary(forKey: Self.key) as? [String: String]) ?? [:]).compactMapValues(ScreenRole.init)
    }

    func start() {
        refresh()
        watch = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        show(NSScreen.screens.compactMap { s in
            guard let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { return nil }
            let key = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? "\(id)"
            return Info(id: id, key: key, name: s.localizedName, frame: s.frame)
        })
    }

    func show(_ list: [Info]) {
        displays = list
        replan()
    }

    func set(_ role: ScreenRole, for key: String) {
        // On an iPad "shared" is a choice too, else it would get the iPad app again.
        chosen[key] = role == .none && displays.first { $0.key == key }?.isPad != true ? nil : role
        defaults.set(chosen.mapValues(\.rawValue), forKey: Self.key)
        replan()
    }

    private func replan() {
        let main = CGMainDisplayID()
        let next = ScreenPlan(displays.map { .init(id: $0.id, key: $0.key, isMain: $0.id == main, isPad: $0.isPad) }, chosen: chosen)
        Displays.reserved = next.reserved
        Displays.shared = next.shared
        if next != plan { plan = next }
    }

    func role(_ d: Info) -> ScreenRole { chosen[d.key] ?? (d.isPad ? .control : .none) }

    /// Where notes, the island, previews and agents' windows go.
    var shared: NSScreen? { plan.shared.flatMap(Displays.screen(for:)) ?? NSScreen.main ?? NSScreen.screens.first }
    func screens(_ role: ScreenRole) -> [NSScreen] { displays.filter { plan.role($0.id) == role }.compactMap { Displays.screen(for: $0.id) } }
    func isMine(_ s: NSScreen?) -> Bool { s.map { s in screens(.mine).contains { $0 === s || $0.frame == s.frame } } ?? false }
}

// MARK: - Windows of the team

/// A borderless window that shows something over other apps.
private func floating(_ label: String, level: NSWindow.Level, clicks: Bool, types: Bool = false) -> NSPanel {
    let p = (types ? TypingPanel.self : NSPanel.self).init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = false
    if !clicks { p.ignoresMouseEvents = true }  // set only then: else empty pixels stop letting clicks through
    p.level = level
    p.hidesOnDeactivate = false
    p.isReleasedWhenClosed = false
    p.becomesKeyOnlyIfNeeded = true
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
    p.setAccessibilityLabel(label)
    return p
}

/// A floating panel a message can be typed in, without bringing Colleo forward.
private final class TypingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// A screen the user set aside: a plain window that fills it and takes typing.
private final class FilledWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class TeamWindows {
    private let state: AppState
    private let team: TeamModel
    private let screens: ScreenModel
    private var watch: Set<AnyCancellable> = []
    private var island: NSPanel?
    private var islandNotch: CGFloat = -1
    private var walkie: NSPanel?
    private var bubbles: NSPanel?
    private var frames: [NSPanel] = []
    private var previews: [String: DeskPreview] = [:]
    private var filled: [String: NSWindow] = [:]
    var openSettings: () -> Void = {}

    init(state: AppState) {
        self.state = state
        team = state.team
        screens = state.screens
        let soon = { [weak self] in MainActor.assumeIsolated { self?.update() } }
        team.objectWillChange.receive(on: DispatchQueue.main).sink { _ in soon() }.store(in: &watch)
        screens.objectWillChange.receive(on: DispatchQueue.main).sink { _ in soon() }.store(in: &watch)
        state.$runState.map { _ in () }.merge(with: state.$agentPID.map { _ in () }).receive(on: DispatchQueue.main).sink { soon() }.store(in: &watch)
    }

    func update() {
        updateIsland()
        updateWalkie()
        updateBubbles()
        updateFrame()
        updatePreviews()
        updateFilled()
    }

    /// The notch's width on this screen; 0 without one.
    static func notch(_ s: NSScreen) -> CGFloat {
        guard s.safeAreaInsets.top > 0, let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea else { return 0 }
        return max(0, r.minX - l.maxX)
    }

    private func updateIsland() {
        guard team.showIsland, team.followed != nil, let s = screens.shared else { island?.orderOut(nil); return }
        let notch = Self.notch(s), bar = notch > 0 ? s.safeAreaInsets.top : 27
        let p = island ?? floating("Colleo project", level: NSWindow.Level(NSWindow.Level.mainMenu.rawValue + 3), clicks: true)
        island = p
        if islandNotch != notch {
            islandNotch = notch
            p.contentView = NSHostingView(rootView: IslandView(team: team, notch: notch, bar: bar))
        }
        let size = IslandView.room
        let frame = CGRect(x: s.frame.midX - size.width / 2, y: s.frame.maxY - size.height, width: size.width, height: size.height)
        if p.frame != frame { p.setFrame(frame, display: true) }
        if !p.isVisible { p.orderFrontRegardless() }
    }

    private func updateWalkie() {
        guard team.walkie != nil, let s = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? screens.shared else { walkie?.orderOut(nil); return }
        let p = walkie ?? floating("Walkie-talkie", level: .statusBar, clicks: false)
        if walkie == nil { p.contentView = NSHostingView(rootView: WalkieView(team: team, overlayModel: state.overlay.model)) }
        walkie = p
        guard let size = p.contentView?.fittingSize, size.width > 80 else { return }
        let a = s.visibleFrame
        p.setFrame(CGRect(x: a.midX - size.width / 2, y: a.maxY - size.height - 44, width: size.width, height: size.height), display: true)
        if !p.isVisible { p.orderFrontRegardless() }
    }

    /// Bottom left: the previews have the right side, the note and the island the top.
    private func updateBubbles() {
        guard !team.bubbles.isEmpty, let s = screens.shared else { bubbles?.orderOut(nil); return }
        let p = bubbles ?? floating("Messages from your team", level: .statusBar, clicks: true, types: true)
        if bubbles == nil {
            let host = NSHostingView(rootView: BubblesView(team: team))
            host.sizingOptions = [.intrinsicContentSize]
            p.contentView = host
            bubbles = p
        }
        guard let size = p.contentView?.fittingSize, size.width > 80 else { return }
        let a = s.visibleFrame
        p.setFrame(CGRect(x: a.minX, y: a.minY, width: size.width, height: min(size.height, a.height)), display: true)
        if !p.isVisible { p.orderFrontRegardless() }
        // Again once an answer field has opened and made it taller.
        DispatchQueue.main.async { [weak p] in
            guard let p, let n = p.contentView?.fittingSize, abs(n.height - p.frame.height) > 1 else { return }
            p.setFrame(CGRect(x: p.frame.minX, y: p.frame.minY, width: n.width, height: n.height), display: true)
        }
    }

    /// Who has the screen while Colleo or a colleague uses the real pointer.
    private func updateFrame() {
        frames.forEach { $0.orderOut(nil) }
        frames = []
        guard state.runState.takeover else { return }
        let who = team.colleague(team.now?.screen)
        for s in NSScreen.screens where !Displays.reserved.contains(Self.id(s)) {
            let p = floating("Screen in use", level: .statusBar, clicks: false)
            p.contentView = NSHostingView(rootView: ScreenFrameView(who: who, paused: state.runState.paused))
            p.setFrame(s.frame, display: true)
            p.orderFrontRegardless()
            frames.append(p)
        }
    }

    static func id(_ s: NSScreen) -> UInt32 { (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }

    /// One live preview per colleague in an app; on the wall when there is one.
    private func updatePreviews() {
        let shown = state.showPreview && screens.screens(.wall).isEmpty ? team.desks.filter { $0.pid != nil && !$0.hidden } : []
        for (id, p) in previews where !shown.contains(where: { $0.id == id && $0 === p.desk }) {
            p.close()
            previews[id] = nil
        }
        for (i, d) in shown.enumerated() {
            let p = previews[d.id] ?? DeskPreview(desk: d, team: team)
            previews[d.id] = p
            // The main preview keeps the corner.
            p.place(slot: i + (state.agentPID != nil ? 1 : 0), on: screens.shared)
        }
    }

    private func updateFilled() {
        var wanted: [String: (NSScreen, AnyView)] = [:]
        for s in screens.screens(.dashboard) { wanted["d\(Self.id(s))"] = (s, AnyView(DashboardView(team: team, openSettings: openSettings, withChat: true).exactPlaces())) }
        for s in screens.screens(.wall) { wanted["w\(Self.id(s))"] = (s, AnyView(WallView(team: team, state: state))) }
        for s in screens.screens(.control) { wanted["c\(Self.id(s))"] = (s, AnyView(ControlCenterView(team: team))) }
        for (k, w) in filled where wanted[k] == nil {
            w.orderOut(nil)
            w.contentView = nil
            filled[k] = nil
        }
        for (k, (s, view)) in wanted {
            if let w = filled[k] {
                if w.frame != s.visibleFrame { w.setFrame(s.visibleFrame, display: true) }
                continue
            }
            let w = FilledWindow(contentRect: s.visibleFrame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.isOpaque = false
            w.backgroundColor = .clear
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            w.contentView = k.hasPrefix("d") ? QuietPointerHost(rootView: view) : NSHostingView(rootView: view)
            w.setFrame(s.visibleFrame, display: true)
            w.orderFrontRegardless()
            filled[k] = w
        }
    }

    /// The dashboard's own screen, brought forward; false when there is none.
    func focusDashboardScreen() -> Bool {
        guard let w = filled.first(where: { $0.key.hasPrefix("d") })?.value else { return false }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        return true
    }
}

/// The soft lockdown: a frame in the colleague's colour, and how to stop it.
struct ScreenFrameView: View {
    var who: TeamColleague?
    var paused = false

    var body: some View {
        let tint = who.map { ColleagueOrb.tint($0.color) } ?? Theme.Palette.canopy
        ZStack(alignment: .bottom) {
            Rectangle().strokeBorder(tint.opacity(paused ? 0.35 : 0.9), lineWidth: 5)
            HStack(spacing: 10) {
                if let who { ColleagueOrb(color: who.color, size: 26, mood: paused ? .calm : .thinking) }
                Text(paused ? "Paused. The mouse is yours." : "\(who?.name ?? "Colleo") is using your screen. Touch the mouse to pause.")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.Palette.ink)
            }
            .padding(.horizontal, 18).frame(height: 44)
            .spotlightGlass(Capsule(), emphasized: true)
            .padding(.bottom, 26)
        }
        .ignoresSafeArea()
    }
}

/// A colleague's live window in the corner; a click makes it large.
@MainActor
final class DeskPreview {
    let desk: TeamModel.Desk
    private let team: TeamModel
    private let feed = PiPFeed()
    private let panel: NSPanel
    private var expanded = false
    private var slot = 0
    private var screen: NSScreen?

    init(desk: TeamModel.Desk, team: TeamModel) {
        self.desk = desk
        self.team = team
        panel = floating("\(team.name(desk.id)) at work", level: .floating, clicks: true)
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.contentView = NSHostingView(rootView: DeskCard(desk: desk, team: team, feed: feed, expanded: { [weak self] in self?.expanded ?? false },
                                                            expand: { [weak self] in self?.toggle() }))
    }

    func place(slot: Int, on s: NSScreen?) {
        if let pid = desk.pid { feed.show(pid: pid) }
        guard !panel.isVisible || slot != self.slot || s?.frame != screen?.frame else { return }
        self.slot = slot
        screen = s
        layout()
        panel.orderFrontRegardless()
    }

    private func layout() {
        guard let a = screen?.visibleFrame else { return }
        let size = PiPWindow.size(expanded: expanded, window: feed.window, screen: a)
        let small = PiPWindow.small, columns = max(1, Int((a.width - 18) / (small.width + 14)))
        let x = a.maxX - 18 - small.width - CGFloat(slot % columns) * (small.width + 14)
        let y = a.minY + 18 + CGFloat(slot / columns) * (small.height + 14)
        panel.setFrame(expanded ? CGRect(x: a.midX - size.width / 2, y: a.midY - size.height / 2, width: size.width, height: size.height)
            : CGRect(origin: CGPoint(x: x, y: y), size: small), display: true, animate: panel.isVisible && !Theme.Motion.reduce)
    }

    private func toggle() {
        expanded.toggle()
        feed.large = expanded
        layout()
        desk.objectWillChange.send()
    }

    func close() {
        feed.stop()
        panel.orderOut(nil)
    }
}

private struct DeskCard: View {
    @ObservedObject var desk: TeamModel.Desk
    @ObservedObject var team: TeamModel
    @ObservedObject var feed: PiPFeed
    let expanded: () -> Bool
    let expand: () -> Void

    var body: some View {
        GeometryReader { g in
            PiPSurfaceCardView(surface: Self.snapshot(desk, team, feed), cardSize: g.size, feed: feed, expanded: expanded(), handsOn: desk.handsOn,
                               onPauseToggle: { desk.session.run.paused ? desk.session.resumeTask() : desk.session.pauseTask() },
                               onTakeOver: { desk.handsOn ? team.handBack(desk) : team.takeOver(desk) },
                               onNudge: { team.send(TeamCommand("say", text: $0, to: [desk.id])) },
                               onExpand: expand, onClose: { desk.hidden = true; team.objectWillChange.send() })
        }
    }

    static func snapshot(_ d: TeamModel.Desk, _ team: TeamModel, _ feed: PiPFeed) -> PiPSurfaceSnapshot {
        var ghost: CGPoint?
        if let c = d.cursor, let w = feed.window, w.contains(c) { ghost = CGPoint(x: (c.x - w.minX) / w.width, y: (c.y - w.minY) / w.height) }
        return PiPSurfaceSnapshot(id: d.id, appName: team.name(d.id), state: d.handsOn ? "YOUR_TURN" : d.session.run.paused ? "PAUSED" : "in \(d.app)",
                                  intentText: "", ghostCursorNormalized: ghost, redactionRectsNormalized: feed.secure, isPaused: d.session.run.paused)
    }
}

// MARK: - The wall

/// Every agent at work, live, side by side on the screen set aside for it.
struct WallView: View {
    @ObservedObject var team: TeamModel
    @ObservedObject var state: AppState

    private struct Tile: Identifiable {
        var id: String
        var desk: TeamModel.Desk?
    }

    var body: some View {
        let tiles = (state.agentPID != nil ? [Tile(id: "colleo")] : [])
            + team.underWay.flatMap(\.members).map(\.id).unique().map { m in Tile(id: m, desk: team.desks.first { $0.id == m }) }
        GeometryReader { g in
            let n = max(1, tiles.count)
            let columns = Int(Double(n).squareRoot().rounded(.up)), rows = Int((Double(n) / Double(columns)).rounded(.up))
            let size = CGSize(width: (g.size.width - 28 - CGFloat(columns - 1) * 14) / CGFloat(columns), height: (g.size.height - 28 - CGFloat(rows - 1) * 14) / CGFloat(rows))
            if tiles.isEmpty {
                VStack(spacing: 10) {
                    Text("Nobody is working").font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.Palette.ink)
                    Text("The windows your agents work in appear here.").font(.system(size: 15)).foregroundStyle(Theme.Palette.ink2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(0..<rows, id: \.self) { r in
                        HStack(spacing: 14) {
                            ForEach(tiles.dropFirst(r * columns).prefix(columns)) { t in
                                WallTile(team: team, state: state, who: t.id, desk: t.desk, size: size).frame(width: size.width, height: size.height)
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
        .background(TeamGlass())
    }
}

struct WallTile: View {
    @ObservedObject var team: TeamModel
    @ObservedObject var state: AppState
    let who: String
    let desk: TeamModel.Desk?
    let size: CGSize
    @StateObject private var feed = PiPFeed()

    private var pid: pid_t? { who == "colleo" ? state.agentPID : desk?.pid }

    var body: some View {
        Group {
            if pid != nil {
                PiPSurfaceCardView(surface: surface, cardSize: size, feed: feed, expanded: true, handsOn: desk?.handsOn ?? state.previewHandsOn,
                                   onPauseToggle: pause, onTakeOver: takeOver,
                                   onNudge: { text in if desk != nil { team.send(TeamCommand("say", text: text, to: [who])) } else { state.ask(text) } },
                                   onExpand: {})
            } else {
                VStack(spacing: 12) {
                    ColleagueOrb(color: team.colleague(who)?.color, size: min(size.height * 0.3, 110), mood: team.mood(who))
                    Text(team.name(who)).font(.system(size: 19, weight: .semibold)).foregroundStyle(Theme.Palette.ink)
                    Text(team.underWay.lazy.compactMap { team.desk(of: who, in: $0) }.first { $0.state != "idle" }.map(DashboardView.doing) ?? "Free").font(.system(size: 14)).foregroundStyle(Theme.Palette.ink2)
                        .lineLimit(3).multilineTextAlignment(.center).padding(.horizontal, 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.Palette.ink.opacity(0.05)))
            }
        }
        .onAppear { follow() }
        .onChange(of: pid) { _, _ in follow() }
        .onDisappear { feed.stop() }
    }

    private func follow() {
        feed.large = true
        if let pid { feed.show(pid: pid) } else { feed.stop() }
    }

    private var surface: PiPSurfaceSnapshot {
        let c = desk?.cursor ?? (who == "colleo" ? state.agentCursor : nil)
        var ghost: CGPoint?
        if let c, let w = feed.window, w.contains(c) { ghost = CGPoint(x: (c.x - w.minX) / w.width, y: (c.y - w.minY) / w.height) }
        let paused = desk?.session.run.paused ?? state.runState.paused
        return PiPSurfaceSnapshot(id: who, appName: team.name(who), state: paused ? "PAUSED" : desk.map { "in \($0.app)" } ?? "WORKING",
                                  intentText: "", ghostCursorNormalized: ghost, redactionRectsNormalized: feed.secure, isPaused: paused)
    }

    private func pause() {
        if let desk { desk.session.run.paused ? desk.session.resumeTask() : desk.session.pauseTask() } else { state.runState.paused ? state.resumeTask() : state.pauseTask() }
    }

    private func takeOver() {
        if let desk { desk.handsOn ? team.handBack(desk) : team.takeOver(desk) } else { state.previewHandsOn ? state.handBack() : state.takePreviewWindow() }
    }
}

// MARK: - Settings: screens

struct ScreensPane: View {
    @ObservedObject var screens: ScreenModel

    static let roles: [(role: ScreenRole, title: String, detail: String)] = [
        (.none, "Shared", "Colleo may work and show its notes here."),
        (.mine, "Only mine", "Agents never click, look or show anything here."),
        (.dashboard, "Dashboard", "Your team’s page and chat fill this screen."),
        (.wall, "Agents at work", "The windows agents work in, live and side by side."),
        (.control, "iPad", "The iPad app, for touch and Pencil. An iPad you connect with Sidecar gets it by itself."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if screens.displays.count < 2 {
                Text("You have one screen, so you and Colleo share it. Connect another one to give each its own purpose. All of this is optional.")
                    .font(.system(size: 13)).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Give each screen a purpose, or leave them shared. Colleo remembers a screen when you connect it again.")
                    .font(.system(size: 13)).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                if let first = screens.displays.first(where: { screens.plan.shared == $0.id }), screens.role(first) != .none {
                    Text("No screen is shared, so agents work on \(first.name).").font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
                }
            }
            ForEach(screens.displays) { d in display(d) }
        }
    }

    private func display(_ d: ScreenModel.Info) -> some View {
        let now = screens.role(d)
        return SettingsCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: d.isPad ? "ipad.landscape" : "display").font(.system(size: 14)).foregroundStyle(OB.ink2).accessibilityHidden(true)
                    Text(d.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(OB.ink)
                    Text("\(Int(d.frame.width)) × \(Int(d.frame.height))").font(.system(size: 12).monospacedDigit()).foregroundStyle(OB.ink2)
                }
                if screens.displays.count > 1 {
                    HStack(spacing: 2) {
                        ForEach(Self.roles, id: \.role) { r in
                            Button { screens.set(r.role, for: d.key) } label: {
                                Text(r.title).font(.system(size: 12, weight: r.role == now ? .semibold : .medium)).foregroundStyle(r.role == now ? OB.actionText : OB.ink)
                                    .padding(.horizontal, 10).frame(height: 27).background(Capsule().fill(r.role == now ? OB.action : .clear)).contentShape(Capsule())
                            }
                            .buttonStyle(.plain).accessibilityAddTraits(r.role == now ? .isSelected : [])
                        }
                    }
                    Text(Self.roles.first { $0.role == now }?.detail ?? "").font(.system(size: 12.5)).foregroundStyle(OB.ink2)
                }
            }
            .padding(14)
        }
    }
}
