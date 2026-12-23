import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit
import VideoToolbox
import ColleoCore

/// The screen as real video for the phone that looks at it: as sharp as the
/// display, made by the Mac's own encoder, and only when something changed.
///
/// It shows what the pictures for the model show: the capturer's own filter
/// (Colleo's windows left out) and black in place of password fields. When
/// those cannot be found, nothing leaves. Private mode has no film.
/// Everything runs on `queue`.
final class PhoneFilm: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let longest = 2560
    /// Once the screen is still, the same picture again: each pass makes it sharper.
    static let polish = 5, still = 0.09

    private let capturer: ScreenCapturer
    private let fps: Int
    /// A packet for the phone: two bytes with the length of the head, the head, the picture.
    private let out: (Data) -> Void
    private let failed: () -> Void
    private let queue = DispatchQueue(label: "colleo.film", qos: .userInteractive)
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private var stream: SCStream?
    private var filter: SCContentFilter?
    private var encoder: VTCompressionSession?
    private var pool: CVPixelBufferPool?
    private var pace = FilmPace()
    private var last: CVPixelBuffer?
    private var pending = false
    private var number = 0
    private var wantsKey = true
    private var inside = 0
    private var passes = 0
    private var quiet: DispatchWorkItem?
    private var over = false
    /// Milliseconds from a picture on the screen to its packet, for tests.
    var timed: ((Double) -> Void)?
    private var shownAt = 0.0

    /// Nil where there is no film: Private mode, or no picture of the screen yet.
    init?(capturer: ScreenCapturer, fps: Int, out: @escaping (Data) -> Void, failed: @escaping () -> Void) {
        guard capturer.options.mode == .screen, !capturer.stopped, let f = capturer.snapshotFilter else { return nil }
        self.capturer = capturer
        self.fps = min(60, max(5, fps))
        self.out = out
        self.failed = failed
        filter = f
        super.init()
    }

    static func size(_ d: DisplayGeometry) -> (Int, Int) {
        let (w, h) = (d.widthPt * d.scale, d.heightPt * d.scale), k = min(1, Double(longest) / max(w, h, 1))
        return (max(2, Int(w * k) / 2 * 2), max(2, Int(h * k) / 2 * 2))
    }

    func start() {
        let (w, h) = Self.size(capturer.fullDisplay)
        queue.async { [self] in
            guard !over, let filter, makeEncoder(w, h) else { return fail() }
            let cfg = SCStreamConfiguration()
            cfg.width = w; cfg.height = h
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
            cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            cfg.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
            cfg.colorSpaceName = CGColorSpace.sRGB
            cfg.showsCursor = true
            cfg.queueDepth = 6
            let s = SCStream(filter: filter, configuration: cfg, delegate: self)
            stream = s
            do { try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue) } catch { return fail() }
            s.startCapture { [weak self] error in if error != nil { self?.queue.async { self?.fail() } } }
        }
    }

    /// Same windows as the pictures for the model, also after they changed.
    func follow() {
        guard let f = capturer.snapshotFilter else { return }
        queue.async { [self] in
            guard !over, f !== filter else { return }
            filter = f
            stream?.updateContentFilter(f) { _ in }
        }
    }

    func stop() {
        queue.async { [self] in end() }
    }

    /// The phone has shown picture `n`; `key`: it lost its place and needs a whole one.
    func seen(_ n: Int?, key: Bool) {
        queue.async { [self] in
            guard !over else { return }
            if key { wantsKey = true; pace.forget(); pending = last != nil }
            if let n, pace.shown(n, at: Self.now) { setRate() }
            if pending, let last { offer(last) }
        }
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    private func fail() {
        guard !over else { return }
        end()
        failed()
    }

    private func end() {
        over = true
        quiet?.cancel()
        stream?.stopCapture { _ in }
        stream = nil
        if let encoder { VTCompressionSessionInvalidate(encoder) }
        encoder = nil
        last = nil
    }

    // MARK: - Pictures

    func stream(_ stream: SCStream, didStopWithError error: Error) { queue.async { self.fail() } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, !over, sb.isValid, let pb = sb.imageBuffer else { return }
        let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
        guard (info?[.status] as? Int) == SCFrameStatus.complete.rawValue else { return }
        if timed != nil, let t = (info?[.displayTime] as? NSNumber)?.uint64Value { shownAt = CMClockMakeHostTimeFromSystemUnits(t).seconds }
        take(pb)
    }

    /// Only the encoder, without a stream: for tests, which bring their own pictures.
    func startEncoder(_ w: Int, _ h: Int) -> Bool { queue.sync { makeEncoder(w, h) } }
    func give(_ pb: CVPixelBuffer) { queue.async { self.take(pb) } }

    private func take(_ pb: CVPixelBuffer) {
        guard !over else { return }
        guard let safe = hidden(pb) else { last = nil; pending = false; return }  // cannot tell what is a password: nothing leaves
        last = safe
        passes = Self.polish
        offer(safe)
    }

    /// The picture without password fields, or nil when they cannot be found now.
    private func hidden(_ pb: CVPixelBuffer) -> CVPixelBuffer? {
        guard !capturer.stopped, case .mask(let fields) = capturer.secureFields(.screen(front: Apps.frontmost?.processIdentifier)) else { return nil }
        guard !fields.isEmpty else { return pb }
        var copy: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &copy) == kCVReturnSuccess, let copy else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        CVBufferPropagateAttachments(pb, copy)
        ci.render(ScreenCapturer.redacted(CIImage(cvPixelBuffer: pb), fields: fields, width: w, height: h, area: capturer.fullDisplay), to: copy)
        return copy
    }

    private func offer(_ pb: CVPixelBuffer) {
        guard inside < 2, pace.ready(at: Self.now) else { pending = true; return }
        pending = false
        encode(pb)
        quiet?.cancel()
        guard passes > 0 else { return }
        let again = DispatchWorkItem { [weak self] in
            guard let self, !self.over, let last = self.last, !self.capturer.stopped else { return }
            self.passes -= 1
            self.offer(last)
        }
        quiet = again
        queue.asyncAfter(deadline: .now() + Self.still, execute: again)
    }

    // MARK: - The encoder

    private func makeEncoder(_ w: Int, _ h: Int) -> Bool {
        let spec = [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true] as CFDictionary
        guard VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_H264,
                                         encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                         outputCallback: nil, refcon: nil, compressionSessionOut: &encoder) == noErr, let encoder else { return false }
        for (k, v) in [(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue as Any), (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse as Any),
                       (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_ConstrainedHigh_AutoLevel),
                       (kVTCompressionPropertyKey_ExpectedFrameRate, fps), (kVTCompressionPropertyKey_MaxKeyFrameInterval, 36_000),
                       (kVTCompressionPropertyKey_ColorPrimaries, kCMFormatDescriptionColorPrimaries_ITU_R_709_2),
                       (kVTCompressionPropertyKey_TransferFunction, kCMFormatDescriptionTransferFunction_sRGB),
                       (kVTCompressionPropertyKey_YCbCrMatrix, kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2)] as [(CFString, Any)] {
            VTSessionSetProperty(encoder, key: k, value: v as CFTypeRef)
        }
        setRate()
        let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelBufferWidthKey: w,
                          kCVPixelBufferHeightKey: h, kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]] as [CFString: Any]
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        return VTCompressionSessionPrepareToEncodeFrames(encoder) == noErr
    }

    private func setRate() {
        if let encoder { VTSessionSetProperty(encoder, key: kVTCompressionPropertyKey_AverageBitRate, value: pace.rate as CFNumber) }
    }

    private func encode(_ pb: CVPixelBuffer) {
        guard let encoder else { return }
        let key = wantsKey, began = Self.now
        wantsKey = false
        inside += 1
        let options = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(encoder, imageBuffer: pb, presentationTimeStamp: CMTime(seconds: began, preferredTimescale: 90_000),
                                                     duration: .invalid, frameProperties: options, infoFlagsOut: nil) { [weak self] status, _, sample in
            self?.queue.async { self?.encoded(status == noErr ? sample : nil, key: key, began: began) }
        }
        if status != noErr { fail() }
    }

    private func encoded(_ sample: CMSampleBuffer?, key: Bool, began: Double) {
        inside -= 1
        guard !over else { return }
        // A number only for what leaves: the phone takes a gap for a loss.
        guard let sample, let packet = Self.packet(sample, n: number + 1) else {
            // The encoder leaves pictures out to keep its rate. The newest one is tried again.
            if key { wantsKey = true }
            pending = true
            queue.asyncAfter(deadline: .now() + 0.025) { [weak self] in
                guard let self, !self.over, self.pending, let last = self.last else { return }
                self.offer(last)
            }
            return
        }
        number += 1
        pace.left(number, bytes: packet.count, at: began)
        out(packet)
        if let timed, passes == Self.polish { timed((CMClockGetTime(CMClockGetHostTimeClock()).seconds - shownAt) * 1000) }
        if pending, let last { offer(last) }
    }

    /// What the browser's decoder takes: AVC units with their lengths; a whole picture brings the decoder's set-up along.
    static func packet(_ sample: CMSampleBuffer, n: Int) -> Data? {
        guard let block = sample.dataBuffer, let format = sample.formatDescription else { return nil }
        let first = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]])?.first
        let key = first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
        var head: [String: Any] = ["t": "film", "n": n, "key": key]
        if key {
            guard let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
                  let avcc = atoms["avcC"] as? Data, avcc.count > 4 else { return nil }
            let size = CMVideoFormatDescriptionGetDimensions(format)
            head["avcc"] = avcc.base64EncodedString()
            head["codec"] = "avc1." + avcc.dropFirst().prefix(3).map { String(format: "%02x", $0) }.joined()
            head["w"] = size.width; head["h"] = size.height
        }
        guard let words = try? JSONSerialization.data(withJSONObject: head), let bytes = try? block.dataBytes() else { return nil }
        var d = Data([UInt8(words.count >> 8), UInt8(words.count & 255)])
        d.append(words); d.append(bytes)
        return d
    }
}
