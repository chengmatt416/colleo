import Foundation
import ColleoCore

/// Exact names published by the application, including those for locales
/// other than the current user's. No substring or frontmost-app fallback.
enum ApplicationNames {
    /// How a name matched a bundle. `identity`: its filename, bundle
    /// identifier, or a name in its own Info.plist. `localized`: only a
    /// translated name from one of its InfoPlist.strings.
    enum Match: Equatable { case identity, localized }

    static func match(_ query: String, url: URL) -> Match? {
        func equal(_ candidate: String?) -> Bool {
            candidate?.caseInsensitiveCompare(query) == .orderedSame
        }
        if equal(url.lastPathComponent) || equal(url.deletingPathExtension().lastPathComponent) { return .identity }
        guard let bundle = Bundle(url: url) else { return nil }
        if equal(bundle.bundleIdentifier) { return .identity }
        let keys = ["CFBundleDisplayName", "CFBundleName"]
        if keys.contains(where: { equal(bundle.infoDictionary?[$0] as? String) }) { return .identity }
        for key in keys {
            for tag in bundle.localizations {
                let value: String?
                if #available(macOS 15.4, *), tag != "Base" {
                    value = bundle.localizedString(forKey: key, value: nil, table: "InfoPlist",
                                                   localizations: [Locale.Language(identifier: tag)])
                } else {
                    value = bundle.url(forResource: tag, withExtension: "lproj")
                        .flatMap { Bundle(url: $0) }?.localizedString(forKey: key, value: nil, table: "InfoPlist")
                }
                if value != key, equal(value) { return .localized }
            }
        }
        return nil
    }

    static func matches(_ query: String, url: URL) -> Bool { match(query, url: url) != nil }

    /// Common shorthand / legacy aliases mapped strictly to exact app names.
    private static let canonicalAliases: [String: (name: String, requireAppleBundle: Bool)] = [
        "itunes": ("Music", true),
        "chrome": ("Google Chrome", false),
        "vscode": ("Visual Studio Code", false),
        "vs code": ("Visual Studio Code", false),
        "system preferences": ("System Settings", false),
        "word": ("Microsoft Word", false),
        "excel": ("Microsoft Excel", false),
        "powerpoint": ("Microsoft PowerPoint", false),
    ]

    private static func lookup(_ query: String, directories: [String], requireAppleBundle: Bool = false) -> OpenTarget? {
        let fm = FileManager.default
        var identity: [URL] = [], localized: [URL] = []
        for dir in directories {
            let urls = (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? []
            for url in urls where url.pathExtension.lowercased() == "app" {
                if requireAppleBundle {
                    let bid = Bundle(url: url)?.bundleIdentifier?.lowercased() ?? ""
                    guard bid.hasPrefix("com.apple.") else { continue }
                }
                switch match(query, url: url) {
                case .identity?: identity.append(url)
                case .localized?: localized.append(url)
                case nil: break
                }
            }
        }
        let hits = identity.isEmpty ? localized : identity
        guard hits.count == 1, let url = hits.first else { return nil }
        return .app(path: url.path)
    }

    /// Fallback when the ordinary filename and running-app lookups miss.
    /// A localized name never wins over another app's identity: when any
    /// bundle matches by filename, bundle identifier or Info.plist name, only
    /// those count. Two matches at the deciding level resolve to nothing.
    ///
    /// Also resolves `"Apple <Name>"` (strictly restricted to `com.apple.*`
    /// bundles so third-party apps can never spoof it) and well-known macOS
    /// shorthand aliases (`"chrome"`, `"vs code"`, `"system preferences"`, etc.).
    static func installed(_ name: String, directories: [String] = OpenTarget.appDirectories(
        home: FileManager.default.homeDirectoryForCurrentUser.path
    )) -> OpenTarget? {
        let query = name.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, !query.contains("/"), !query.hasPrefix("~") else { return nil }
        if let exact = lookup(query, directories: directories) {
            return exact
        }
        let lower = query.lowercased()
        if lower.hasPrefix("apple ") {
            let rest = String(query.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty, let appleHit = lookup(rest, directories: directories, requireAppleBundle: true) {
                return appleHit
            }
        }
        if let alias = canonicalAliases[lower] {
            return lookup(alias.name, directories: directories, requireAppleBundle: alias.requireAppleBundle)
        }
        return nil
    }
}
