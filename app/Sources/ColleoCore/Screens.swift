import CoreGraphics
import Foundation

/// What the user set a display aside for (Settings > Screens).
public enum ScreenRole: String, CaseIterable, Codable, Sendable {
    case none  // Colleo and the user share it
    case mine  // only the user's: agents never act or show anything there
    case dashboard  // the team's dashboard fills it
    case wall  // the windows agents work in, live, side by side
    case control  // the iPad app: an iPad used as a second screen gets it by itself
}

/// Which display is for what right now. With one display nothing is set
/// aside, whatever was chosen for it when others were connected.
public struct ScreenPlan: Equatable, Sendable {
    public struct Display: Equatable, Sendable {
        public var id: UInt32
        public var key: String  // stays the same when it is connected again
        public var isMain: Bool
        public var isPad: Bool
        public init(id: UInt32, key: String, isMain: Bool = false, isPad: Bool = false) {
            self.id = id
            self.key = key
            self.isMain = isMain
            self.isPad = isPad
        }

        /// An iPad connected with Sidecar, by the name macOS gives its screen.
        public static func isPad(named name: String) -> Bool {
            let n = name.lowercased()
            return ["sidecar", "ipad", "並行", "随航", "隨航"].contains { n.contains($0) }
        }
        /// What it is for while the user has not said.
        public var role: ScreenRole { isPad ? .control : .none }
    }

    public let roles: [UInt32: ScreenRole]
    /// Where agents work and the note, the island and previews appear.
    public let shared: UInt32?
    /// Displays agents never act on, look at or put a window on.
    public let reserved: Set<UInt32>

    public init(_ displays: [Display], chosen: [String: ScreenRole]) {
        guard displays.count > 1 else {
            roles = [:]
            shared = displays.first?.id
            reserved = []
            return
        }
        let ordered = displays.sorted { $0.isMain && !$1.isMain }
        var r: [UInt32: ScreenRole] = [:]
        for d in ordered { r[d.id] = chosen[d.key] ?? d.role }
        // Agents need somewhere to work: a free display, else a display that
        // only shows things, else the main one after all.
        let free = ordered.first { r[$0.id] == ScreenRole.none } ?? ordered.last { r[$0.id] != .mine } ?? ordered[0]
        if r[free.id] == .mine { r[free.id] = ScreenRole.none }
        roles = r
        shared = free.id
        reserved = Set(ordered.map(\.id).filter { r[$0] != ScreenRole.none && $0 != free.id })
    }

    public func role(_ id: UInt32) -> ScreenRole { roles[id] ?? .none }
}
