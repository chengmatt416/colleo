// A room that is a whole virtual machine: its own kernel and system services,
// from an official disk image. It has no network card either. The program
// `colleo-door vm` inside answers over vsock, a line only this engine has.
import Foundation
import Virtualization

private let workPort: UInt32 = 4000
private let doorPort: UInt32 = 3128

/// One program inside the machine; see rooms/door/src/vm.rs for the frames.
final class Line: @unchecked Sendable {
    private let fd: Int32
    private let lock = NSLock()
    private var open = true

    init(_ fd: Int32) { self.fd = fd }
    deinit { close(fd) }

    /// Ends the program with all it started, unless it ended by itself.
    func hangUp() {
        lock.withLock {
            if open { shutdown(fd, SHUT_RDWR) }
            open = false
        }
    }

    func send(_ kind: Character, _ body: Data = Data()) -> Bool {
        var all = Data([kind.asciiValue!])
        withUnsafeBytes(of: UInt32(body.count).littleEndian) { all.append(contentsOf: $0) }
        all.append(body)
        return pour(all, into: fd)
    }

    func next() -> (kind: Character, body: Data)? {
        guard let head = take(5) else { return nil }
        let n = head.dropFirst().reversed().reduce(0) { $0 << 8 | Int($1) }
        guard n <= 1 << 20, let body = n == 0 ? Data() : take(n) else { return nil }
        return (Character(UnicodeScalar(head[0])), body)
    }

    private func take(_ n: Int) -> Data? {
        var all = Data(count: n), got = 0
        while got < n {
            let r = all.withUnsafeMutableBytes { read(fd, $0.baseAddress! + got, n - got) }
            if r <= 0 { if r < 0, errno == EINTR { continue }; return nil }
            got += r
        }
        return all
    }
}

/// Writes all of it, or says that nobody reads any more.
func pour(_ data: Data, into fd: Int32) -> Bool {
    data.withUnsafeBytes { b in
        var at = 0
        while at < b.count {
            let n = write(fd, b.baseAddress! + at, b.count - at)
            if n < 0 { if errno == EINTR { continue }; return false }
            at += n
        }
        return true
    }
}

/// Everything from one end to the other, until it ends.
private func pump(_ from: Int32, _ to: Int32) {
    var b = Data(count: 64 * 1024)
    while true {
        let n = b.withUnsafeMutableBytes { read(from, $0.baseAddress!, $0.count) }
        if n < 0, errno == EINTR { continue }
        if n <= 0 || !pour(b.prefix(n), into: to) { return }
    }
}

final class Machine: NSObject, VZVirtioSocketListenerDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "vm")
    private let vm: VZVirtualMachine
    private let door: String?
    private let listener = VZVirtioSocketListener()

    init(_ room: Room) throws {
        guard VZVirtualMachine.isSupported else { throw Problem("this Mac cannot run virtual machines") }
        let files = FileManager.default, dir = URL(filePath: room.dir)
        try files.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let disk = dir.appending(path: "disk.raw")
        if !files.fileExists(atPath: disk.path) {
            out.send(["state": "unpacking"])
            let part = dir.appending(path: ".disk.part")
            try? files.removeItem(at: part)
            try files.copyItem(at: URL(filePath: room.image), to: part)  // a clone: it takes no space
            let h = try FileHandle(forUpdating: part)
            let want = room.diskGB << 30
            if try h.seekToEnd() < want { try h.truncate(atOffset: want) }
            try h.close()
            try files.moveItem(at: part, to: disk)
        }
        let c = VZVirtualMachineConfiguration()
        c.cpuCount = min(max(room.cpus, VZVirtualMachineConfiguration.minimumAllowedCPUCount), VZVirtualMachineConfiguration.maximumAllowedCPUCount)
        c.memorySize = min(max(room.memoryMB << 20, VZVirtualMachineConfiguration.minimumAllowedMemorySize), VZVirtualMachineConfiguration.maximumAllowedMemorySize)
        let platform = VZGenericPlatformConfiguration(), who = dir.appending(path: "machine")
        if let d = try? Data(contentsOf: who), let id = VZGenericMachineIdentifier(dataRepresentation: d) {
            platform.machineIdentifier = id
        } else {
            try platform.machineIdentifier.dataRepresentation.write(to: who)
        }
        c.platform = platform
        let boot = VZEFIBootLoader(), vars = dir.appending(path: "efi")
        boot.variableStore = files.fileExists(atPath: vars.path)
            ? VZEFIVariableStore(url: vars) : try VZEFIVariableStore(creatingVariableStoreAt: vars)
        c.bootLoader = boot
        c.storageDevices = [
            VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(
                url: disk, readOnly: false, cachingMode: .automatic, synchronizationMode: .fsync)),
            VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(
                url: try Self.seed(room, in: dir), readOnly: true)),
        ]
        c.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        c.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]
        c.socketDevices = [VZVirtioSocketDeviceConfiguration()]
        c.networkDevices = []
        // What it says while it starts, for when it does not.
        let console = VZVirtioConsoleDeviceSerialPortConfiguration()
        console.attachment = try VZFileSerialPortAttachment(url: dir.appending(path: "console.log"), append: false)
        c.serialPorts = [console]
        try c.validate()
        door = room.door
        vm = VZVirtualMachine(configuration: c, queue: queue)
        super.init()
        listener.delegate = self
    }

    /// The small second disk cloud images read at their first start.
    private static func seed(_ room: Room, in dir: URL) throws -> URL {
        let files = FileManager.default, from = dir.appending(path: "seed"), to = dir.appending(path: "seed.iso")
        guard let program = room.doorProgram else { throw Problem("a part of the installation is missing") }
        try? files.removeItem(at: from)
        try? files.removeItem(at: to)
        try files.createDirectory(at: from, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: from) }
        try files.copyItem(at: URL(filePath: program), to: from.appending(path: "colleo-door"))
        let proxy = "http://127.0.0.1:3128"
        for (name, text) in [
            "meta-data": "instance-id: \(room.id)\nlocal-hostname: room\n",
            "network-config": "version: 2\nethernets: {}\n",
            "user-data": """
                #cloud-config
                bootcmd:
                  - [sh, -c, "mkdir -p /run/colleo && mount -r -L cidata /run/colleo; sh /run/colleo/setup.sh"]
                """ + "\n",
            "setup.sh": """
                mkdir -p /work /usr/local/bin /etc/systemd/system.conf.d
                cp /run/colleo/colleo-door /usr/local/bin/.colleo-door && chmod 755 /usr/local/bin/.colleo-door
                mv /usr/local/bin/.colleo-door /usr/local/bin/colleo-door
                cp /run/colleo/colleo.service /etc/systemd/system/colleo.service
                cp /run/colleo/proxy.conf /etc/systemd/system.conf.d/colleo.conf
                [ -d /etc/apt/apt.conf.d ] && cp /run/colleo/apt.conf /etc/apt/apt.conf.d/90colleo
                systemctl daemon-reload
                systemctl enable colleo.service
                systemctl start --no-block colleo.service
                """ + "\n",
            "colleo.service": """
                [Unit]
                Description=Colleo works in this machine
                [Service]
                ExecStart=/usr/local/bin/colleo-door vm
                Restart=always
                RestartSec=1
                KillMode=process
                [Install]
                WantedBy=multi-user.target
                """ + "\n",
            "proxy.conf": "[Manager]\nDefaultEnvironment=\"HTTP_PROXY=\(proxy)\" \"HTTPS_PROXY=\(proxy)\" \"NO_PROXY=localhost,127.0.0.1\"\n",
            "apt.conf": "Acquire::http::Proxy \"\(proxy)\";\nAcquire::https::Proxy \"\(proxy)\";\n",
        ] {
            try Data(text.utf8).write(to: from.appending(path: name))
        }
        let p = Process()
        p.executableURL = URL(filePath: "/usr/bin/hdiutil")
        p.arguments = ["makehybrid", "-quiet", "-iso", "-joliet", "-default-volume-name", "cidata", "-o", to.path, from.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Problem("the start disk could not be made") }
        return to
    }

    func start() async throws {
        out.send(["state": "starting"])
        try await withCheckedThrowingContinuation { (go: CheckedContinuation<Void, Error>) in
            queue.async {
                if self.door != nil, let s = self.vm.socketDevices.first as? VZVirtioSocketDevice {
                    s.setSocketListener(self.listener, forPort: doorPort)
                }
                self.vm.start { go.resume(with: $0) }
            }
        }
        // The first start sets the system up; later ones take seconds.
        let end = ContinuousClock.now + .seconds(300)
        while ContinuousClock.now < end {
            if queue.sync(execute: { vm.state }) != .running { break }
            if let line = try? await connect(), (try? await run(line, ["/bin/true"], cwd: "/", env: [])) == 0 { return }
            try await Task.sleep(for: .milliseconds(300))
        }
        await off()
        throw Problem("the system in the virtual machine did not start. Its image may not be made for virtual machines on Apple silicon")
    }

    func connect() async throws -> Line {
        try await withCheckedThrowingContinuation { (go: CheckedContinuation<Line, Error>) in
            queue.async {
                guard let s = self.vm.socketDevices.first as? VZVirtioSocketDevice else {
                    return go.resume(throwing: Problem("no line into the virtual machine"))
                }
                s.connect(toPort: workPort) { r in
                    go.resume(with: r.flatMap { c in
                        let fd = fcntl(c.fileDescriptor, F_DUPFD_CLOEXEC, 0)
                        c.close()
                        return fd < 0 ? .failure(Problem("the line into the virtual machine broke")) : .success(Line(fd))
                    })
                }
            }
        }
    }

    /// Runs one program to its end; `input` is a file or pipe it reads.
    func run(
        _ line: Line, _ argv: [String], cwd: String, env: [String], input: Int32? = nil,
        print: @escaping @Sendable (Data) -> Bool = { _ in true }
    ) async throws -> Int {
        guard !(argv + env + [cwd]).contains(where: { $0.contains("\0") }) else { throw Problem("a zero character cannot be passed on") }
        let about = Data(([cwd, "\(argv.count)"] + argv + env).map { $0 + "\0" }.joined().utf8)
        guard about.count < 1 << 20 else { throw Problem("the command is too long") }
        return try await withCheckedThrowingContinuation { go in
            Thread.detachNewThread {
                guard line.send("p", about) else { return go.resume(throwing: Problem("the line into the virtual machine broke")) }
                if let input {
                    Thread.detachNewThread {
                        var b = Data(count: 64 * 1024)
                        while true {
                            let n = b.withUnsafeMutableBytes { read(input, $0.baseAddress!, $0.count) }
                            if n < 0, errno == EINTR { continue }
                            if n <= 0 || !line.send("i", b.prefix(n)) { break }
                        }
                        _ = line.send("c")
                        close(input)
                    }
                } else {
                    _ = line.send("c")
                }
                while let (kind, body) = line.next() {
                    switch kind {
                    case "o": if !print(body) { line.hangUp() }
                    case "x":
                        line.hangUp()
                        return go.resume(returning: Int(String(decoding: body, as: UTF8.self)) ?? -1)
                    case "e":
                        line.hangUp()
                        return go.resume(throwing: Problem(String(decoding: body, as: UTF8.self)))
                    default: break
                    }
                }
                line.hangUp()
                go.resume(throwing: Problem("it was stopped"))
            }
        }
    }

    // MARK: files

    private func ask(_ argv: [String], input: Int32? = nil, print: @escaping @Sendable (Data) -> Bool = { _ in true }) async throws -> Int {
        try await run(try await connect(), argv, cwd: "/", env: ["PATH=/usr/sbin:/usr/bin:/sbin:/bin"], input: input, print: print)
    }

    func copyIn(_ from: String, _ to: String) async throws {
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: from, isDirectory: &folder) else { throw Problem("there is no \(from)") }
        if folder.boolValue {
            let pipe = Pipe(), tar = Process()
            tar.executableURL = URL(filePath: "/usr/bin/tar")
            tar.arguments = ["--no-mac-metadata", "--no-xattrs", "--uid", "0", "--gid", "0", "-cf", "-", "-C", from, "."]
            tar.standardOutput = pipe
            tar.standardError = FileHandle.nullDevice
            try tar.run()
            let input = dup(pipe.fileHandleForReading.fileDescriptor)
            try? pipe.fileHandleForWriting.close()
            let code = try await ask(["/bin/sh", "-c", "mkdir -p \"$1\" && tar -xf - -C \"$1\"", "sh", to], input: input)
            try? pipe.fileHandleForReading.close()
            tar.waitUntilExit()
            guard code == 0, tar.terminationStatus == 0 else { throw Problem("\(to) could not be written") }
        } else {
            let input = open(from, O_RDONLY | O_CLOEXEC)
            guard input >= 0 else { throw Problem("\(from) cannot be read") }
            let mode = access(from, X_OK) == 0 ? "755" : "644"
            let code = try await ask(["/bin/sh", "-c", "mkdir -p \"$(dirname \"$1\")\" && cat >\"$1\" && chmod \"$2\" \"$1\"", "sh", to, mode], input: input)
            guard code == 0 else { throw Problem("\(to) could not be written") }
        }
    }

    func copyOut(_ from: String, _ to: String) async throws {
        switch try await ask(["/bin/sh", "-c", "[ -d \"$1\" ] && exit 10; [ -f \"$1\" ] && exit 11; exit 12", "sh", from]) {
        case 10:
            try FileManager.default.createDirectory(atPath: to, withIntermediateDirectories: true)
            // macOS's tar refuses paths that lead out of the folder and never follows links while it unpacks.
            let pipe = Pipe(), tar = Process()
            tar.executableURL = URL(filePath: "/usr/bin/tar")
            tar.arguments = ["--no-same-owner", "--no-same-permissions", "-xf", "-", "-C", to]
            tar.standardInput = pipe
            tar.standardError = FileHandle.nullDevice
            try tar.run()
            try? pipe.fileHandleForReading.close()
            let into = pipe.fileHandleForWriting.fileDescriptor
            let code = try await ask(["tar", "-cf", "-", "-C", from, "."]) { pour($0, into: into) }
            try? pipe.fileHandleForWriting.close()
            tar.waitUntilExit()
            guard code == 0, tar.terminationStatus == 0 else { throw Problem("\(from) could not be copied") }
        case 11:
            let file = open(to, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard file >= 0 else { throw Problem("\(to) cannot be written") }
            defer { close(file) }
            guard try await ask(["cat", "--", from], print: { pour($0, into: file) }) == 0 else { throw Problem("\(from) could not be copied") }
        default: throw Problem("there is no \(from)")
        }
    }

    // MARK: the door and the end

    func listener(_: VZVirtioSocketListener, shouldAcceptNewConnection c: VZVirtioSocketConnection, from _: VZVirtioSocketDevice) -> Bool {
        guard let door else { return false }
        let (inside, outside) = (fcntl(c.fileDescriptor, F_DUPFD_CLOEXEC, 0), socket(AF_UNIX, SOCK_STREAM, 0))
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        let fits = withUnsafeMutableBytes(of: &a.sun_path) { to in
            let from = Array(door.utf8) + [0]
            guard from.count <= to.count else { return false }
            to.copyBytes(from: from)
            return true
        }
        let ok = inside >= 0 && outside >= 0 && fits && withUnsafePointer(to: &a) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(outside, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        } == 0
        guard ok else {
            if inside >= 0 { close(inside) }
            if outside >= 0 { close(outside) }
            return false
        }
        Thread.detachNewThread {
            let up = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                pump(inside, outside)
                shutdown(outside, SHUT_WR)
                up.signal()
            }
            pump(outside, inside)
            shutdown(inside, SHUT_RDWR)
            up.wait()
            close(inside)
            close(outside)
        }
        return true
    }

    /// Asks the system to end, so its files are whole; then the power goes.
    func off() async {
        if queue.sync(execute: { vm.state }) == .running {
            if let line = try? await connect() {
                _ = try? await run(line, ["/bin/sh", "-c", "sync; systemctl poweroff --no-block"], cwd: "/", env: ["PATH=/usr/sbin:/usr/bin:/sbin:/bin"])
            }
            for _ in 0..<40 where queue.sync(execute: { vm.state }) == .running {
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        await withCheckedContinuation { (go: CheckedContinuation<Void, Never>) in
            queue.async {
                guard self.vm.canStop else { return go.resume() }
                self.vm.stop { _ in go.resume() }
            }
        }
    }
}
