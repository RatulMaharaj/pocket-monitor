import CoreGraphics
import CoreMediaIO
import CoreText
import Foundation
import IOKit.audio

let cameraName = "Pocket Monitor"
let frameWidth: Int32 = 1920, frameHeight: Int32 = 1080, frameRate: Int32 = 30

final class CameraProvider: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider!
    private var device: CameraDevice!

    init(clientQueue: DispatchQueue?) {
        super.init()
        provider = CMIOExtensionProvider(source: self, clientQueue: clientQueue)
        device = CameraDevice()
        do { try provider.addDevice(device.device) } catch { fatalError("could not add the camera: \(error)") }
    }

    func connect(to client: CMIOExtensionClient) throws {}
    func disconnect(from client: CMIOExtensionClient) {}

    var availableProperties: Set<CMIOExtensionProperty> { [.providerManufacturer] }
    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let out = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) { out.manufacturer = cameraName }
        return out
    }
    func setProviderProperties(_ providerProperties: CMIOExtensionProviderProperties) throws {}
}

final class CameraDevice: NSObject, CMIOExtensionDeviceSource {
    private(set) var device: CMIOExtensionDevice!
    private var source: CameraStream!
    private var sink: CameraStream!
    private let queue = DispatchQueue(label: "camera.frames")
    private var timer: DispatchSourceTimer?
    private var watchers = 0          // apps showing the camera
    private var feeding = false       // the app is sending frames
    private var lastFed = Date.distantPast
    private var format: CMFormatDescription!
    private var pool: CVPixelBufferPool!
    private var idleFrame: CVPixelBuffer?

    override init() {
        super.init()
        device = CMIOExtensionDevice(localizedName: cameraName, deviceID: UUID(uuidString: "6B1F0E0A-7C55-4C3B-9C0B-2E7C6B2A51D1")!,
                                     legacyDeviceID: nil, source: self)
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: kCVPixelFormatType_32BGRA,
                                       width: frameWidth, height: frameHeight, extensions: nil, formatDescriptionOut: &format)
        let attributes: NSDictionary = [
            kCVPixelBufferWidthKey: frameWidth, kCVPixelBufferHeightKey: frameHeight,
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary,
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes, &pool)
        let duration = CMTime(value: 1, timescale: frameRate)
        let streamFormat = CMIOExtensionStreamFormat(formatDescription: format, maxFrameDuration: duration, minFrameDuration: duration, validFrameDurations: nil)
        source = CameraStream(name: "\(cameraName) Video", id: UUID(uuidString: "6B1F0E0A-7C55-4C3B-9C0B-2E7C6B2A51D2")!,
                              format: streamFormat, direction: .source, device: self)
        sink = CameraStream(name: "\(cameraName) Input", id: UUID(uuidString: "6B1F0E0A-7C55-4C3B-9C0B-2E7C6B2A51D3")!,
                            format: streamFormat, direction: .sink, device: self)
        do {
            try device.addStream(source.stream)
            try device.addStream(sink.stream)
        } catch { fatalError("could not add the streams: \(error)") }
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.deviceTransportType, .deviceModel] }
    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let out = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) { out.transportType = kIOAudioDeviceTransportTypeVirtual }
        if properties.contains(.deviceModel) { out.model = cameraName }
        return out
    }
    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {}

    // -- an app starts or stops showing the camera
    func startWatching() {
        queue.async {
            self.watchers += 1
            guard self.timer == nil else { return }
            // While the app is not feeding frames, send a plain one so the picture is never frozen.
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.schedule(deadline: .now(), repeating: 1.0 / Double(frameRate))
            t.setEventHandler { [weak self] in self?.sendIdleFrameIfQuiet() }
            t.resume()
            self.timer = t
        }
    }

    func stopWatching() {
        queue.async {
            self.watchers = max(0, self.watchers - 1)
            if self.watchers == 0 { self.timer?.cancel(); self.timer = nil }
        }
    }

    // -- the app starts or stops feeding frames
    func startFeeding(from client: CMIOExtensionClient) {
        queue.async { self.feeding = true; self.consume(from: client) }
    }
    func stopFeeding() { queue.async { self.feeding = false } }

    private func consume(from client: CMIOExtensionClient) {
        guard feeding else { return }
        sink.stream.consumeSampleBuffer(from: client) { [weak self] buffer, sequence, _, _, error in
            guard let self else { return }
            self.queue.async {
                if let buffer {
                    self.lastFed = Date()
                    let now = CMClockGetTime(CMClockGetHostTimeClock())
                    let nanos = UInt64(now.seconds * Double(NSEC_PER_SEC))
                    if self.watchers > 0 { self.source.stream.send(buffer, discontinuity: [], hostTimeInNanoseconds: nanos) }
                    self.sink.stream.notifyScheduledOutputChanged(CMIOExtensionScheduledOutput(sequenceNumber: sequence, hostTimeInNanoseconds: nanos))
                }
                if error != nil { // nothing waiting: look again shortly
                    self.queue.asyncAfter(deadline: .now() + 0.005) { self.consume(from: client) }
                } else {
                    self.consume(from: client)
                }
            }
        }
    }

    private func sendIdleFrameIfQuiet() {
        guard watchers > 0, Date().timeIntervalSince(lastFed) > 0.5 else { return }
        if idleFrame == nil { idleFrame = makeIdleFrame() }
        guard let idleFrame else { return }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: frameRate),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: idleFrame, dataReady: true, makeDataReadyCallback: nil,
                                           refcon: nil, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        if let sample {
            source.stream.send(sample, discontinuity: [], hostTimeInNanoseconds: UInt64(timing.presentationTimeStamp.seconds * Double(NSEC_PER_SEC)))
        }
    }

    /// Dark paper with one line saying why there is no picture.
    private func makeIdleFrame() -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let w = Int(frameWidth), h = Int(frameHeight)
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return buffer }
        context.setFillColor(CGColor(red: 0.059, green: 0.063, blue: 0.075, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let text = NSAttributedString(string: "Open Pocket Monitor to start the picture", attributes: [
            kCTFontAttributeName as NSAttributedString.Key: CTFontCreateWithName("Helvetica Neue" as CFString, 44, nil),
            kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(red: 0.65, green: 0.64, blue: 0.60, alpha: 1),
        ])
        let line = CTLineCreateWithAttributedString(text)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        context.textPosition = CGPoint(x: (CGFloat(w) - bounds.width) / 2, y: (CGFloat(h) - bounds.height) / 2)
        CTLineDraw(line, context)
        return buffer
    }
}

final class CameraStream: NSObject, CMIOExtensionStreamSource {
    private(set) var stream: CMIOExtensionStream!
    private let streamFormat: CMIOExtensionStreamFormat
    private let direction: CMIOExtensionStream.Direction
    private weak var owner: CameraDevice?
    private var client: CMIOExtensionClient?

    init(name: String, id: UUID, format: CMIOExtensionStreamFormat, direction: CMIOExtensionStream.Direction, device: CameraDevice) {
        streamFormat = format
        self.direction = direction
        owner = device
        super.init()
        stream = CMIOExtensionStream(localizedName: name, streamID: id, direction: direction, clockType: .hostTime, source: self)
    }

    var formats: [CMIOExtensionStreamFormat] { [streamFormat] }
    var activeFormatIndex: Int = 0

    var availableProperties: Set<CMIOExtensionProperty> {
        direction == .source ? [.streamActiveFormatIndex, .streamFrameDuration]
            : [.streamActiveFormatIndex, .streamFrameDuration, .streamSinkBufferQueueSize, .streamSinkBuffersRequiredForStartup,
               .streamSinkBufferUnderrunCount, .streamSinkEndOfData]
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let out = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { out.activeFormatIndex = 0 }
        if properties.contains(.streamFrameDuration) { out.frameDuration = CMTime(value: 1, timescale: frameRate) }
        if direction == .sink {
            if properties.contains(.streamSinkBufferQueueSize) { out.sinkBufferQueueSize = 1 }
            if properties.contains(.streamSinkBuffersRequiredForStartup) { out.sinkBuffersRequiredForStartup = 1 }
            if properties.contains(.streamSinkBufferUnderrunCount) { out.sinkBufferUnderrunCount = 0 }
            if properties.contains(.streamSinkEndOfData) { out.sinkEndOfData = 0 }
        }
        return out
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {}

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        self.client = client
        return true
    }

    func startStream() throws {
        if direction == .source { owner?.startWatching() } else if let client { owner?.startFeeding(from: client) }
    }

    func stopStream() throws {
        if direction == .source { owner?.stopWatching() } else { owner?.stopFeeding() }
    }
}
