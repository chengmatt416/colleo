import AppKit
import CoreImage.CIFilterBuiltins
import ColleoCore
import SwiftUI

/// Settings: the phone and iPad companion, from nothing to a paired phone.
struct PhonePane: View {
    @ObservedObject var team: TeamModel
    @ViewState private var token = ""
    @ViewState private var email = ""
    @ViewState private var askOff = false
    @ViewState private var update = false
    @ViewState private var own = false
    @Environment(\.onboardingStatic) private var isStatic

    private func send(_ c: TeamCommand) { team.send(c) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let p = team.phone {
                switch p.state {
                case "on" where !update: on(p)
                case "working": working(p)
                case "needs": needs(p)
                default: start(p)
                }
            } else {
                text("Colleo is starting. This page fills in a moment.")
            }
        }
        .onAppear { if !isStatic { send(TeamCommand("phone.show")) } }
        .onChange(of: team.phone?.number) { if team.phone?.number != nil { openPage(team.phone) } }
    }

    private func text(_ s: String, strong: Bool = false) -> some View {
        Text(s).font(.system(size: strong ? 15 : 13, weight: strong ? .semibold : .regular)).foregroundStyle(strong ? OB.ink : OB.ink2)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Set up

    @ViewBuilder private func start(_ p: TeamPhone) -> some View {
        if update {
            text("This Colleo brings a newer phone app. Your phones stay connected.")
            tokenSteps(p)
        } else if own {
            text("It runs in your own Cloudflare account, where a free plan is normally enough. Only you and the members of that account can sign in, and each device also needs a code from this Mac. Plans, chat and board pictures are copied there.")
            tokenSteps(p)
            Button("Back") { own = false }.buttonStyle(OBSecondaryButton())
        } else {
            if let problem = p.problem { text(problem, strong: true) }
            text("See your team's progress, answer questions, chat, draw and talk from your phone or iPad.")
            place("Your own server", "Free with most Cloudflare accounts. Takes about five minutes to set up.") {
                Button("Set up my own") { own = true }.buttonStyle(OBPrimaryButton())
            }
            place("Colleo's server", "Coming soon, for $4 a month. Sign in with Google, scan a code, done. Everything is sealed on this Mac, so the server cannot read it.") {
                Button("Use Colleo's server") { send(TeamCommand("phone.hosted")) }.buttonStyle(OBSecondaryButton())
            }
        }
        if update { Button("Not now") { update = false }.buttonStyle(OBSecondaryButton()) }
    }

    private func place<C: View>(_ title: String, _ detail: String, @ViewBuilder _ action: () -> C) -> some View {
        let button = action()
        return SettingsCard {
            VStack(alignment: .leading, spacing: 6) {
                text(title, strong: true)
                text(detail)
                button.padding(.top, 6)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func openPage(_ p: TeamPhone?) {
        guard !isStatic, let u = p?.link.flatMap(URL.init(string:)), u.scheme == "https" else { return }
        NSWorkspace.shared.open(u)
    }

    private func tokenSteps(_ p: TeamPhone) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            step(1, "Create a key at Cloudflare", "The page is filled in for you. Choose Continue to summary, then Create Token. If “Access: Service Tokens” is not in the list, add it with Edit.") {
                Button("Open Cloudflare") { if let u = URL(string: p.token_page) { NSWorkspace.shared.open(u) } }.buttonStyle(OBSecondaryButton())
            }
            step(2, "Paste it here", "Colleo uses it once for the setup and does not keep it. You can delete it at Cloudflare afterwards.") {
                HStack(spacing: 8) {
                    if isStatic { OBFieldLook(text: "Paste the key", placeholder: true).frame(width: 250) } else {
                        SecureField("Paste the key", text: $token).textFieldStyle(.roundedBorder).frame(width: 250).onSubmit(setUp)
                    }
                    Button(update ? "Update" : "Set up", action: setUp).buttonStyle(OBPrimaryButton()).disabled(!isStatic && token.count < 20)
                }
            }
        }
    }

    private func setUp() {
        guard token.count >= 20 else { return }
        send(TeamCommand("phone.setup", secret: token))
        token = ""
        update = false
    }

    private func step<C: View>(_ n: Int, _ title: String, _ detail: String, @ViewBuilder _ action: () -> C) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(n)").font(.system(size: 14, weight: .semibold)).foregroundStyle(OB.actionText).frame(width: 28, height: 28).background(Circle().fill(OB.action)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                text(title, strong: true)
                text(detail)
                action().padding(.top, 5)
            }
        }
    }

    @ViewBuilder private func working(_ p: TeamPhone) -> some View {
        if let number = p.number {
            VStack(alignment: .leading, spacing: 10) {
                text("Sign in in your browser. It shows this number:", strong: true)
                Text(number).font(.system(size: 64, weight: .bold)).monospacedDigit().foregroundStyle(OB.ink).accessibilityLabel("Number \(number)")
                text("If it shows another one, do not continue there.")
                HStack(spacing: 8) {
                    Button("Open the page again") { openPage(p) }.buttonStyle(OBSecondaryButton())
                    Button("Cancel") { send(TeamCommand("phone.cancel")) }.buttonStyle(OBSecondaryButton())
                }
            }
        } else { settingUp(p) }
    }

    private func settingUp(_ p: TeamPhone) -> some View {
        HStack(spacing: 12) {
            if isStatic { Circle().stroke(OB.ink2, lineWidth: 2).frame(width: 16, height: 16) } else { ProgressView().controlSize(.small) }
            VStack(alignment: .leading, spacing: 3) {
                text(p.step ?? "Setting up", strong: true)
                text("This takes about a minute.")
            }
        }
    }

    @ViewBuilder private func needs(_ p: TeamPhone) -> some View {
        text(p.problem ?? "One more thing is needed.", strong: true)
        switch p.needs {
        case "account":
            VStack(alignment: .leading, spacing: 8) {
                ForEach(p.options ?? []) { o in Button(o.name) { send(TeamCommand("phone.setup", account: o.id)) }.buttonStyle(OBSecondaryButton()) }
            }
        case "email":
            HStack(spacing: 8) {
                TextField("you@example.com", text: $email).textFieldStyle(.roundedBorder).frame(width: 250).onSubmit { send(TeamCommand("phone.setup", email: email)) }
                Button("Continue") { send(TeamCommand("phone.setup", email: email)) }.buttonStyle(OBPrimaryButton()).disabled(!email.contains("@"))
            }
        case "token": tokenSteps(p)
        default:
            HStack(spacing: 8) {
                if let link = p.link.flatMap(URL.init(string:)) { Button("Open Cloudflare") { NSWorkspace.shared.open(link) }.buttonStyle(OBSecondaryButton()) }
                Button("Try again") { send(TeamCommand("phone.setup")) }.buttonStyle(OBPrimaryButton())
            }
        }
    }

    // MARK: Set up already

    @ViewBuilder private func on(_ p: TeamPhone) -> some View {
        if let problem = p.problem ?? (p.online ? nil : "This Mac is not connected to your phone server at the moment. It tries again by itself.") {
            text(problem, strong: true)
        }
        if let code = p.code { pair(p, code) } else {
            HStack(spacing: 8) {
                Button(p.devices.isEmpty ? "Connect a phone or iPad" : "Connect another") { send(TeamCommand("phone.code")) }.buttonStyle(OBPrimaryButton()).disabled(!p.online)
                if p.outdated { Button("Update the phone app…") { update = true }.buttonStyle(OBSecondaryButton()) }
            }
        }
        if !p.devices.isEmpty {
            SettingsCard {
                VStack(spacing: 0) {
                    ForEach(Array(p.devices.enumerated()), id: \.element.id) { i, d in
                        if i > 0 { SettingsDivider() }
                        HStack(spacing: 12) {
                            Image(systemName: d.name == "iPad" ? "ipad" : d.name == "Browser" ? "globe" : "iphone").font(.system(size: 17)).foregroundStyle(OB.ink2).frame(width: 22).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(d.name) \(d.id.prefix(4).uppercased())").font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
                                Text((d.online ? "Open now" : "Last seen \(Date(timeIntervalSince1970: d.seen).formatted(.relative(presentation: .named).locale(Words.shared.locale)))") + (d.push ? " · Gets notifications" : ""))
                                    .font(.system(size: 12)).foregroundStyle(OB.ink2)
                            }
                            Spacer()
                            Button("Remove") { send(TeamCommand("phone.remove", id: d.id)) }.buttonStyle(OBSecondaryButton())
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                    }
                }
            }
        }
        SettingsMore {
            Toggle(isOn: Binding(get: { p.screen }, set: { send(TeamCommand("phone.screen", ok: $0)) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Phones may see this Mac's screen").font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
                    text("Only while you look at it. Your colleagues' own windows can always be watched.")
                }
            }
            .toggleStyle(.switch)
            if p.screen {
                Toggle(isOn: Binding(get: { p.control }, set: { send(TeamCommand("phone.control", ok: $0)) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Phones may control this Mac").font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
                        text("Your own mouse and keyboard, from a paired phone or iPad, after you tap Control there. Anyone holding that unlocked device can then do what you can do here.")
                    }
                }
                .toggleStyle(.switch)
            }
            if p.hosted == true, let email = p.email {
                text("You use Colleo's server as \(email). What your phones see is sealed on this Mac first.")
                Button("Open my account page") { if let u = p.url.flatMap({ URL(string: $0 + "/account") }) { NSWorkspace.shared.open(u) } }.buttonStyle(OBSecondaryButton())
            } else if let email = p.email, let url = p.url { text("You sign in at \(url.replacingOccurrences(of: "https://", with: "")) as \(email). Everyone in your Cloudflare account can sign in too, with their Cloudflare login, and needs a code from this Mac to connect a device.") }
            Button("Turn off…") { askOff = true }.buttonStyle(OBSecondaryButton())
                .confirmationDialog("Turn off the phone and iPad app?", isPresented: $askOff) {
                    Button("Turn off", role: .destructive) { send(TeamCommand("phone.off")) }
                } message: {
                    Text(p.hosted == true ? "All phones are disconnected and what they saw is deleted from the server. Your plan goes on until you cancel it on your account page." : "All phones are disconnected and what they saw is deleted from the server. The empty server “\(p.server ?? "colleo")” stays in your Cloudflare account until you delete it there.")
                }
        }
    }

    private func pair(_ p: TeamPhone, _ code: String) -> some View {
        HStack(alignment: .top, spacing: 22) {
            if let url = p.url.map({ p.hosted == true ? "\($0)/app#code=\(code)" : $0 }), let qr = Self.qr(url) {
                Image(nsImage: qr).interpolation(.none).resizable().frame(width: 148, height: 148).padding(10)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white)).accessibilityLabel("Code with the address \(p.url ?? "")")
            }
            VStack(alignment: .leading, spacing: 8) {
                text("1. Scan this with your phone or iPad", strong: true)
                text(p.hosted == true ? "Sign in as \(p.email ?? "yourself"). On an iPhone or iPad, add the page to the Home Screen and open it there." : "Sign in with \(p.email ?? "your email"), or with Cloudflare if you are a member of the account. On an iPhone or iPad, add the page to the Home Screen and open it there.")
                text(p.hosted == true ? "2. If it asks, enter this code" : "2. Enter this code", strong: true).padding(.top, 4)
                Text(Self.spaced(code)).font(.system(size: code.count > 6 ? 26 : 34, weight: .semibold).monospacedDigit()).foregroundStyle(OB.ink).textSelection(.enabled)
                text("It works once, for ten minutes.")
            }
        }
    }

    /// "482 913", "ABCD EFGH JKLM"
    static func spaced(_ code: String) -> String {
        let n = code.count > 6 ? 4 : 3
        return stride(from: 0, to: code.count, by: n).map { String(code.dropFirst($0).prefix(n)) }.joined(separator: " ")
    }

    static func qr(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        guard let out = f.outputImage, let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return NSImage(cgImage: cg, size: out.extent.size)
    }
}

extension PhonePane {
    /// Made-up states, for pictures of this page.
    static var samples: [(String, TeamPhone)] {
        let now = Date().timeIntervalSince1970
        return [
            ("start", #""state": "off""#),
            ("working", #""state": "working", "step": "Protecting it with your sign-in""#),
            ("number", #""state": "working", "hosted": true, "number": "60", "link": "https://colleo.ideastone.tech/mac""#),
            ("sealed", #""state": "on", "hosted": true, "code": "K7QMXW2PTRND""#),
            ("account", #""state": "needs", "needs": "account", "problem": "Which account should it run in?", "options": [{"id": "1", "name": "Personal"}, {"id": "2", "name": "Studio North"}]"#),
            ("pair", #""state": "on", "code": "482913""#),
            ("on", #""state": "on", "devices": [{"id": "a1b2c3d4", "name": "iPhone", "online": true, "push": true, "seen": \#(now)}, {"id": "e5f60718", "name": "iPad", "online": false, "push": false, "seen": \#(now - 7200)}]"#),
        ].compactMap { name, own in
            let rest = #""online": true, "screen": false, "control": false, "outdated": false, "token_page": "https://dash.cloudflare.com", "url": "https://colleo-1a2b3c.example.workers.dev", "email": "you@example.com""#
            let devices = own.contains("devices") ? "" : #", "devices": []"#
            return (try? JSONDecoder().decode(TeamPhone.self, from: Data("{\(own), \(rest)\(devices)}".utf8))).map { (name, $0) }
        }
    }
}
