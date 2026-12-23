import AppKit
import ColleoClient
import ColleoCore
import SwiftUI

/// The optional browser plugin: Colleo's own Chromium and the program that
/// controls it. This follows the brain's `browser` command (src/colleo/cli.py);
/// nothing is downloaded, copied or removed before the user presses a button.
final class BrowserPlugin: ObservableObject {
    enum Use: String { case own, ardia, off }
    /// What Colleo's own browser is made of.
    enum Core: String { case chromium, webkit }

    struct Status: Equatable, Decodable {
        var supported = true
        var ready = false
        /// The control program alone, which is all the user's own Ardia needs.
        var ardia = false
        var update = false
        var use = "off"
        var window = false
        var size_mb = 0
        /// The engines that could be used now, and the one that is.
        var chromium: Bool?
        var webkit: Bool?
        var core: String?
    }

    struct Source: Equatable, Decodable, Identifiable { var id: String; var name: String }
    struct Site: Equatable, Decodable { var site: String }

    enum Work: Equatable { case none, installing(Double), removing, changing, busy }

    @Published private(set) var status: Status?
    @Published private(set) var work = Work.none
    @Published private(set) var problem: String?
    // The transfer wizard
    @Published private(set) var sources: [Source]?
    @Published private(set) var source: Source?
    @Published private(set) var sites: [String] = []
    @Published var picked: Set<String> = []
    @Published private(set) var copied: [String]?

    private var process: Process?
    /// The brain's command line for `browser ...`; a fake tool in tests.
    var tool: ([String]) throws -> (executable: String, arguments: [String]) = {
        let c = try BrainProcess.tool($0)
        return (c.executable, c.arguments)
    }

    init(preview: Status? = nil) { status = preview }

    var use: Use { status.flatMap { Use(rawValue: $0.use) } ?? .off }
    var core: Core { status?.core.flatMap(Core.init) ?? .chromium }
    var idle: Bool { work == .none }

    func refresh() { run(["status"]) }
    func install(kitOnly: Bool = false) {
        run(["install"] + (kitOnly ? ["ardia"] : []), as: .installing(0)) { [weak self] ok in
            guard ok, let self else { return }
            if kitOnly { run(["use", Use.ardia.rawValue], as: .busy) } else if core == .webkit { run(["core", Core.chromium.rawValue], as: .changing) } else { refresh() }
        }
    }
    /// The other engine; the brain moves the sign-ins (browser/bridge.py).
    func choose(_ core: Core) {
        if core == .chromium, status?.chromium != true { return install() }
        run(["core", core.rawValue], as: .changing)
    }
    func remove() { run(["remove"], as: .removing) { [weak self] ok in if ok { self?.refresh() } } }
    func choose(_ use: Use) {
        if use == .ardia, status?.ardia != true { return install(kitOnly: true) }
        run(["use", use.rawValue], as: .busy)
    }
    func signIn(at address: String = "") { run(["sign-in"] + (address.isEmpty ? [] : [address]), as: .busy) }
    func show(_ address: String) { run(["show", address], as: .busy) }
    func hide() { run(["hide"], as: .busy) }
    func forget() { run(["forget"], as: .busy) }

    func startTransfer() {
        (source, sites, picked, copied) = (nil, [], [], nil)
        run(["sources"], as: .busy)
    }
    func look(in s: Source) {
        source = s
        picked = []
        run(["sites", s.id], as: .busy) { [weak self] ok in if !ok { self?.source = nil } }
    }
    func copy() {
        guard let source, !picked.isEmpty, let list = try? JSONEncoder().encode(picked.sorted()) else { return }
        run(["copy", source.id], as: .busy, input: list)
    }
    func endTransfer() { (sources, source, sites, picked, copied) = (nil, nil, [], [], nil) }

    /// The websites page as shown (screenshots only).
    func preview(source i: Int, picked: Set<String>) { (source, self.picked) = (sources?[i], picked) }

    func cancel() {
        process?.terminate()
        process = nil
        work = .none
    }

    /// One line of the tool's output.
    func take(_ line: String) {
        if let p = line.split(separator: " ").last.flatMap({ Double($0) }), line.hasPrefix("progress ") {
            work = .installing(p)
        } else if line.hasPrefix("error ") {
            problem = String(line.dropFirst(6))
        } else if line.hasPrefix("{") {
            struct Answer: Decodable { var sources: [Source]?; var sites: [Site]?; var copied: [String]? }
            let data = Data(line.utf8), read = JSONDecoder()
            if let a = try? read.decode(Answer.self, from: data), a.sources != nil || a.sites != nil || a.copied != nil {
                if let s = a.sources { sources = s }
                if let s = a.sites { sites = s.map(\.site) }
                if let c = a.copied { copied = c }
            } else if let s = try? read.decode(Status.self, from: data) {
                status = s
            }
        }
    }

    /// Runs the tool off the main thread; its lines and `then` come on it, and
    /// not at all once cancelled.
    private func run(_ action: [String], as work: Work = .none, input: Data? = nil, then: @escaping (Bool) -> Void = { _ in }) {
        guard process == nil, let cmd = try? tool(["browser"] + action) else { return }
        let p = Process(), out = Pipe(), into = Pipe()
        p.executableURL = URL(fileURLWithPath: cmd.executable)
        p.arguments = cmd.arguments
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = input == nil ? FileHandle.nullDevice : into
        process = p
        self.work = work
        if work != .none { problem = nil }
        func onMain(_ f: @escaping () -> Void) {
            DispatchQueue.main.async { [weak self] in if self?.process === p { f() } }
        }
        DispatchQueue.global().async {
            var ok = false
            if (try? p.run()) != nil {
                if let input {
                    into.fileHandleForWriting.write(input)
                    try? into.fileHandleForWriting.close()
                }
                var buffer = Data()
                while case let d = out.fileHandleForReading.availableData, !d.isEmpty {
                    buffer.append(d)
                    while let nl = buffer.firstIndex(of: 10) {
                        let text = String(decoding: buffer[..<nl], as: UTF8.self)
                        buffer.removeSubrange(...nl)
                        onMain { [weak self] in self?.take(text) }
                    }
                }
                p.waitUntilExit()
                ok = p.terminationStatus == 0
            }
            onMain { [weak self] in
                self?.process = nil
                self?.work = .none
                then(ok)
            }
        }
    }
}

/// Install, progress, or ready: the same card in setup and in Settings.
struct BrowserInstallCard: View {
    @ObservedObject var plugin: BrowserPlugin
    @Environment(\.onboardingStatic) private var isStatic

    var body: some View {
        let s = plugin.status ?? .init()
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "globe").font(.system(size: 17, weight: .semibold)).foregroundStyle(OB.actionText)
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(OB.action))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Colleo Browser").font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
                    Text(line(s)).font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                button(s)
            }
            if s.webkit == true, !s.ready, plugin.idle {
                Button("Use the lighter WebKit version instead, without a download") { plugin.choose(.webkit) }.buttonStyle(OBTextButton())
                    .obControl("Use the WebKit version", hint: "Uses the engine that is already on this Mac")
            }
            if case .installing(let p) = plugin.work { OBProgressBar(value: p) }
            if let why = plugin.problem {
                Text(verbatim: tr(why)).font(.callout).foregroundStyle(Theme.Palette.cutaway).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(OB.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(OB.line, lineWidth: 1))
        .onAppear { if !isStatic, plugin.idle { plugin.refresh() } }
    }

    private func line(_ s: BrowserPlugin.Status) -> String {
        if !s.supported { return "Not available for this computer yet." }
        if case .installing = plugin.work { return "Downloading. You can go on meanwhile." }
        if plugin.work == .changing { return "Changing the engine. Your sign-ins move along." }
        if s.ready { return s.update ? "A newer version is ready to install." : "Installed. Your team uses it for websites." }
        if s.size_mb == 0 { return "Recommended. Downloaded once." }
        return "Recommended. About \(s.size_mb) MB, from Google and Colleo."
    }

    @ViewBuilder private func button(_ s: BrowserPlugin.Status) -> some View {
        if case .installing = plugin.work {
            Button("Cancel") { plugin.cancel() }.buttonStyle(OBTextButton()).obControl("Cancel", hint: "Stops the download")
        } else if s.supported {
            if s.ready && !s.update {
                OBStatusTag(on: true, onText: "Ready")
            } else {
                Button(s.update ? "Update" : "Install") { plugin.install() }.buttonStyle(OBPrimaryButton()).disabled(!plugin.idle)
                    .obControl(s.update ? "Update Colleo Browser" : "Install Colleo Browser", hint: "Downloads the browser your team uses for websites")
            }
        }
    }
}

/// The setup step: what it is good for, and one button.
struct BrowserSetup: View {
    @ObservedObject var plugin: BrowserPlugin

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            BrowserInstallCard(plugin: plugin)
            VStack(alignment: .leading, spacing: 11) {
                point("bolt", "Faster on websites", "Colleo reads pages directly instead of looking at pictures of your screen.")
                point("macwindow.on.rectangle", "Works in the background", "Your own browser and your mouse stay yours.")
                point("hand.raised", "Asks before anything lasting", "Sending, buying, posting and deleting wait for your yes.")
                point("lock", "Knows only what you give it", "It starts signed out. In Settings you can sign in, or copy single sign-ins from your browser.")
            }
        }
    }

    private func point(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold)).foregroundStyle(OB.ink).frame(width: 36).padding(.top, 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
                Text(text).font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Settings > Browser.
struct BrowserPane: View {
    @ObservedObject var plugin: BrowserPlugin
    @ViewState private var confirmForget = false
    @Environment(\.onboardingStatic) private var isStatic

    var body: some View {
        let s = plugin.status ?? .init()
        VStack(alignment: .leading, spacing: 16) {
            BrowserInstallCard(plugin: plugin)
            if plugin.sources != nil { BrowserTransfer(plugin: plugin) }
            if s.supported, plugin.sources == nil {
                SettingsSection("Which browser your team uses") {
                    SettingsCard {
                        VStack(spacing: 0) {
                            option(.own, "Colleo Browser", "Its own browser in the background, apart from yours.", enabled: s.ready)
                            SettingsDivider()
                            option(.ardia, "My Ardia", "Works in the Ardia browser you use, with your sign-ins there. Allow the ardia command in Ardia's settings first.", enabled: true)
                            SettingsDivider()
                            option(.off, "None", "Websites are used on your screen, like any other app.", enabled: true)
                        }
                    }
                }
            }
            if s.ready, plugin.use == .own, plugin.sources == nil {
                if s.webkit == true { engines(s) }
                signIns(s)
                SettingsMore {
                    SettingsCard {
                        VStack(spacing: 0) {
                            SettingsRow("Forget all sign-ins") {
                                Button(confirmForget ? "Forget now" : "Forget…") {
                                    if confirmForget { plugin.forget() }
                                    confirmForget.toggle()
                                }.buttonStyle(OBSecondaryButton()).disabled(!plugin.idle)
                            }
                            SettingsDivider()
                            SettingsRow("Remove the browser and its sign-ins") {
                                Button("Remove") { plugin.remove() }.buttonStyle(OBSecondaryButton()).disabled(!plugin.idle)
                            }
                        }
                    }
                }
            }
        }
    }

    private func engines(_ s: BrowserPlugin.Status) -> some View {
        SettingsSection("Engine") {
            SettingsCard {
                VStack(spacing: 0) {
                    choice(plugin.core == .chromium, "Chromium", s.chromium == true ? "Works with the most websites." : "Works with the most websites. About \(s.size_mb) MB to download.", enabled: true) { plugin.choose(.chromium) }
                    SettingsDivider()
                    choice(plugin.core == .webkit, "WebKit", "Already on this Mac, and uses much less memory. A few websites may behave differently.", enabled: true) { plugin.choose(.webkit) }
                }
            }
            Text("Your sign-ins move along when you change the engine. Pages rest while nobody uses them, to save memory and battery.")
                .font(.caption).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func option(_ use: BrowserPlugin.Use, _ title: String, _ detail: String, enabled: Bool) -> some View {
        choice(plugin.use == use, title, detail, enabled: enabled) { plugin.choose(use) }
    }

    private func choice(_ on: Bool, _ title: String, _ detail: String, enabled: Bool, _ take: @escaping () -> Void) -> some View {
        Button { if !on { take() } } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 16)).foregroundStyle(on ? OB.action : OB.ink2)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
                    Text(detail).font(.caption).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 10).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled || !plugin.idle).opacity(enabled ? 1 : 0.5)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private func signIns(_ s: BrowserPlugin.Status) -> some View {
        SettingsSection("Websites you are signed in to") {
            SettingsCard {
                VStack(alignment: .leading, spacing: 0) {
                    if s.window {
                        SettingsRow("Close the window when you have finished, so your team can go on.") {
                            Button("Done") { plugin.hide() }.buttonStyle(OBPrimaryButton()).disabled(!plugin.idle)
                        }
                    } else {
                        SettingsRow("Sign in yourself, in a window nobody else can see or steer") {
                            Button("Sign in…") { plugin.signIn() }.buttonStyle(OBSecondaryButton()).disabled(!plugin.idle)
                        }
                        SettingsDivider()
                        SettingsRow("Copy single sign-ins from your browser") {
                            Button("Choose…") { plugin.startTransfer() }.buttonStyle(OBSecondaryButton()).disabled(!plugin.idle)
                        }
                    }
                }
            }
            if let c = plugin.copied {
                Text("Copied: \(c.joined(separator: ", ")). A few websites may still ask you to sign in again.")
                    .font(.caption).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Text("Your team can use every website you are signed in to here. Sign-ins stay in a private folder on this Mac, not in the Keychain. Turn on FileVault so nobody can read them from the disk.")
                .font(.caption).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Browser, then websites, then macOS asks. Nothing is chosen in advance.
struct BrowserTransfer: View {
    @ObservedObject var plugin: BrowserPlugin
    @ViewState private var search = ""
    @Environment(\.onboardingStatic) private var isStatic

    var body: some View {
        SettingsSection("Copy sign-ins") {
            SettingsCard {
                VStack(alignment: .leading, spacing: 12) {
                    if plugin.copied != nil {
                        Label("Done", systemImage: "checkmark.circle.fill").font(.system(.body, weight: .semibold)).foregroundStyle(OB.ok)
                        Text("Copied: \(plugin.copied!.joined(separator: ", ")). A few websites may still ask you to sign in again.")
                            .font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                        Button("Close") { plugin.endTransfer() }.buttonStyle(OBSecondaryButton())
                    } else if let source = plugin.source {
                        websites(source)
                    } else {
                        browsers
                    }
                }
                .padding(14)
            }
        }
    }

    @ViewBuilder private var browsers: some View {
        let list = plugin.sources ?? []
        Text(list.isEmpty ? "No browser was found that Colleo can copy from. Safari and Firefox are not supported." : "Copy from which browser?")
            .font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink).fixedSize(horizontal: false, vertical: true)
        ForEach(list) { s in
            Button { plugin.look(in: s) } label: {
                HStack { Text(verbatim: s.name); Spacer(); Image(systemName: "chevron.right").foregroundStyle(OB.ink2) }
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink).padding(.vertical, 5).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!plugin.idle)
        }
        Button("Cancel") { plugin.endTransfer() }.buttonStyle(OBTextButton())
    }

    @ViewBuilder private func websites(_ source: BrowserPlugin.Source) -> some View {
        Text("Which websites may your team use as you?").font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
        Text("Choose only what a task needs. Better leave out your bank and your main email.")
            .font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
        let shown = plugin.sites.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }
        if isStatic {
            VStack(alignment: .leading, spacing: 6) { ForEach(shown.prefix(6), id: \.self) { row($0) } }
        } else {
            TextField("Search websites", text: $search).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) { ForEach(shown, id: \.self) { row($0) } }.padding(.trailing, 8)
            }
            .frame(height: 170)
        }
        HStack(spacing: 14) {
            Button("Copy \(plugin.picked.count) sign-ins") { plugin.copy() }.buttonStyle(OBPrimaryButton())
                .disabled(plugin.picked.isEmpty || !plugin.idle)
            Button("Cancel") { plugin.endTransfer() }.buttonStyle(OBTextButton())
            if plugin.work == .busy, !isStatic { ProgressView().controlSize(.small) }
        }
        Text("macOS then asks for your password to open the key of \(source.name). Colleo never sees that password. Nothing changes in \(source.name).")
            .font(.caption).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ site: String) -> some View {
        let on = plugin.picked.contains(site)
        return Button { if on { plugin.picked.remove(site) } else { plugin.picked.insert(site) } } label: {
            HStack(spacing: 9) {
                Image(systemName: on ? "checkmark.square.fill" : "square").foregroundStyle(on ? OB.action : OB.ink2)
                Text(verbatim: site).font(.system(size: 13)).foregroundStyle(OB.ink)
                Spacer(minLength: 0)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - What the background browser shows

/// A small live picture of the page a helper is on, with a way in.
@MainActor
final class BrowserPreview: ObservableObject {
    static let size = CGSize(width: 300, height: 236)
    static let staysFor: TimeInterval = 20
    @Published private(set) var view: BrowserView?
    @Published private(set) var picture: NSImage?
    private let state: AppState
    private var panel: NSPanel?
    private var end: DispatchWorkItem?
    /// Closed by the user: stays away until this work is over.
    private(set) var dismissed = false

    init(state: AppState) { self.state = state }

    func arrived(_ v: BrowserView) {
        guard let data = Data(base64Encoded: v.jpeg), let image = NSImage(data: data) else { return }
        view = v
        picture = image
        end?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.over() }
        end = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.staysFor, execute: w)
        guard state.showPreview, !dismissed, state.browser.status?.window != true else { return }
        let p = panel ?? make()
        panel = p
        guard !p.isVisible, let area = state.screens.shared?.visibleFrame else { return }
        let above: CGFloat = (state.session?.activeMode == .background && state.agentPID != nil) ? PiPWindow.small.height + 12 : 0
        p.setFrame(CGRect(x: area.maxX - Self.size.width - 18, y: area.minY + 18 + above, width: Self.size.width, height: Self.size.height), display: true)
        p.orderFrontRegardless()
    }

    private func over() {
        panel?.orderOut(nil)
        (view, picture, dismissed) = (nil, nil, false)
    }

    func close() {
        dismissed = true
        panel?.orderOut(nil)
    }

    /// The page in a real window; the task waits until the user goes on.
    func takeOver() {
        guard let v = view else { return }
        if v.who == nil, state.current?.state == "active" { state.pauseTask() }
        panel?.orderOut(nil)
        if state.browser.use == .own { state.browser.show(v.url) }
    }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.setAccessibilityLabel(tr("Colleo's browser"))
        p.contentView = NSHostingView(rootView: Live(preview: self))
        return p
    }

    private struct Live: View {
        @ObservedObject var preview: BrowserPreview
        var body: some View {
            BrowserPreviewCard(view: preview.view, picture: preview.picture, who: preview.view?.who.map(preview.state.team.name),
                               canShow: preview.state.browser.use == .own, onShow: preview.takeOver, onClose: preview.close)
        }
    }
}

struct BrowserPreviewCard: View {
    let view: BrowserView?
    let picture: NSImage?
    let who: String?
    var canShow = true
    var onShow: () -> Void = {}
    var onClose: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "globe").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.Palette.ink2)
                Text(verbatim: who ?? "Colleo").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.Palette.ink).lineLimit(1)
                Text(verbatim: host).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.Palette.ink3).lineLimit(1)
                Spacer(minLength: 4)
                if canShow {
                    Button(action: onShow) {
                        Text("Take over").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.Palette.ink).fixedSize()
                            .padding(.horizontal, 9).frame(height: 22)
                            .background(Capsule().fill(Theme.Palette.ink.opacity(0.08))).contentShape(Capsule())
                    }
                    .buttonStyle(.plain).help("Open this page in a window")
                }
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.Palette.ink2).frame(width: 20, height: 22)
                }
                .buttonStyle(.plain).help("Hide for this task").accessibilityLabel("Hide preview for this task")
            }
            .padding(.horizontal, 11).frame(height: 32)
            GeometryReader { geo in
                if let picture {
                    Image(nsImage: picture).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .top).clipped()
                }
            }
            .background(Theme.Palette.ink.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .accessibilityLabel(view?.title ?? "")
            .onTapGesture { if canShow { onShow() } }
            .padding([.horizontal, .bottom], 8)
        }
        .frame(width: BrowserPreview.size.width, height: BrowserPreview.size.height)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.Palette.ink.opacity(0.12), lineWidth: 0.8))
    }

    private var host: String {
        let h = view.flatMap { URL(string: $0.url)?.host() } ?? ""
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }
}
