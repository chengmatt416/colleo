import AppKit
import CoreMedia
import ColleoCore
import ScreenCaptureKit
import SwiftUI

/// The live picture of the window the agent works in, also while other
/// windows cover it. Shown on this Mac only: the pixels go from the window
/// server to a layer, never to the brain or a file.
@MainActor
public final class PiPFeed: NSObject, ObservableObject {
    /// The window's frame in global points; nil: nothing to show yet.
    @Published public private(set) var window: CGRect? { didSet { cover() } }
    @Published public private(set) var hasPicture = false
    /// Password fields in that window, as fractions of it.
    @Published public private(set) var secure: [CGRect] = [] { didSet { cover() } }
    public let layer = CALayer()
    private var covers: [CALayer] = []

    /// Black over every password field, part of the picture itself: nothing
    /// that is drawn around it or moves it can uncover one.
    func cover() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while covers.count > secure.count { covers.removeLast().removeFromSuperlayer() }
        while covers.count < secure.count {
            let c = CALayer()
            c.backgroundColor = .black
            c.zPosition = 1
            layer.addSublayer(c)
            covers.append(c)
        }
        for (c, r) in zip(covers, Self.places(secure, window: window?.size, in: layer.bounds.size)) { c.frame = r }
    }

    /// Where the fields are in a layer that shows the whole window, as large
    /// as it fits and in its middle. Fractions count from the top, layers from the bottom.
    nonisolated static func places(_ fields: [CGRect], window: CGSize?, in size: CGSize) -> [CGRect] {
        guard let w = window, w.width > 0, w.height > 0 else { return fields.map { _ in CGRect(origin: .zero, size: size) } }
        let k = min(size.width / w.width, size.height / w.height), p = CGSize(width: w.width * k, height: w.height * k)
        let x = (size.width - p.width) / 2, y = (size.height - p.height) / 2
        return fields.map { CGRect(x: x + $0.minX * p.width, y: y + (1 - $0.maxY) * p.height, width: $0.width * p.width, height: $0.height * p.height).insetBy(dx: -1, dy: -1) }
    }
    public private(set) var pid: pid_t?
    /// Bigger picture and more of them.
    public var large = false { didSet { if large != oldValue { retune() } } }

    private var stream: SCStream?
    private var windowID: CGWindowID?
    private var output: Output?
    private var timer: Timer?
    private var looking = false
    /// The view is on screen and not fully covered. Nobody sees it otherwise, so nothing is read.
    var seen = true {
        didSet {
            guard seen != oldValue else { return }
            if seen { look() } else { endStream() }
        }
    }
    /// Sample screens only: also show a window on another Space.
    public static var anySpace = false
    private let queue = DispatchQueue(label: "colleo.pip", qos: .userInitiated)

    public override init() {
        super.init()
        layer.contentsGravity = .resizeAspect
        layer.masksToBounds = true
    }

    public func show(pid: pid_t) {
        guard pid != self.pid else { return }
        stop()
        self.pid = pid
        Self.all.add(self)
        // Another view of the same window already has a picture: start with it, never empty.
        if let f = Self.all.allObjects.first(where: { $0 !== self && $0.pid == pid && $0.hasPicture }) { take(f.layer.contents, f.window, f.secure) }
        else if let l = Self.left, l.pid == pid { take(l.contents, l.window, l.secure) }
        look()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
    }

    private static let all = NSHashTable<PiPFeed>.weakObjects()
    /// The picture of a view that just went, for the one that takes its place.
    private static var left: (pid: pid_t, contents: Any?, window: CGRect?, secure: [CGRect])?

    private func take(_ contents: Any?, _ window: CGRect?, _ secure: [CGRect]) {
        self.secure = secure
        self.window = window
        layer.contents = contents
        hasPicture = true
    }

    public func stop() {
        if let pid, hasPicture {
            Self.left = (pid, layer.contents, window, secure)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Self.left = nil }
        }
        timer?.invalidate()
        timer = nil
        endStream()
        pid = nil
        window = nil
        hasPicture = false
        secure = []
        layer.contents = nil
    }

    private func endStream() {
        output?.active = false
        output = nil
        stream?.stopCapture { _ in }
        stream = nil
        windowID = nil
    }

    /// The window to show: the app's frontmost normal one, wherever it is in
    /// the stack; its size and place can change, and another can come up.
    nonisolated static func pick(_ info: [[String: Any]], pid: pid_t) -> (id: CGWindowID, frame: CGRect)? {
        for w in info {
            guard (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (w[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b),
                  r.width >= 120, r.height >= 90 else { continue }
            return (id, r)
        }
        return nil
    }

    private func look() {
        guard let pid, seen, !looking else { return }
        looking = true
        let anySpace = Self.anySpace
        Task {
            defer { looking = false }
            let found = await Task.detached { () -> (CGWindowID, CGRect, [CGRect])? in
                guard let info = CGWindowListCopyWindowInfo(anySpace ? [.optionAll, .excludeDesktopElements] : [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
                      let (id, frame) = Self.pick(info, pid: pid) else { return nil }
                let secure = SecureFields.rects(pid: pid).filter { frame.intersects($0) }.map {
                    CGRect(x: ($0.minX - frame.minX) / frame.width, y: ($0.minY - frame.minY) / frame.height,
                           width: $0.width / frame.width, height: $0.height / frame.height)
                }
                return (id, frame, secure)
            }.value
            guard self.pid == pid, seen else { return }
            guard let (id, frame, fields) = found else { return }  // hidden or on another Space: keep the last picture
            if secure != fields { secure = fields }
            let resized = window?.size != frame.size
            if window != frame { window = frame }
            if id != windowID { await start(id) } else if resized { retune() }
        }
    }

    /// At most this many pictures a second; half in Low Power Mode.
    nonisolated static func pace(large: Bool, saving: Bool) -> CMTimeScale { (large ? 30 : 12) / (saving ? 2 : 1) }

    private func configuration() -> SCStreamConfiguration {
        let size = window?.size ?? CGSize(width: 800, height: 600)
        let edge: CGFloat = large ? 1800 : 640
        let k = min(2, edge / max(size.width, size.height))
        let cfg = SCStreamConfiguration()
        cfg.width = max(2, Int(size.width * k))
        cfg.height = max(2, Int(size.height * k))
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: Self.pace(large: large, saving: ProcessInfo.processInfo.isLowPowerModeEnabled))
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        cfg.queueDepth = 3
        return cfg
    }

    private func retune() { stream?.updateConfiguration(configuration()) { _ in } }

    private func start(_ id: CGWindowID) async {
        let asked = pid
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
              pid == asked, let w = content.windows.first(where: { $0.windowID == id }) else { return }
        endStream()
        let out = Output { [weak self] surface in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.layer.contents = surface
            CATransaction.commit()
            if !self.hasPicture { self.hasPicture = true }
        }
        let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: w), configuration: configuration(), delegate: nil)
        guard (try? s.addStreamOutput(out, type: .screen, sampleHandlerQueue: queue)) != nil else { return }
        windowID = id
        output = out
        stream = s
        do { try await s.startCapture() } catch { if stream === s { endStream() } }
    }

    private final class Output: NSObject, SCStreamOutput, @unchecked Sendable {
        let show: @MainActor (IOSurface) -> Void
        @MainActor var active = true
        init(_ show: @escaping @MainActor (IOSurface) -> Void) { self.show = show }
        func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen, sb.isValid, let pb = sb.imageBuffer,
                  let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return }
            nonisolated(unsafe) let s = unsafeBitCast(surface, to: IOSurface.self)
            DispatchQueue.main.async { MainActor.assumeIsolated { if self.active { self.show(s) } } }
        }
    }
}

/// The feed's layer in SwiftUI.
public struct PiPFeedView: NSViewRepresentable {
    let feed: PiPFeed
    public init(feed: PiPFeed) { self.feed = feed }

    public final class Host: NSView {
        var feed: PiPFeed?
        public override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            feed?.layer.frame = bounds
            CATransaction.commit()
            feed?.cover()
        }
        private var watch: NSObjectProtocol?
        public override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let w = watch { NotificationCenter.default.removeObserver(w); watch = nil }
            guard let window else { return }
            watch = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            }
            check()
        }
        private func check() {
            guard let window else { return }
            feed?.seen = window.occlusionState.contains(.visible) || !window.isVisible
        }
        public override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    public func makeNSView(context: Context) -> Host {
        let v = Host()
        v.wantsLayer = true
        v.layer?.addSublayer(feed.layer)
        v.feed = feed
        return v
    }
    public func updateNSView(_ v: Host, context: Context) { v.needsLayout = true }
}
