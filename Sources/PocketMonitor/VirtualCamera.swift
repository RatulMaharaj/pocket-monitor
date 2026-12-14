import AppKit
import CoreImage
import CoreMediaIO
import SystemExtensions

// The virtual camera, from the app's side: installing the camera extension,
// and feeding it the frames the monitor window produces. Other apps then see a
// camera called "Pocket Monitor" showing the picture with its LUT applied.
final class VirtualCamera: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    static let extensionID = "com.ratulmaharaj.pocketmonitor.camera"
    static let cameraName = "Pocket Monitor"

    enum Status: String { case off, starting, needsApproval, on, unavailable, failed }
    @Published private(set) var status: Status = .off
    @Published private(set) var detail = ""

    /// False in a build that carries no camera extension (one not signed by a developer team).
    let available: Bool = {
        let folder = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/SystemExtensions")
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).contains { $0.hasSuffix(".systemextension") }
    }()

    private let feed = DispatchQueue(label: "pocket.vcam")
    private var device: CMIODeviceID = 0
    private var sink: CMIOStreamID = 0
    private var queue: CMSimpleQueue?
    private var pool: CVPixelBufferPool?
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var removing = false
    private static let width = 1920, height = 1080

    var wanted: Bool { UserDefaults.standard.bool(forKey: "virtualCamera") }

    override init() {
        super.init()
        if !available { status = .unavailable } else if wanted { turnOn() }
    }

    func set(on: Bool) {
        UserDefaults.standard.set(on, forKey: "virtualCamera")
        on ? turnOn() : turnOff()
    }

    private func turnOn() {
        guard available else { status = .unavailable; return }
        status = .starting; detail = ""
        removing = false
        // Asking again when it is already installed is harmless: macOS answers straight away.
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: Self.extensionID, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    /// Stops feeding. The camera stays installed, showing its "open Pocket Monitor" frame.
    private func turnOff() {
        feed.async { self.disconnect() }
        status = available ? .off : .unavailable
    }

    /// Removes the camera from the Mac altogether.
    func uninstall() {
        guard available else { return }
        UserDefaults.standard.set(false, forKey: "virtualCamera")
        feed.async { self.disconnect() }
        removing = true
        let request = OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: Self.extensionID, queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    // MARK: - installing

    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction { .replace }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        status = .needsApproval
        detail = "Allow it in System Settings › General › Login Items & Extensions › Camera Extensions."
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        if removing { status = .off; detail = ""; return }
        guard wanted else { status = .off; return }
        status = .on; detail = ""
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        if removing { status = .off; return }
        status = .failed
        let code = (error as NSError).code
        detail = code == OSSystemExtensionError.unsupportedParentBundleLocation.rawValue
            ? "Move Pocket Monitor to the Applications folder, then turn the virtual camera on again."
            : error.localizedDescription
    }

    // MARK: - feeding

    /// One finished frame from the monitor window, as a JPEG.
    func push(jpeg: Data) {
        guard status == .on else { return }
        feed.async {
            guard self.connect(), let queue = self.queue, CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue),
                  let image = CIImage(data: jpeg), let buffer = self.makeBuffer() else { return }
            // Fit the picture inside 1920×1080 on black, whatever shape it arrives in.
            let w = CGFloat(Self.width), h = CGFloat(Self.height)
            let scale = min(w / image.extent.width, h / image.extent.height)
            let fitted = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let placed = fitted.transformed(by: CGAffineTransform(translationX: (w - fitted.extent.width) / 2, y: (h - fitted.extent.height) / 2))
            let frame = placed.composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: w, height: h)))
            self.context.render(frame, to: buffer, bounds: CGRect(x: 0, y: 0, width: w, height: h), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))

            var format: CMFormatDescription?
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format)
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
            var sample: CMSampleBuffer?
            guard let format else { return }
            CMSampleBufferCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, dataReady: true, makeDataReadyCallback: nil,
                                               refcon: nil, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
            if let sample { CMSimpleQueueEnqueue(queue, element: Unmanaged.passRetained(sample).toOpaque()) }
        }
    }

    private func makeBuffer() -> CVPixelBuffer? {
        if pool == nil {
            let attributes: NSDictionary = [
                kCVPixelBufferWidthKey: Self.width, kCVPixelBufferHeightKey: Self.height,
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary,
            ]
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes, &pool)
        }
        var buffer: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer) }
        return buffer
    }

    /// Finds the camera among the Mac's video devices and opens its input stream.
    private func connect() -> Bool {
        if queue != nil { return true }
        guard let found = Self.devices().first(where: { Self.name(of: $0) == Self.cameraName }) else { return false }
        let streams: [CMIOStreamID] = Self.array(of: found, kCMIODevicePropertyStreams)
        guard streams.count >= 2 else { return false }
        var out: Unmanaged<CMSimpleQueue>?
        let result = CMIOStreamCopyBufferQueue(streams[1], { _, _, _ in }, nil, &out)
        guard result == 0, let out else { return false }
        guard CMIODeviceStartStream(found, streams[1]) == 0 else { return false }
        device = found; sink = streams[1]; queue = out.takeRetainedValue()
        return true
    }

    private func disconnect() {
        if queue != nil { CMIODeviceStopStream(device, sink) }
        queue = nil; device = 0; sink = 0
    }

    private static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private static func array(of object: CMIOObjectID, _ selector: Int) -> [UInt32] {
        var addr = address(selector), size: UInt32 = 0, used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == 0, size > 0 else { return [] }
        var ids = [UInt32](repeating: 0, count: Int(size) / MemoryLayout<UInt32>.size)
        guard CMIOObjectGetPropertyData(object, &addr, 0, nil, size, &used, &ids) == 0 else { return [] }
        return ids
    }

    private static func devices() -> [CMIODeviceID] { array(of: CMIOObjectID(kCMIOObjectSystemObject), kCMIOHardwarePropertyDevices) }

    private static func name(of object: CMIOObjectID) -> String? {
        var addr = address(kCMIOObjectPropertyName), used: UInt32 = 0
        var name: Unmanaged<CFString>?
        let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard CMIOObjectGetPropertyData(object, &addr, 0, nil, size, &used, &name) == 0, let name else { return nil }
        return name.takeRetainedValue() as String
    }

    /// What the interface shows beside its switch.
    var stateJSON: String {
        let body: [String: Any] = ["available": available, "on": wanted && available, "status": status.rawValue, "detail": detail]
        return (try? JSONSerialization.data(withJSONObject: body)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
