import AppKit
import ColleoClient
import ColleoCore
import SwiftUI

/// Which language the app speaks. It follows the Mac until somebody chooses one in Settings.
enum Language {
    static let key = "appLanguage"

    static var folder: URL {
        if let r = Bundle.main.resourceURL?.appendingPathComponent("lang"), FileManager.default.fileExists(atPath: r.path) { return r }
        return URL(fileURLWithPath: BrainLaunch.rootNextTo(bundlePath: Bundle.main.bundlePath)).appendingPathComponent("src/colleo/lang")
    }

    static func available(in folder: URL = folder) -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) })
    }

    /// Before any window or menu is made, so that everything is drawn in the right language and direction.
    static func start(_ defaults: UserDefaults = .standard, argv: [String] = CommandLine.arguments) {
        let asked = argv.firstIndex(of: "--language").flatMap { argv.indices.contains($0 + 1) ? argv[$0 + 1] : nil }
        // Pictures and self tests are in English unless they ask for a language, so they look the same on every Mac.
        let plain = argv.contains { ["--shot", "--self-test", "--render-settings", "--render-onboarding"].contains($0) }
        let code = Words.pick(chosen: asked ?? (plain ? "en" : defaults.string(forKey: key)), preferred: Locale.preferredLanguages, have: available())
        Words.shared.load(code, from: folder)
        let mirrored = Words.isRightToLeft(code)
        // macOS reads these two only from the command line's settings, so they are added there, for this run.
        var line = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        line["AppleTextDirection"] = mirrored
        line["NSForceRightToLeftWritingDirection"] = mirrored
        defaults.setVolatileDomain(line, forName: UserDefaults.argumentDomain)
    }

    static func choose(_ code: String?, _ defaults: UserDefaults = .standard) {
        // AppleLanguages is for the parts macOS draws itself, such as the file chooser.
        if let code { defaults.set(code, forKey: key); defaults.set([code], forKey: "AppleLanguages") }
        else { defaults.removeObject(forKey: key); defaults.removeObject(forKey: "AppleLanguages") }
    }
}

/// "Language" in Settings. Open windows are already drawn, so the new language starts with the next launch.
struct LanguageRow: View {
    var isStatic = false
    @ViewState private var chosen = UserDefaults.standard.string(forKey: Language.key) ?? ""
    @ViewState private var changed = false

    var body: some View {
        SettingsRow("Language") {
            HStack(spacing: 10) {
                if changed { Button("Restart Colleo") { Language.reopen() }.buttonStyle(OBSecondaryButton()) }
                if isStatic {
                    Text("Same as this Mac").font(.system(size: 13)).foregroundStyle(OB.ink2)
                } else {
                    Picker("Language", selection: $chosen) {
                        Text("Same as this Mac").tag("")
                        Divider()
                        let have = Language.available()
                        ForEach(Words.names.filter { $0.code == "en" || have.contains($0.code) }, id: \.code) { Text(verbatim: $0.name).tag($0.code) }
                    }
                    .labelsHidden().fixedSize()
                    .onChange(of: chosen) { _, new in Language.choose(new.isEmpty ? nil : new); changed = true }
                }
            }
        }
    }
}

extension Language {
    /// Quit and open again, like an update does.
    @MainActor static func reopen() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$2\"", "sh",
                       String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }
}
