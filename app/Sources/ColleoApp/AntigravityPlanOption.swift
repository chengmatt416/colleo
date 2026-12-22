import AppKit
import Foundation
import ColleoClient
import ColleoCore
import SwiftUI

/// Trusted `agy` executable and trimmed environment for status, quota, and login calls.
struct AgyLaunch: Equatable {
    var agy: String
    var env: [String: String]
    var home: String
}

extension AppState {
    var useAntigravityPlan: Bool { provider == AntigravityPlan.providerName }

    /// Settings > Model & Voice > More: "Use AGY as the main model".
    func setAgyAsMainModel(_ on: Bool) {
        if !on { setUseAntigravityPlan(false) }
        AntigravityPlan.planner = on
        defaults.set(on, forKey: AntigravityPlan.plannerSetting)
        objectWillChange.send()
        if on { setUseAntigravityPlan(true); checkAntigravityPlan(withQuota: true) }
    }

    func setUseAntigravityPlan(_ on: Bool) {
        guard on != useAntigravityPlan, !on || AntigravityPlan.planner else { return }
        if on {
            if provider != ChatGPTPlan.providerName {
                defaults.set(provider, forKey: "providerBeforeAntigravity")
                defaults.set(model, forKey: "modelBeforeAntigravity")
            }
            provider = AntigravityPlan.providerName
            if model.isEmpty || model == "default" || model == "demo"
                || !AntigravityPlan.RouterPreset.all.contains(where: { $0.id == model }) {
                model = AntigravityPlan.defaultModel
            }
        } else {
            let before = defaults.string(forKey: "providerBeforeAntigravity")
            provider = ModelChoice.providerAfterAntigravityOff(previous: before)
            model = (provider == before ? defaults.string(forKey: "modelBeforeAntigravity") : nil)
                ?? ModelChoice.preselectedModel(provider: provider)
        }
        brainSettingsChanged()
        if on { refreshAntigravityQuota() }
    }

    func setAntigravityRouter(_ presetOrModel: String) {
        let next = presetOrModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = next.isEmpty ? AntigravityPlan.defaultModel : next
        guard AntigravityPlan.planner, provider != AntigravityPlan.providerName || model != target else { return }
        if provider != AntigravityPlan.providerName {
            provider = AntigravityPlan.providerName
        }
        model = target
        brainSettingsChanged()
    }

    /// Check `agy login --status` (and optionally `agy usage --output-format json`).
    func checkAntigravityPlan(withQuota: Bool = false, then done: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result: AntigravityPlan.SignIn
            var quota: AntigravityPlan.Quota?
            if let launch = Self.agyLaunch() {
                result = Self.agyLoginStatus(launch.agy, env: launch.env, home: launch.home)
                if withQuota && result == .signedIn {
                    quota = Self.agyQuotaStatus(launch.agy, env: launch.env, home: launch.home)
                }
            } else {
                result = .missing
            }
            DispatchQueue.main.async {
                self?.antigravitySignIn = result
                if let quota { self?.antigravityQuota = quota }
                else if result != .signedIn { self?.antigravityQuota = nil }
                done?()
            }
        }
    }

    func refreshAntigravityQuota(then done: (() -> Void)? = nil) {
        guard !antigravityQuotaRefreshing else { done?(); return }
        guard let launch = findAgy() else { done?(); return }
        antigravityQuotaRefreshing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let quota = Self.agyQuotaStatus(launch.agy, env: launch.env, home: launch.home)
            DispatchQueue.main.async {
                self?.antigravityQuotaRefreshing = false
                if let quota { self?.antigravityQuota = quota }
                done?()
            }
        }
    }

    static func agyLaunch() -> AgyLaunch? {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let nvm = (try? FileManager.default.contentsOfDirectory(atPath: home + "/.nvm/versions/node"))?
            .map { "\(home)/.nvm/versions/node/\($0)/bin" } ?? []
        guard let agy = AntigravityPlan.find(path: env["PATH"], home: home, explicit: env["COLLEO_AGY_BIN"],
                                             nvmBins: nvm, isTrusted: { ChatGPTPlan.trustedExecutable($0) })
        else { return nil }
        return AgyLaunch(agy: agy, env: AntigravityPlan.childEnvironment(env, agy: agy, home: home, nvmBins: nvm),
                         home: home)
    }

    func signInToAntigravity() {
        if case .waiting = antigravitySigningIn { return }
        guard let launch = findAgy() else {
            antigravitySignIn = .missing
            antigravitySigningIn = .failed("The Antigravity CLI (agy) is not installed. Install it from antigravity.google/docs/install, then sign in here.")
            return
        }
        antigravitySigningIn = .waiting(page: nil)
        var cancelled = false
        var loginEnded = false
        var abandoned = false
        let cancel = runAgyLogin(launch, { [weak self] page in
            guard let self, case .waiting = self.antigravitySigningIn else { return }
            self.antigravitySigningIn = .waiting(page: page)
        }, { [weak self] exitCode, timedOut in
            loginEnded = true
            guard let self, !abandoned else { return }
            self.checkAgySignIn { [weak self] in
                guard let self, !abandoned else { return }
                self.cancelAntigravitySignIn = nil
                let after = self.antigravitySignIn
                if let why = AntigravityPlan.signInFailure(exitCode: exitCode, timedOut: timedOut,
                                                           cancelled: cancelled, after: after) {
                    self.antigravitySigningIn = .failed(why)
                    return
                }
                self.antigravitySigningIn = .idle
                self.useNewAntigravitySignIn()
            }
        })
        guard case .waiting = antigravitySigningIn else { return }
        cancelAntigravitySignIn = { [weak self] in
            cancelled = true
            guard loginEnded else { cancel(); return }
            abandoned = true
            self?.cancelAntigravitySignIn = nil
            self?.antigravitySigningIn = .failed("Sign-in cancelled.")
        }
    }

    func useNewAntigravitySignIn() {
        if !agentAccounts.isEmpty { agentAccounts[.antigravity] = .signedIn }
        if !useAntigravityPlan {
            setUseAntigravityPlan(true)
        } else {
            refreshAntigravityQuota()
            if brainIsRunning() { restartBrainForNewSignIn() }
        }
    }

    static func agyLogin(_ launch: AgyLaunch, page: @escaping (URL) -> Void,
                         done: @escaping (Int32?, Bool) -> Void) -> () -> Void {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launch.agy)
        p.arguments = AntigravityPlan.signInArguments
        p.environment = launch.env
        p.currentDirectoryURL = URL(fileURLWithPath: launch.home)
        p.standardInput = FileHandle.nullDevice
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        let state = AgyLoginOutput()
        out.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            guard !chunk.isEmpty, let url = state.add(chunk) else { return }
            DispatchQueue.main.async { page(url) }
        }
        let timer = DispatchWorkItem { [weak p] in
            guard let p, p.isRunning else { return }
            state.markTimedOut()
            stop(p)
        }
        p.terminationHandler = { proc in
            timer.cancel()
            out.fileHandleForReading.readabilityHandler = nil
            let url = state.add(Self.readAvailable(out.fileHandleForReading), last: true)
            try? out.fileHandleForReading.close()
            let code = proc.terminationStatus
            let timedOut = state.timedOut
            DispatchQueue.main.async {
                if let url { page(url) }
                done(code, timedOut)
            }
        }
        do {
            try p.run()
        } catch {
            out.fileHandleForReading.readabilityHandler = nil
            try? out.fileHandleForReading.close()
            DispatchQueue.main.async { done(nil, false) }
            return {}
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + AntigravityPlan.signInTimeout, execute: timer)
        return { stop(p) }
    }

    private static func agyLoginStatus(_ agy: String, env: [String: String], home: String) -> AntigravityPlan.SignIn {
        guard let r = CLIProbe.run(agy, ["login", "--status"], environment: env, directory: home, timeout: 8)
        else { return .unknown }
        return AntigravityPlan.classify(exitCode: r.exitCode)
    }

    private static func agyQuotaStatus(_ agy: String, env: [String: String], home: String) -> AntigravityPlan.Quota? {
        guard let r = CLIProbe.run(agy, ["usage", "--output-format", "json"], environment: env, directory: home,
                                   timeout: 12, limit: 128 * 1024), r.exitCode == 0
        else { return nil }
        return AntigravityPlan.Quota.parse(r.output)
    }
}

/// The one place an Antigravity plan can become the main model.
struct RiskyAgyRow: View {
    @ObservedObject var state: AppState
    @Environment(\.onboardingStatic) private var isStatic

    var body: some View {
        SettingsCard {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text("Use AGY as the main model").font(.system(size: 13, weight: .semibold)).foregroundStyle(OB.ink)
                        Text("SUPER RISKY")
                            .font(.system(size: 10, weight: .heavy)).foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Capsule().fill(Color(red: 0.80, green: 0.10, blue: 0.12)))
                    }
                    Text(AntigravityPlan.warning)
                        .font(.caption).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if isStatic {
                    OBStatusTag(on: AntigravityPlan.planner, onText: "On")
                } else {
                    Toggle("Use AGY as the main model, super risky", isOn: Binding(get: { AntigravityPlan.planner }, set: { state.setAgyAsMainModel($0) }))
                        .labelsHidden().toggleStyle(.switch)
                        .accessibilityHint(AntigravityPlan.warning)
                }
            }
            .padding(14)
        }
    }
}

/// Settings > Models row for Antigravity subscription, Auto Router preset, and live quota bar.
struct AntigravityPlanRow: View {
    @ObservedObject var state: AppState

    private var activePresetID: String {
        let m = state.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = m.isEmpty || m == "default" ? "auto" : m
        if let hit = AntigravityPlan.RouterPreset.all.first(where: { $0.id.caseInsensitiveCompare(key) == .orderedSame }) {
            return hit.id
        }
        return "__custom__"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { state.useAntigravityPlan }, set: { state.setUseAntigravityPlan($0) })) {
                Text("Use my Antigravity plan")
            }
            .disabled(!state.useAntigravityPlan && !state.antigravitySignIn.usable)
            .accessibilityHint(AntigravityPlan.explainer)

            Text(AntigravityPlan.explainer).font(T.callout).foregroundStyle(P.ink2)
                .fixedSize(horizontal: false, vertical: true)

            if state.useAntigravityPlan {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("Auto Router").font(T.label).foregroundStyle(P.ink)
                        Picker("Auto Router", selection: Binding(
                            get: { activePresetID },
                            set: { picked in
                                guard picked != "__custom__" else { return }
                                state.setAntigravityRouter(picked)
                            }
                        )) {
                            ForEach(AntigravityPlan.RouterPreset.all) { preset in
                                Text(preset.title).tag(preset.id)
                            }
                            if activePresetID == "__custom__" {
                                Text("Custom (\(state.model))").tag("__custom__")
                            }
                        }
                        .labelsHidden()
                    }
                    Text(AntigravityPlan.RouterPreset.detail(for: state.model))
                        .font(T.caption).foregroundStyle(P.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
            }

            if let q = state.antigravityQuota, state.antigravitySignIn.usable {
                AntigravityQuotaMeter(quota: q, refreshing: state.antigravityQuotaRefreshing) {
                    state.refreshAntigravityQuota()
                }
            }

            HStack(spacing: 6) {
                Image(systemName: state.antigravitySignIn.usable ? "checkmark.circle.fill" : "info.circle")
                    .foregroundStyle(state.antigravitySignIn.usable ? P.landed : P.ink3).font(.system(size: 11))
                Text(state.antigravitySignIn.summary).font(T.caption).foregroundStyle(P.ink3)
                Button("Check again") { state.checkAntigravityPlan(withQuota: true) }.buttonStyle(LinkButton())
            }
            AntigravitySignInControls(state: state)
        }
        .onAppear {
            if state.antigravitySignIn == .unchecked {
                state.checkAntigravityPlan(withQuota: true)
            } else if state.antigravitySignIn.usable && state.antigravityQuota == nil {
                state.refreshAntigravityQuota()
            }
        }
    }
}

struct AntigravityQuotaMeter: View {
    let quota: AntigravityPlan.Quota
    let refreshing: Bool
    let onRefresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("Antigravity Gemini Quota", systemImage: "gauge.with.dots.needle.67percent")
                    .font(T.caption).foregroundStyle(P.ink2)
                Spacer()
                if refreshing {
                    ProgressView().controlSize(.mini)
                } else {
                    Button("Refresh", action: onRefresh).buttonStyle(LinkButton())
                }
            }
            if let g5 = quota.gemini5h {
                quotaBar(label: "5-hour window", fraction: g5)
            }
            if let gw = quota.geminiWeekly {
                quotaBar(label: "Weekly window", fraction: gw)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(P.surfaceSunken))
    }

    private func quotaBar(label: String, fraction: Double) -> some View {
        let clamped = min(1, max(0, fraction))
        let pct = Int((clamped * 100).rounded())
        let barColor: Color = clamped < 0.15 ? P.cutaway : (clamped < 0.35 ? P.hold : OB.ok)
        return HStack(spacing: 8) {
            Text(label).font(T.caption).foregroundStyle(P.ink2).frame(width: 92, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(P.hairlineStrong.opacity(0.45))
                    Capsule().fill(barColor).frame(width: geo.size.width * clamped)
                }
            }
            .frame(height: 6)
            Text("\(pct)%").font(T.mono.monospacedDigit()).foregroundStyle(P.ink2).frame(width: 36, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(pct) percent remaining")
    }
}

struct AntigravitySignInControls: View {
    @ObservedObject var state: AppState

    var body: some View {
        switch state.antigravitySigningIn {
        case .waiting(let page):
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in on the page Antigravity opened in your browser.").font(T.callout).foregroundStyle(P.ink2)
                    Button("Cancel") { state.cancelAntigravitySignIn?() }.buttonStyle(LinkButton())
                }
                if let page {
                    Button("No page opened? Open the sign-in page") { NSWorkspace.shared.open(page) }
                        .buttonStyle(LinkButton())
                        .help(page.absoluteString)
                }
            }
        case .failed(let why):
            HStack(spacing: 8) {
                Text(why).font(T.callout).foregroundStyle(P.cutaway).fixedSize(horizontal: false, vertical: true)
                if state.antigravitySignIn != .missing {
                    Button("Try again") { state.signInToAntigravity() }.buttonStyle(LinkButton())
                }
            }
        case .idle:
            if state.antigravitySignIn.canSignIn {
                Button("Sign in with Antigravity") { state.signInToAntigravity() }
                    .buttonStyle(SecondaryButton())
                    .help("Runs agy login for you, then switches Colleo to your Antigravity plan. Antigravity keeps its own sign-in; Colleo never sees it.")
            }
        }
    }
}

final class AgyLoginOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = ""
    private var offered = false
    private var didTimeOut = false

    func add(_ chunk: Data, last: Bool = false) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        guard !offered else { return nil }
        seen = String((seen + String(decoding: chunk, as: UTF8.self)).suffix(8 * 1024))
        let lines = last ? Substring(seen) : seen[..<(seen.lastIndex(where: \.isNewline) ?? seen.startIndex)]
        guard let url = AntigravityPlan.signInPage(in: String(lines)) else { return nil }
        offered = true
        seen = ""
        return url
    }

    func markTimedOut() {
        lock.lock()
        didTimeOut = true
        lock.unlock()
    }

    var timedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didTimeOut
    }
}
