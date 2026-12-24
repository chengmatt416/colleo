// colleo-room: runs one room, a Linux computer of its own inside this Mac: a
// sandbox from a container image, or a whole virtual machine (vm.swift).
//
// It is started by Colleo and speaks JSON, one object per line. The first line
// on stdin describes the room (Room below); then requests follow (Request).
// Every answer carries the request's id. When stdin closes, because Colleo
// ended or was killed, the room is switched off: none stays behind.
//
// A room never gets a network card. Its only way out is the one socket Colleo
// names in `door`; without one there is no way out at all.
import Containerization
import ContainerizationExtras
import ContainerizationOCI
import Foundation

struct Room: Decodable, Sendable {
    var id: String
    var dir: String  // of this room: its disk, kept when it is archived
    var store: String  // images, shared by all rooms
    var kernel: String
    var vminit: String
    var image: String  // for a virtual machine the file of its disk image
    var kind: String?  // "vm", or a sandbox
    var cpus: Int
    var memoryMB: UInt64
    var diskGB: UInt64
    var door: String?  // the unix socket Colleo listens on
    var doorProgram: String?  // runs inside and leads to it
}

struct Request: Decodable, Sendable {
    var id: Int
    var `do`: String
    var argv: [String]?
    var cwd: String?
    var env: [String: String]?
    var limit: Int64?
    var from: String?
    var to: String?
}

/// One line at a time, whoever writes.
final class Out: @unchecked Sendable {
    private let lock = NSLock()

    func send(_ value: [String: Any]) {
        guard var line = try? JSONSerialization.data(withJSONObject: value) else { return }
        line.append(10)
        lock.withLock { try? FileHandle.standardOutput.write(contentsOf: line) }
    }
}

let out = Out()

/// What a program in the room prints, passed on as it comes.
struct Printed: Writer {
    let id: Int

    func write(_ data: Data) throws {
        if !data.isEmpty { out.send(["id": id, "out": data.base64EncodedString()]) }
    }

    func close() throws {}
}

struct Problem: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

/// Images are fetched and unpacked by one room at a time.
func alone<T>(_ store: URL, _ work: () async throws -> T) async throws -> T {
    let file = open(store.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard file >= 0 else { throw Problem("the images folder cannot be written") }
    defer { close(file) }
    while flock(file, LOCK_EX | LOCK_NB) != 0 {
        try await Task.sleep(for: .milliseconds(200))
    }
    return try await work()
}

func start(_ room: Room) async throws -> LinuxContainer {
    let files = FileManager.default
    let (dir, store) = (URL(filePath: room.dir), URL(filePath: room.store))
    for folder in [dir, store] {
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    let disk = dir.appending(path: "disk.ext4")
    var (manager, image) = try await alone(store) {
        let images = try ImageStore(path: store)
        let manager = try await ContainerManager(
            kernel: Kernel(path: URL(filePath: room.kernel), platform: .linuxArm),
            initfsReference: room.vminit, imageStore: images)
        if (try? await images.get(reference: room.image)) == nil {
            out.send(["state": "fetching"])
        }
        let image = try await images.get(reference: room.image, pull: true)
        if !files.fileExists(atPath: disk.path) {
            // Unpacked once per image and size, then cloned: a clone takes no space.
            let name = image.digest.replacingOccurrences(of: ":", with: "-") + "-\(room.diskGB).ext4"
            let master = store.appending(path: name)
            if !files.fileExists(atPath: master.path) {
                out.send(["state": "unpacking"])
                let part = store.appending(path: ".\(name).part")
                try? files.removeItem(at: part)
                _ = try await EXT4Unpacker(capacityInBytes: room.diskGB.gib()).unpack(image, for: .current, at: part)
                try files.moveItem(at: part, to: master)
            }
            try files.copyItem(at: master, to: disk)
        }
        return (manager, image)
    }
    out.send(["state": "starting"])
    let container = try await manager.create(
        room.id, image: image,
        rootfs: .block(format: "ext4", source: disk.path, destination: "/"),
        networking: false,
        vm: VMResources(cpus: room.cpus, memoryInBytes: room.memoryMB.mib() + VMResources.guestMemoryOverhead)
    ) { config in
        config.cpus = room.cpus
        config.memoryInBytes = room.memoryMB.mib()
        config.hostname = "room"
        config.hosts = .default
        config.interfaces = []
        config.useInit = true
        config.process.arguments = ["/bin/sh", "-c", "mkdir -p /work; while :; do sleep 3600; done"]
        config.process.workingDirectory = "/"
        config.process.user = .init()
        if let door = room.door {
            config.sockets = [.init(source: URL(filePath: door), destination: URL(filePath: "/run/colleo-door.sock"))]
        }
    }
    try await container.create()
    try await container.start()
    if room.door != nil, let program = room.doorProgram {
        try await container.copyIn(from: URL(filePath: program), to: URL(filePath: "/run/colleo-door"), mode: 0o755)
        let door = try await container.exec("door") { p in
            p.arguments = ["/run/colleo-door"]
        }
        try await door.start()
    }
    return container
}

/// The same requests, whichever kind of room.
enum Inside: Sendable {
    case sandbox(LinuxContainer, environment: [String])
    case machine(Machine)

    var environment: [String] {
        switch self {
        case .sandbox(_, let environment): return environment
        case .machine: return ["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", "HOME=/root", "USER=root", "LANG=C.UTF-8"]
        }
    }

    func off() async {
        switch self {
        case .machine(let m): await m.off()
        case .sandbox(let c, _):
            // Files are written out before the power goes.
            if let sync = try? await c.exec("sync", configuration: { $0.arguments = ["/bin/sh", "-c", "sync"] }) {
                try? await sync.start()
                _ = try? await sync.wait(timeoutInSeconds: 10)
            }
            try? await c.stop()
        }
    }
}

func run(_ request: Request, in machine: Machine, environment: [String]) async {
    let id = request.id
    do {
        switch request.do {
        case "exec":
            guard let argv = request.argv, !argv.isEmpty else { throw Problem("nothing to run") }
            let line = try await machine.connect(), limit = request.limit ?? 600
            running.add(id, line)
            defer { running.remove(id) }
            let late = Flag()
            let watch = Task {
                try await Task.sleep(for: .seconds(limit))
                late.set()
                line.hangUp()
            }
            defer { watch.cancel() }
            do {
                let env = environment + (request.env ?? [:]).map { "\($0.key)=\($0.value)" }
                let code = try await machine.run(line, argv, cwd: request.cwd ?? "/work", env: env) {
                    out.send(["id": id, "out": $0.base64EncodedString()])
                    return true
                }
                out.send(["id": id, "exit": code])
            } catch {
                guard late.on else { throw error }
                out.send(["id": id, "error": "it was still running after \(limit) seconds and was stopped", "late": true])
            }
        case "kill":
            running.line(id: Int(request.from ?? "") ?? -1)?.hangUp()
            out.send(["id": id, "ok": true])
        case "in", "out":
            guard let from = request.from, let to = request.to else { throw Problem("from and to are needed") }
            if request.do == "in" { try await machine.copyIn(from, to) } else { try await machine.copyOut(from, to) }
            out.send(["id": id, "ok": true])
        default:
            throw Problem("unknown request \(request.do)")
        }
    } catch {
        out.send(["id": id, "error": "\(error)"])
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var on: Bool { lock.withLock { value } }
}

func run(_ request: Request, in container: LinuxContainer, environment: [String]) async {
    let id = request.id
    do {
        switch request.do {
        case "exec":
            guard let argv = request.argv, !argv.isEmpty else { throw Problem("nothing to run") }
            let process = try await container.exec("run-\(id)") { p in
                p.arguments = argv
                p.workingDirectory = request.cwd ?? "/work"
                p.environmentVariables = environment + (request.env ?? [:]).map { "\($0.key)=\($0.value)" }
                p.stdout = Printed(id: id)
                p.stderr = Printed(id: id)
            }
            try await process.start()
            running.add(id, process)
            defer { running.remove(id) }
            let limit = request.limit ?? 600
            do {
                let status = try await process.wait(timeoutInSeconds: limit)
                out.send(["id": id, "exit": Int(status.exitCode)])
            } catch {
                // Everything it started goes with it when the room ends; this ends the program itself.
                try? await process.kill(.kill)
                out.send(["id": id, "error": "it was still running after \(limit) seconds and was stopped", "late": true])
            }
            try? await process.delete()
        case "kill":
            try await running.get(id: Int(request.from ?? "") ?? -1)?.kill(.kill)
            out.send(["id": id, "ok": true])
        case "in":
            guard let from = request.from, let to = request.to else { throw Problem("from and to are needed") }
            try await container.copyIn(from: URL(filePath: from), to: URL(filePath: to))
            out.send(["id": id, "ok": true])
        case "out":
            guard let from = request.from, let to = request.to else { throw Problem("from and to are needed") }
            try await container.copyOut(from: URL(filePath: from), to: URL(filePath: to))
            out.send(["id": id, "ok": true])
        default:
            throw Problem("unknown request \(request.do)")
        }
    } catch {
        out.send(["id": id, "error": "\(error)"])
    }
}

final class Running: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Int: LinuxProcess] = [:]
    private var lines: [Int: Line] = [:]
    func add(_ id: Int, _ l: Line) { lock.withLock { lines[id] = l } }
    func line(id: Int) -> Line? { lock.withLock { lines[id] } }
    func add(_ id: Int, _ p: LinuxProcess) { lock.withLock { all[id] = p } }
    func remove(_ id: Int) {
        lock.withLock {
            all[id] = nil
            lines[id] = nil
        }
    }
    func get(id: Int) -> LinuxProcess? { lock.withLock { all[id] } }
}

let running = Running()

func serve() async throws {
    let decoder = JSONDecoder()
    var lines = FileHandle.standardInput.bytes.lines.makeAsyncIterator()
    guard let first = try await lines.next() else { exit(2) }
    let room = try decoder.decode(Room.self, from: Data(first.utf8))
    let inside: Inside
    if room.kind == "vm" {
        let machine = try Machine(room)
        try await machine.start()
        inside = .machine(machine)
    } else {
        let container = try await start(room)
        inside = .sandbox(container, environment: container.config.process.environmentVariables)
    }
    var environment = inside.environment
    if room.door != nil {
        for name in ["http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "all_proxy", "ALL_PROXY"] {
            environment.append("\(name)=http://127.0.0.1:3128")
        }
        environment += ["no_proxy=localhost,127.0.0.1", "NO_PROXY=localhost,127.0.0.1"]
    }
    out.send(["state": "ready"])
    while let line = try await lines.next() {
        guard let request = try? decoder.decode(Request.self, from: Data(line.utf8)) else {
            out.send(["error": "that is no request"])
            continue
        }
        if request.do == "stop" { break }
        let env = environment
        Task {
            switch inside {
            case .sandbox(let c, _): await run(request, in: c, environment: env)
            case .machine(let m): await run(request, in: m, environment: env)
            }
        }
    }
    await inside.off()
    out.send(["state": "off"])
}

signal(SIGPIPE, SIG_IGN)
// Killed while a room starts, Colleo cannot close stdin in time to be noticed: its absence is.
let colleo = getppid()
Thread.detachNewThread {
    while getppid() == colleo { sleep(1) }
    exit(3)
}
do {
    try await serve()
    exit(0)
} catch {
    out.send(["state": "failed", "error": "\(error)"])
    exit(1)
}
