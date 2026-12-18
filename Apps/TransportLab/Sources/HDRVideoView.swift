import SwiftUI
import AVFoundation
import WebRTC
#if os(iOS)
import CoreImage
import ImageIO
#endif

/// One bounded latest-frame slot per view. enqueue is an API submission, never a display timestamp.
final class SampleBufferRenderer: NSObject, RTCVideoRenderer, PresentationObserver {
    let layer = AVSampleBufferDisplayLayer()
    private(set) var track: RTCVideoTrack?
    private let lock = NSLock()
    private let schedule: (@escaping () -> Void) -> Void
    // Updated by the owning surface during layout; conversion runs on the main queue.
    var targetPixelSize: CGSize?
    private var surfacePixelRect:CGRect?
    func recordSurface(pixelRect:CGRect?) {
        lock.lock();surfacePixelRect=pixelRect;lock.unlock()
    }
    #if os(iOS)
    private static let thumbnailQueue = DispatchQueue(label: "kkremote.minimap.thumbnail", qos: .utility)
    private static let thumbnailContext = CIContext(options: [.cacheIntermediates: false])
    var entranceFrameRequest: MiniPadFrameRequest?
    private var submittedEntrance: UUID?
    private var lastDisplayedBuffer: CVPixelBuffer?
    private var lastNativeSize: CGSize?
    weak var snapshotController: MiniPadVideoSnapshotController?
    #endif
    private let imageTransform:((CVPixelBuffer,CGSize?)->CVPixelBuffer?)?
    private struct Pending {
        let frame: RTCVideoFrame
        let arrivalNs: UInt64
        let telemetry: ReceiverTelemetry?
        let observerID: String
    }
    private final class Binding: NSObject, RTCVideoRenderer {
        weak var owner: SampleBufferRenderer?
        let generation: UInt64
        let telemetry: ReceiverTelemetry?
        let observerID: String
        init(_ owner: SampleBufferRenderer, _ generation: UInt64, _ telemetry: ReceiverTelemetry?, _ observerID: String) {
            self.owner = owner; self.generation = generation; self.telemetry = telemetry; self.observerID = observerID
        }
        func setSize(_ size: CGSize) {}
        func renderFrame(_ frame: RTCVideoFrame?) {
            owner?.receive(frame, generation: generation, telemetry: telemetry, observerID: observerID)
        }
    }
    private var binding: Binding?
    private var generation: UInt64 = 0
    private var latest: Pending?
    private var scheduled = false, stopped = false
    private var telemetry: ReceiverTelemetry?
    private var state = PresentationSample(observerID: UUID().uuidString)
    private var waits: [Double] = []
    var diagnosticOwner: ReceiverTelemetry? { lock.lock(); defer { lock.unlock() }; return telemetry }
    init(telemetry: ReceiverTelemetry? = nil, schedule: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) }, imageTransform:((CVPixelBuffer,CGSize?)->CVPixelBuffer?)? = nil) {
        self.imageTransform=imageTransform
        self.telemetry = telemetry; self.schedule = schedule
        super.init(); layer.videoGravity = .resizeAspect
        telemetry?.addPresentation(self)
    }
    func bind(_ next: RTCVideoTrack) {
        guard track !== next else { return }
        if let binding { track?.remove(binding) }
        let context = PresentationDiagnostics.lookup(next)
        lock.lock()
        if let latest { record(.displayDrop, latest, reason: "rebind_pending"); state.cancelled += 1 }
        telemetry?.trace?.record(.displayStop, reason: "rebind", observerID: state.observerID)
        generation += 1; latest = nil; scheduled = false; stopped = false
        #if os(iOS)
        lastDisplayedBuffer = nil; lastNativeSize = nil
        #endif
        telemetry = context; state = PresentationSample(observerID: UUID().uuidString); waits.removeAll()
        let proxy = Binding(self, generation, context, state.observerID)
        context?.trace?.record(.displayBind, observerID: state.observerID)
        lock.unlock()
        layer.sampleBufferRenderer.flush()
        context?.addPresentation(self)
        binding = proxy; track = next; next.add(proxy)
    }
    func setSize(_ size: CGSize) {}
    func renderFrame(_ frame: RTCVideoFrame?) {
        lock.lock(); let token = generation, context = telemetry, id = state.observerID; lock.unlock()
        receive(frame, generation: token, telemetry: context, observerID: id)
    }
    private func receive(_ frame: RTCVideoFrame?, generation token: UInt64, telemetry context: ReceiverTelemetry?, observerID: String) {
        guard let frame else { return }
        let item = Pending(frame: frame, arrivalNs: DispatchTime.now().uptimeNanoseconds, telemetry: context, observerID: observerID)
        lock.lock()
        record(.displayInput, item, at: item.arrivalNs)
        guard !stopped, generation == token else {
            state.staleCallbacks += 1; record(.displayDrop, item, reason: "stale_binding_or_stopped"); lock.unlock(); return
        }
        state.received += 1
        if let old = latest { state.replaced += 1; record(.displayDrop, old, reason: "latest_replaced") }
        latest = item
        let needsSchedule = !scheduled; scheduled = true
        lock.unlock()
        if needsSchedule { schedule { [weak self] in self?.displayLatest(generation: token) } }
    }
    private func record(_ stage: FrameTrace.Stage, _ item: Pending, reason: String? = nil, status: Int? = nil, at: UInt64? = nil) {
        item.telemetry?.trace?.record(stage, ptsNs: item.frame.timeStampNs, rtp: UInt32(bitPattern: item.frame.timeStamp),
                                      reason: reason, status: status, observerID: item.observerID, at: at)
    }
    private func displayLatest(generation token: UInt64) {
        lock.lock()
        guard !stopped, generation == token else { lock.unlock(); return }
        let item = latest; latest = nil; scheduled = false
        if let item {
            let now = DispatchTime.now().uptimeNanoseconds
            waits.append(Double(now - item.arrivalNs) / 1e6)
            if waits.count > 600 { waits.removeFirst(waits.count - 600) }
            record(.displayMainDequeue, item, at: now)
        }
        lock.unlock()
        guard let item else { return }
        func drop(_ reason: String, _ status: Int? = nil) {
            lock.lock(); state.failures += 1; lock.unlock()
            record(.displayDrop, item, reason: reason, status: status)
        }
        guard let native = item.frame.buffer as? RTCCVPixelBuffer else { drop("unsupported_frame_buffer"); return }
        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed {
            lock.lock(); state.failures += 1; lock.unlock()
            record(.displayFailure, item, reason: "display_layer_failed_flush", status: (renderer.error as NSError?)?.code)
            renderer.flush()
        }
        guard renderer.isReadyForMoreMediaData else {
            lock.lock(); state.backpressureDrops += 1; lock.unlock()
            record(.displayDrop, item, reason: "display_backpressure"); return
        }
        var format: CMVideoFormatDescription?
        let displayBuffer:CVPixelBuffer
        if let imageTransform {
            guard let converted=imageTransform(native.pixelBuffer,targetPixelSize) else { drop("display_conversion_unavailable");return }
            displayBuffer=converted
        } else { displayBuffer=native.pixelBuffer }
        let formatStatus = CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: displayBuffer, formatDescriptionOut: &format)
        guard formatStatus == noErr, let format else { drop("display_format_create", Int(formatStatus)); return }
        // WebRTC owns playout scheduling; do not introduce a second timestamp-driven queue.
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: displayBuffer,
            formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        guard sampleStatus == noErr, let sample else { drop("display_sample_create", Int(sampleStatus)); return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        renderer.enqueue(sample)
        #if os(iOS)
        let nativeSize = CGSize(width: CVPixelBufferGetWidth(native.pixelBuffer), height: CVPixelBufferGetHeight(native.pixelBuffer))
        lock.lock()
        lastDisplayedBuffer = displayBuffer
        lastNativeSize = nativeSize
        lock.unlock()
        if let request = entranceFrameRequest, request.track === track, submittedEntrance != request.id {
            submittedEntrance = request.id
            request.encode(displayBuffer, nativeSize: nativeSize)
        }
        #endif
        record(.displayEnqueue, item, reason: "api_submission_not_presentation")
        lock.lock(); state.enqueued += 1;state.outputWidth=CVPixelBufferGetWidth(displayBuffer);state.outputHeight=CVPixelBufferGetHeight(displayBuffer); lock.unlock()
    }
    func diagnosticSnapshot() -> PresentationSample {
        lock.lock(); defer { lock.unlock() }
        var result = state; result.active = !stopped; result.pending = latest == nil ? 0 : 1
        if let r=surfacePixelRect {
            result.surfacePixelX=r.minX;result.surfacePixelY=r.minY
            result.surfacePixelWidth=r.width;result.surfacePixelHeight=r.height
            if let w=result.outputWidth,let h=result.outputHeight {
                result.pixelOneToOne=abs(r.width-Double(w))<0.001 && abs(r.height-Double(h))<0.001 &&
                    abs(r.minX-r.minX.rounded())<0.001 && abs(r.minY-r.minY.rounded())<0.001
            }
        }
        if !waits.isEmpty {
            result.mainQueueWaitMillisecondsP95 = waits.sorted()[Int(ceil(Double(waits.count) * 0.95)) - 1]
            result.mainQueueWaitMillisecondsMax = waits.max()
        }
        return result
    }
    func snapshot() -> [String: Int] {
        let value = diagnosticSnapshot()
        return ["received": value.received, "enqueued": value.enqueued, "replaced": value.replaced,
                "backpressureDrops": value.backpressureDrops, "displayFailures": value.failures]
    }
    func endMedia() { stop() }
    func stop() {
        lock.lock()
        if stopped { lock.unlock(); return }
        stopped = true; generation += 1
        if let latest { record(.displayDrop, latest, reason: "media_stop_pending"); state.cancelled += 1 }
        latest = nil; scheduled = false
        #if os(iOS)
        lastDisplayedBuffer = nil; lastNativeSize = nil
        #endif
        telemetry?.trace?.record(.displayStop, reason: "media_stop", observerID: state.observerID)
        lock.unlock()
        if let binding { track?.remove(binding) }; binding = nil; track = nil
        layer.sampleBufferRenderer.flush()
    }
    #if os(iOS)
    func captureLatestSnapshot(sourceAspect: CGFloat? = nil) -> UIImage? {
        lock.lock()
        let buffer = lastDisplayedBuffer
        let nativeSize = lastNativeSize
        lock.unlock()
        guard let buffer else { return nil }
        let image = CIImage(cvPixelBuffer: buffer)
        let extent = image.extent
        guard !extent.isEmpty else { return nil }
        let targetImage: CIImage
        if let aspect = sourceAspect ?? entranceFrameRequest?.sourceAspect,
           aspect.isFinite, aspect > 0,
           let nativeSize, nativeSize.width > 0, nativeSize.height > 0 {
            let width = min(nativeSize.width, nativeSize.height * aspect)
            let height = width / aspect
            let w = extent.width * width / nativeSize.width
            let h = extent.height * height / nativeSize.height
            let crop = CGRect(x: extent.minX, y: extent.maxY - h, width: w, height: h).intersection(extent)
            targetImage = crop.isEmpty ? image : image.cropped(to: crop)
        } else {
            targetImage = image
        }
        let context = CIContext(options: [.cacheIntermediates: false])
        guard let cgImage = context.createCGImage(targetImage, from: targetImage.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    func captureThumbnail(
        maxDimension: CGFloat = 160,
        sourceAspect: CGFloat? = nil,
        completion: @escaping (UIImage?) -> Void
    ) {
        lock.lock()
        let buffer = lastDisplayedBuffer
        let nativeSize = lastNativeSize
        let resolvedAspect = sourceAspect ?? entranceFrameRequest?.sourceAspect
        lock.unlock()
        guard let buffer else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        Self.thumbnailQueue.async {
            autoreleasepool {
                let image = CIImage(cvPixelBuffer: buffer)
                let extent = image.extent
                guard !extent.isEmpty else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                let targetImage: CIImage
                if let aspect = resolvedAspect, aspect.isFinite, aspect > 0,
                   let nativeSize, nativeSize.width > 0, nativeSize.height > 0 {
                    let width = min(nativeSize.width, nativeSize.height * aspect)
                    let height = width / aspect
                    let w = extent.width * width / nativeSize.width
                    let h = extent.height * height / nativeSize.height
                    let crop = CGRect(x: extent.minX, y: extent.maxY - h, width: w, height: h).intersection(extent)
                    targetImage = crop.isEmpty ? image : image.cropped(to: crop)
                } else {
                    targetImage = image
                }
                let targetExtent = targetImage.extent
                let maxSide = max(targetExtent.width, targetExtent.height)
                guard maxSide > 0 else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                let downscale = min(1, max(16, maxDimension) / maxSide)
                let scaled = downscale < 1
                    ? targetImage.transformed(by: CGAffineTransform(scaleX: downscale, y: downscale))
                    : targetImage
                guard let cgImage = Self.thumbnailContext.createCGImage(scaled, from: scaled.extent) else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                let uiImage = UIImage(cgImage: cgImage)
                DispatchQueue.main.async { completion(uiImage) }
            }
        }
    }
    #endif
}

#if os(macOS)
final class VideoSurface: NSView {
    let videoLayer: AVSampleBufferDisplayLayer
    init(renderer: SampleBufferRenderer) {
        videoLayer = renderer.layer; super.init(frame: .zero)
        wantsLayer = true; layer?.backgroundColor = NSColor.black.cgColor; layer?.addSublayer(videoLayer)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func layout() { super.layout(); CATransaction.begin(); CATransaction.setDisableActions(true); videoLayer.frame = bounds; CATransaction.commit() }
}
struct ColorManagedVideo: NSViewRepresentable {
    let track: RTCVideoTrack
    func makeCoordinator() -> SampleBufferRenderer { SampleBufferRenderer() }
    func makeNSView(context: Context) -> VideoSurface { context.coordinator.bind(track); return VideoSurface(renderer: context.coordinator) }
    func updateNSView(_ view: VideoSurface, context: Context) { context.coordinator.bind(track) }
    static func dismantleNSView(_ view: VideoSurface, coordinator: SampleBufferRenderer) { coordinator.stop() }
}
#else
/// One in-memory still of the selected desktop, taken after the same color
/// conversion as the live surface. Other viewers leave this request unset.
struct MiniPadFrameRequest {
    let id: UUID
    let track: RTCVideoTrack
    let sourceAspect: CGFloat
    let deliver: (Data) -> Void

    func encode(_ buffer: CVPixelBuffer, nativeSize: CGSize) {
        let aspect = sourceAspect
        let deliver = self.deliver
        DispatchQueue.global(qos: .userInitiated).async {
            autoreleasepool {
                let image = CIImage(cvPixelBuffer: buffer)
                let extent = image.extent
                // Match streamContent's top-leading clip of any padded encoder
                // canvas. The displayed buffer may already be device-scaled.
                let width = min(nativeSize.width, nativeSize.height * aspect)
                let height = width / aspect
                let w = extent.width * width / nativeSize.width
                let h = extent.height * height / nativeSize.height
                let crop = CGRect(x: extent.minX, y: extent.maxY - h, width: w, height: h)
                let scale = min(1, 2048 / max(width, height))
                let still = image.cropped(to: crop)
                    .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
                    .transformed(by: CGAffineTransform(scaleX: width * scale / w, y: height * scale / h))
                let context = CIContext(options: [.cacheIntermediates: false])
                let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
                guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
                      let jpeg = context.jpegRepresentation(of: still, colorSpace: sRGB, options: [quality: 0.92]) else { return }
                DispatchQueue.main.async { deliver(jpeg) }
            }
        }
    }
}

@MainActor
final class MiniPadVideoSnapshotController: ObservableObject {
    var sourceAspect: CGFloat?
    private var ownerID: ObjectIdentifier?
    private var provider: ((CGFloat?) -> UIImage?)?
    private var thumbnailProvider: ((CGFloat, CGFloat?, @escaping (UIImage?) -> Void) -> Void)?

    func register(
        owner: AnyObject,
        _ provider: @escaping (CGFloat?) -> UIImage?,
        thumbnail: ((CGFloat, CGFloat?, @escaping (UIImage?) -> Void) -> Void)? = nil
    ) {
        ownerID = ObjectIdentifier(owner)
        self.provider = provider
        self.thumbnailProvider = thumbnail
    }

    func unregister(owner: AnyObject) {
        guard ownerID == ObjectIdentifier(owner) else { return }
        ownerID = nil
        provider = nil
        thumbnailProvider = nil
    }

    func capture() -> UIImage? {
        provider?(sourceAspect)
    }

    func captureThumbnail(maxDimension: CGFloat = 160, completion: @escaping (UIImage?) -> Void) {
        guard let thumbnailProvider else {
            completion(nil)
            return
        }
        thumbnailProvider(maxDimension, sourceAspect, completion)
    }
}

private struct MiniPadFrameRequestKey: EnvironmentKey {
    static let defaultValue: MiniPadFrameRequest? = nil
}

private struct MiniPadSnapshotControllerKey: EnvironmentKey {
    static let defaultValue: MiniPadVideoSnapshotController? = nil
}

extension EnvironmentValues {
    var miniPadFrameRequest: MiniPadFrameRequest? {
        get { self[MiniPadFrameRequestKey.self] }
        set { self[MiniPadFrameRequestKey.self] = newValue }
    }

    var miniPadSnapshotController: MiniPadVideoSnapshotController? {
        get { self[MiniPadSnapshotControllerKey.self] }
        set { self[MiniPadSnapshotControllerKey.self] = newValue }
    }
}
final class VideoSurface: UIView {
    let videoLayer: AVSampleBufferDisplayLayer
    private let renderer:SampleBufferRenderer
    var resamplesToSurfaceSize: Bool
    init(renderer: SampleBufferRenderer, desktopColors:Bool = false, resamplesToSurfaceSize: Bool = true) {
        self.renderer=renderer;self.resamplesToSurfaceSize=resamplesToSurfaceSize;videoLayer = renderer.layer; super.init(frame: .zero)
        // Explicitly request the same HDR display range for native video and
        // the sampled window edge; this does not change source pixel values.
        if #available(iOS 26.0, *) {
            videoLayer.preferredDynamicRange = desktopColors ? .standard : .high
        } else {
            videoLayer.wantsExtendedDynamicRangeContent = !desktopColors
        }
        backgroundColor = .black; layer.addSublayer(videoLayer)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func didMoveToWindow() {super.didMoveToWindow();setNeedsLayout()}
    override func layoutSubviews() {
        super.layoutSubviews()
        let scale=window?.screen.scale ?? traitCollection.displayScale
        renderer.targetPixelSize=resamplesToSurfaceSize ? CGSize(width:bounds.width*scale,height:bounds.height*scale) : nil
        CATransaction.begin();CATransaction.setDisableActions(true)
        videoLayer.contentsScale=scale;videoLayer.frame=bounds;CATransaction.commit()
        if window != nil {
            let actual=convert(videoLayer.frame,to:nil)
            renderer.recordSurface(pixelRect:CGRect(x:actual.minX*scale,y:actual.minY*scale,width:actual.width*scale,height:actual.height*scale))
        } else {renderer.recordSurface(pixelRect:nil)}
    }
}
struct ColorManagedVideo: UIViewRepresentable {
    let track: RTCVideoTrack
    var desktopColors=false
    var resamplesToSurfaceSize=true
    @Environment(\.miniPadFrameRequest) private var entranceFrameRequest
    @Environment(\.miniPadSnapshotController) private var snapshotController

    init(track: RTCVideoTrack, desktopColors: Bool = false, resamplesToSurfaceSize: Bool = true) {
        self.track = track
        self.desktopColors = desktopColors
        self.resamplesToSurfaceSize = resamplesToSurfaceSize
    }
    func makeCoordinator() -> SampleBufferRenderer {
        SampleBufferRenderer(imageTransform:desktopColors ? DesktopVideoColor().convert : nil)
    }
    func makeUIView(context: Context) -> VideoSurface {
        context.coordinator.entranceFrameRequest = entranceFrameRequest
        registerSnapshotController(for: context.coordinator)
        context.coordinator.bind(track)
        return VideoSurface(renderer: context.coordinator,desktopColors:desktopColors,resamplesToSurfaceSize:resamplesToSurfaceSize)
    }
    func updateUIView(_ view: VideoSurface, context: Context) {
        context.coordinator.entranceFrameRequest = entranceFrameRequest
        registerSnapshotController(for: context.coordinator)
        context.coordinator.bind(track)
        if view.resamplesToSurfaceSize != resamplesToSurfaceSize {
            view.resamplesToSurfaceSize = resamplesToSurfaceSize
            view.setNeedsLayout()
        }
    }
    static func dismantleUIView(_ view: VideoSurface, coordinator: SampleBufferRenderer) {
        coordinator.snapshotController?.unregister(owner: coordinator)
        coordinator.snapshotController = nil
        coordinator.stop()
    }
    private func registerSnapshotController(for coordinator: SampleBufferRenderer) {
        if coordinator.snapshotController !== snapshotController {
            coordinator.snapshotController?.unregister(owner: coordinator)
            coordinator.snapshotController = snapshotController
        }
        snapshotController?.register(
            owner: coordinator,
            { [weak coordinator] aspect in
                coordinator?.captureLatestSnapshot(sourceAspect: aspect)
            },
            thumbnail: { [weak coordinator] maxDimension, aspect, completion in
                guard let coordinator else {
                    DispatchQueue.main.async { completion(nil) }
                    return
                }
                coordinator.captureThumbnail(maxDimension: maxDimension, sourceAspect: aspect, completion: completion)
            }
        )
    }
}
#endif
