import ColleoClient
import ColleoCore
import SwiftUI

/// The optional sandboxes. This follows the brain's `rooms` command
/// (src/colleo/cli.py, src/colleo/rooms/panel.py): nothing is downloaded,
/// changed or deleted before the user presses a button.
final class RoomsModel: ObservableObject {
    struct Settings: Equatable, Decodable {
        var level = "closed"
        var size = "small"
        var off = false
        var idle_minutes = 10
        var delete_after_days = 0
    }

    struct Room: Equatable, Decodable, Identifiable {
        var id: String
        var name: String
        var owner = "you"
        var level: String
        var kind: String?
        var image: String
        var cpus: Int
        var memory_mb: Int
        var disk_gb: Int
        var archived: Double = 0
        var disk_used: Int = 0
        var allowed: [String] = []
        var on = false
    }

    struct Status: Equatable, Decodable {
        var why_not = ""
        var ready = false
        var size_mb = 0
        var settings = Settings()
        var cores = 8
        var memory_mb = 4096
        var sizes: [String: [Int]] = [:]
        var rooms: [Room] = []
    }

    enum Work: Equatable { case none, installing(Double), removing, busy }

    @Published private(set) var status: Status?
    @Published private(set) var work = Work.none
    @Published private(set) var problem: String?

    private var process: Process?
    /// The brain's command line for `rooms ...`; a fake tool in tests.
    var tool: ([String]) throws -> (executable: String, arguments: [String]) = {
        let c = try BrainProcess.tool($0)
        return (c.executable, c.arguments)
    }

    init(preview: Status? = nil) { status = preview }

    var idle: Bool { work == .none }
    /// Sizes from small to large that this computer can give to one room.
    var sizes: [String] {
        guard let s = status else { return [] }
        return s.sizes.filter { $0.value.count == 3 && $0.value[0] <= s.cores && $0.value[1] <= s.memory_mb }
            .sorted { $0.value[1] < $1.value[1] }.map(\.key)
    }

    func refresh() { run(["status"]) }
    func install() { run(["install"], as: .installing(0)) { [weak self] ok in if ok { self?.refresh() } } }
    func remove() { run(["remove"], as: .removing) { [weak self] ok in if ok { self?.refresh() } } }
    func set(_ name: String, _ value: String) { step(["do": "set", "name": name, "value": value]) }
    func level(_ room: Room, _ level: String) { step(["do": "level", "name": room.id, "level": level]) }
    func off(_ room: Room) { step(["do": "off", "name": room.id]) }
    func archive(_ room: Room) { step(["do": "done", "name": room.id]) }
    func delete(_ room: Room) { step(["do": "delete", "name": room.id]) }
    func resize(_ room: Room, cpus: Int, memoryGB: Int) {
        step(["do": "resize", "name": room.id, "size": ["cpus": cpus, "memory_gb": memoryGB, "disk_gb": room.disk_gb]])
    }
    func create(name: String, kind: String = "sandbox", image: String, level: String, size: String) {
        step(["do": "create", "name": name, "kind": kind, "image": image, "level": level, "size": size])
    }

    func cancel() {
        process?.terminate()
        process = nil
        work = .none
    }

    private func step(_ wish: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: wish, options: [.sortedKeys]) else { return }
        run(["do", String(decoding: d, as: UTF8.self)], as: .busy)
    }

    /// One line of the tool's output.
    func take(_ line: String) {
        if line.hasPrefix("progress "), let p = line.split(separator: " ").last.flatMap({ Double($0) }) {
            work = .installing(p)
        } else if line.hasPrefix("error ") {
            problem = String(line.dropFirst(6))
        } else if line.hasPrefix("{"), let s = try? JSONDecoder().decode(Status.self, from: Data(line.utf8)) {
            status = s
        }
    }

    /// Runs the tool off the main thread; its lines and `then` come on it, and
    /// not at all once cancelled.
    private func run(_ action: [String], as work: Work = .none, then: @escaping (Bool) -> Void = { _ in }) {
        guard process == nil, let cmd = try? tool(["rooms"] + action) else { return }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: cmd.executable)
        p.arguments = cmd.arguments
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        process = p
        self.work = work
        if work != .none { problem = nil }
        func onMain(_ f: @escaping () -> Void) {
            DispatchQueue.main.async { [weak self] in if self?.process === p { f() } }
        }
        DispatchQueue.global().async {
            var ok = false
            if (try? p.run()) != nil {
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

/// Settings > Sandboxes.
struct RoomsPane: View {
    @ObservedObject var rooms: RoomsModel
    /// Shows the form for a new one (screenshots only).
    var showsForm = false
    @ViewState private var adding = false
    @ViewState private var name = ""
    @ViewState private var image = "debian"
    @ViewState private var kind = "sandbox"
    @ViewState private var purpose = "try"
    @ViewState private var level = ""
    @ViewState private var size = ""
    @ViewState private var deleting: String?
    @Environment(\.onboardingStatic) private var isStatic

    static let levels = ["closed", "open", "local"]

    static func title(_ level: String) -> String {
        switch level {
        case "open": return "Open"
        case "local": return "Stays on this Mac"
        default: return "Closed"
        }
    }

    static func detail(_ level: String) -> String {
        switch level {
        case "open": return "Kept apart from your Mac, but with the whole internet."
        case "local": return "No internet at all, and only a model that runs on this Mac may work in it."
        default: return "Reaches only the usual download servers. Your team asks you for any other address."
        }
    }

    static func size(_ s: String) -> String {
        switch s {
        case "small": return "Small"
        case "medium": return "Medium"
        case "large": return "Large"
        default: return s
        }
    }

    var body: some View {
        let s = rooms.status ?? .init()
        VStack(alignment: .leading, spacing: 16) {
            install(s)
            if s.ready {
                list(s)
                SettingsSection("New sandboxes") {
                    SettingsCard {
                        VStack(spacing: 0) {
                            ForEach(Self.levels, id: \.self) { l in
                                choice(s.settings.level == l, Self.title(l), Self.detail(l)) { rooms.set("level", l) }
                                SettingsDivider()
                            }
                            SettingsRow("Size") { sizeMenu(s.settings.size) { rooms.set("size", $0) } }
                        }
                    }
                    Text("Your team chooses within these and asks you before it gives a sandbox more freedom. No sandbox can reach this Mac or your home network.")
                        .font(.caption).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                }
                SettingsMore {
                    SettingsCard {
                        VStack(spacing: 0) {
                            SettingsRow("Switch off after") {
                                menu("\(s.settings.idle_minutes) minutes", [5, 10, 30, 60].map { ("\($0)", "\($0) minutes") }) { rooms.set("idle_minutes", $0) }
                            }
                            SettingsDivider()
                            SettingsRow("Delete archived sandboxes") {
                                menu(days(s.settings.delete_after_days), [0, 7, 30, 90].map { ("\($0)", days($0)) }) { rooms.set("delete_after_days", $0) }
                            }
                            SettingsDivider()
                            SettingsRow(s.settings.off ? "Sandboxes are off" : "Your team may use sandboxes") {
                                Button(s.settings.off ? "Turn on" : "Turn off") { rooms.set("off", s.settings.off ? "false" : "true") }
                                    .buttonStyle(OBSecondaryButton()).disabled(!rooms.idle)
                            }
                            SettingsDivider()
                            SettingsRow("Remove the download. Your sandboxes stay on the disk") {
                                Button("Remove") { rooms.remove() }.buttonStyle(OBSecondaryButton()).disabled(!rooms.idle)
                            }
                        }
                    }
                }
            }
        }
        .onAppear { if !isStatic, rooms.idle { rooms.refresh() } }
    }

    private func days(_ n: Int) -> String { n == 0 ? "Never" : "After \(n) days" }

    // MARK: install

    private func install(_ s: RoomsModel.Status) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "shippingbox").font(.system(size: 17, weight: .semibold)).foregroundStyle(OB.actionText)
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(OB.action))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sandboxes").font(.system(.body, weight: .semibold)).foregroundStyle(OB.ink)
                    Text(line(s)).font(.callout).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                if case .installing = rooms.work {
                    Button("Cancel") { rooms.cancel() }.buttonStyle(OBTextButton()).obControl("Cancel", hint: "Stops the download")
                } else if s.ready {
                    OBStatusTag(on: !s.settings.off, onText: "Ready")
                } else if s.why_not.isEmpty {
                    Button("Install") { rooms.install() }.buttonStyle(OBPrimaryButton()).disabled(!rooms.idle)
                        .obControl("Install sandboxes", hint: "Downloads what your team needs for sandboxes")
                }
            }
            if case .installing(let p) = rooms.work { OBProgressBar(value: p) }
            if let why = rooms.problem {
                Text(verbatim: tr(why)).font(.callout).foregroundStyle(Theme.Palette.cutaway).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(OB.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(OB.line, lineWidth: 1))
    }

    private func line(_ s: RoomsModel.Status) -> String {
        if case .installing = rooms.work { return "Downloading. You can go on meanwhile." }
        if s.ready { return "Small Linux computers and virtual machines inside your Mac, where your team tries things out safely." }
        if !s.why_not.isEmpty { return tr(s.why_not) }
        return "Optional. Small Linux computers inside your Mac for risky or private work. About \(s.size_mb) MB."
    }

    // MARK: the list

    private func list(_ s: RoomsModel.Status) -> some View {
        SettingsSection("Your sandboxes") {
            SettingsCard {
                VStack(spacing: 0) {
                    ForEach(s.rooms.sorted { ($0.archived == 0 ? 0 : 1, $0.name) < ($1.archived == 0 ? 0 : 1, $1.name) }) { r in
                        row(r)
                        SettingsDivider()
                    }
                    if adding || showsForm { form(s) } else {
                        SettingsRow(s.rooms.isEmpty ? "None yet. Your team makes one when it needs it." : "Make one yourself") {
                            Button("New…") { (name, image, size, adding) = ("", "debian", s.settings.size, true); suggest("try") }
                                .buttonStyle(OBSecondaryButton()).disabled(!rooms.idle)
                        }
                    }
                }
            }
        }
    }

    private func row(_ r: RoomsModel.Room) -> some View {
        HStack(spacing: 12) {
            Circle().fill(r.on ? OB.ok : OB.line).frame(width: 8, height: 8).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: r.name).font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink)
                Text(verbatim: [r.kind == "vm" ? "Virtual machine" : nil, state(r), Self.title(r.level), "\(r.cpus) cores, \(gb(r.memory_mb))"].compactMap { $0.map(tr) }.joined(separator: " · ")).font(.caption).foregroundStyle(OB.ink2)
                Text("\(r.image.split(separator: "/").last.map(String.init) ?? r.image) · \(used(r.disk_used)) used").font(.caption).foregroundStyle(OB.ink2).lineLimit(1).truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if deleting == r.id {
                Button("Keep") { deleting = nil }.buttonStyle(OBTextButton())
                Button("Delete now") { deleting = nil; rooms.delete(r) }.buttonStyle(OBPrimaryButton()).disabled(!rooms.idle)
            } else if isStatic {
                Text("Change").font(.system(size: 13, weight: .medium)).foregroundStyle(OB.ink2)
            } else {
                Menu("Change") {
                    ForEach(Self.levels.filter { $0 != r.level }, id: \.self) { l in
                        Button(Self.title(l)) { rooms.level(r, l) }
                    }
                    Divider()
                    ForEach(rooms.sizes.compactMap { k in rooms.status?.sizes[k].map { (k, $0) } }, id: \.0) { _, v in
                        Button("\(v[0]) cores, \(v[1] / 1024) GB") { rooms.resize(r, cpus: v[0], memoryGB: v[1] / 1024) }
                    }
                    Divider()
                    if r.on { Button("Switch off") { rooms.off(r) } }
                    if r.archived == 0 { Button("Put into the archive") { rooms.archive(r) } }
                    Button("Delete…") { deleting = r.id }
                }
                .menuStyle(.borderlessButton).fixedSize().disabled(!rooms.idle)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func gb(_ mb: Int) -> String { "\((Double(mb) / 1024).formatted(.number.precision(.fractionLength(0...1)))) GB" }

    /// What it is for decides the rest; everything can still be changed.
    private func suggest(_ p: String) {
        purpose = p
        level = p == "private" ? "local" : "closed"
        kind = p == "server" ? "vm" : "sandbox"
    }

    private func state(_ r: RoomsModel.Room) -> String { r.on ? "On" : r.archived > 0 ? "In the archive" : "Off" }
    private func used(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    // MARK: a new one

    private func form(_ s: RoomsModel.Status) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                choice(purpose == "try", "Try something out", "Programs you do not trust, tests, experiments.") { suggest("try") }
                choice(purpose == "private", "Work on private files", "Nothing leaves this Mac. Needs a model that runs here.") { suggest("private") }
                choice(purpose == "server", "Run a whole system", "A virtual machine with its own services, for example for Docker. Starts slower.") { suggest("server") }
            }
            .padding(.horizontal, -14)
            if isStatic {
                Text(verbatim: name).font(.system(size: 13)).foregroundStyle(OB.ink)
            } else {
                TextField("Name, for example try-out", text: $name).textFieldStyle(.roundedBorder)
                TextField(kind == "vm" ? "System: debian, ubuntu or the address of a disk image" : "System: debian, ubuntu, alpine, python, node or an image address", text: $image).textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 14) {
                menu(Self.title(level), Self.levels.map { ($0, Self.title($0)) }) { level = $0 }
                sizeMenu(size) { size = $0 }
                Spacer(minLength: 0)
                Button("Cancel") { adding = false }.buttonStyle(OBTextButton())
                Button("Create") {
                    rooms.create(name: name.trimmingCharacters(in: .whitespaces), kind: kind, image: image.trimmingCharacters(in: .whitespaces), level: level, size: size)
                    adding = false
                }
                .buttonStyle(OBPrimaryButton()).disabled(!rooms.idle || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text(Self.detail(level)).font(.caption).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            if kind == "vm" {
                Text("Virtual machines are new and not tested yet. A sandbox is the safe choice.")
                    .font(.caption).foregroundStyle(OB.ink2).fixedSize(horizontal: false, vertical: true)
            }
            if kind == "vm", s.memory_mb < 8192 {
                Text("This Mac has little memory for a virtual machine. A sandbox is the better choice for most work.")
                    .font(.caption).foregroundStyle(Theme.Palette.cutaway).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
    }

    // MARK: parts

    private func sizeMenu(_ now: String, _ take: @escaping (String) -> Void) -> some View {
        func full(_ k: String) -> String {
            guard let v = rooms.status?.sizes[k], v.count == 3 else { return Self.size(k) }
            return "\(tr(Self.size(k))): \(v[0]) cores, \(v[1] / 1024) GB, \(v[2]) GB disk"
        }
        return menu(full(now), rooms.sizes.map { ($0, full($0)) }, take)
    }

    @ViewBuilder private func menu(_ now: String, _ options: [(String, String)], _ take: @escaping (String) -> Void) -> some View {
        if isStatic {
            Text(verbatim: tr(now)).font(.system(size: 13)).foregroundStyle(OB.ink2)
        } else {
            Menu(tr(now)) { ForEach(options, id: \.0) { o in Button(tr(o.1)) { take(o.0) } } }
                .menuStyle(.borderlessButton).fixedSize().disabled(!rooms.idle)
        }
    }

    private func choice(_ on: Bool, _ title: String, _ detail: String, _ take: @escaping () -> Void) -> some View {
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
        .buttonStyle(.plain).disabled(!rooms.idle)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}
