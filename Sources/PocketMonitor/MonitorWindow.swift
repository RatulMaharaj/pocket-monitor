import AppKit
import CoreText
import WebKit

// The monitor window. Its whole content is the interface, shown in a web view
// and served by the app's own local server.

/// A key the interface does not use would otherwise make the system beep.
final class MonitorWindow: NSWindow {
    override func noResponder(for eventSelector: Selector) {
        if eventSelector != #selector(NSResponder.keyDown(with:)) { super.noResponder(for: eventSelector) }
    }
}

/// Looped paper and ink, Day and Night, for the parts of the window drawn natively.
enum Brand {
    static let paper = dynamic(0xFBFBF9, 0x0F1013)
    static let ink = dynamic(0x17181B, 0xE6E3DC)

    private static func dynamic(_ day: UInt32, _ night: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? night : day
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                           blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
        }
    }

    /// Space Mono ships with the interface; the system's monospace stands in if it is missing.
    static func mono(_ size: CGFloat, bold: Bool) -> NSFont {
        _ = registered
        return NSFont(name: bold ? "SpaceMono-Bold" : "SpaceMono-Regular", size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
    }
    private static let registered: Void = {
        let urls = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: "dist/fonts") ?? []
        if !urls.isEmpty { CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil) }
    }()
}

final class MonitorWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    private static let titleItem = NSToolbarItem.Identifier("title")

    var onClose: (() -> Void)?
    private var web: WKWebView!
    private let port: UInt16
    private var selfTest: SelfTest?
    private var clicks: Any?
    private var awake: NSObjectProtocol?
    private var frameClock: Timer?

    init(port: UInt16) {
        self.port = port
        let window = MonitorWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 760),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                   backing: .buffered, defer: false)
        window.title = "Pocket Monitor"
        // The header: a plain paper rail the window is dragged by, with the app's
        // name centred in it, as in the Looped app shell.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .line
        window.backgroundColor = Brand.paper
        window.minSize = NSSize(width: 760, height: 480)
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("Monitor")
        if window.frame.origin == .zero { window.center() }
        super.init(window: window)
        window.delegate = self
        let toolbar = NSToolbar(identifier: "monitor")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [Self.titleItem]
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        // Ask the page for a virtual camera frame 30 times a second. Driving it from
        // here keeps the pace when the window is hidden, where page timers are slowed.
        let clock = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self, self.keepsRunning() else { return }
            self.web?.evaluateJavaScript("window.__vcamTick && void window.__vcamTick()", completionHandler: nil)
        }
        RunLoop.main.add(clock, forMode: .common)
        frameClock = clock
        // macOS would otherwise slow a background app down (App Nap).
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                      reason: "Showing the camera and feeding the virtual camera")
        // Double-clicking the header fills the screen with the window, and again puts it back.
        clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let window = self?.window, event.window === window, event.clickCount == 2,
                  !window.styleMask.contains(.fullScreen),
                  event.locationInWindow.y > window.contentLayoutRect.maxY else { return event }
            // Leave the close, minimise and zoom buttons to do their own thing.
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                if let button = window.standardWindowButton(kind), button.frame.insetBy(dx: -6, dy: -6).contains(button.superview?.convert(event.locationInWindow, from: nil) ?? .zero) { return event }
            }
            window.zoom(nil)
            return nil
        }

        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.isElementFullscreenEnabled = true
        // Keep the page running at full speed when the window is covered or minimised,
        // so the virtual camera and a recording carry on behind other apps.
        config.preferences.inactiveSchedulingPolicy = .none
        // Tells the interface it is inside the app, and collects errors for diagnosis.
        config.userContentController.addUserScript(WKUserScript(source: """
            window.pocketNative = true;
            window.__errors = [];
            window.addEventListener('error', (e) => window.__errors.push(String(e.message || e.error)));
            window.addEventListener('unhandledrejection', (e) => window.__errors.push('rejection: ' + String(e.reason)));
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.add(self, name: "pocket")
        web = WKWebView(frame: window.contentLayoutRect, configuration: config)
        web.uiDelegate = self
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        web.autoresizingMask = [.width, .height]
        #if DEBUG
        web.isInspectable = true
        #endif
        window.contentView = web
        web.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!))
        if let folder = SelfTest.folder { selfTest = SelfTest(web: web, folder: folder) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(fullScreen: Bool) {
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(web)
        if fullScreen != window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
    }

    /// True while something still needs the picture with the window shut: the virtual camera.
    var keepsRunning: () -> Bool = { false }
    /// Called when the window is put away with the page left running.
    var onHide: (() -> Void)?

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard keepsRunning() else { return true }
        // Other apps are still watching the virtual camera: put the window away and
        // leave the page running behind it.
        if sender.styleMask.contains(.fullScreen) { sender.toggleFullScreen(nil) }
        sender.orderOut(nil)
        onHide?()
        return false
    }

    func windowWillClose(_ notification: Notification) {
        // Dropping the page releases the camera and microphone.
        selfTest = nil
        frameClock?.invalidate()
        frameClock = nil
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = nil
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        web.configuration.userContentController.removeScriptMessageHandler(forName: "pocket")
        web.loadHTMLString("", baseURL: nil)
        window?.contentView = nil
        onClose?()
    }

    // The header's one item: the app's name.
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.titleItem] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [Self.titleItem] }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        let label = NSTextField(labelWithAttributedString: NSAttributedString(string: "POCKET MONITOR", attributes: [
            .font: Brand.mono(11, bold: true), .kern: 3.3, .foregroundColor: Brand.ink,
        ]))
        item.view = label
        item.isBordered = false
        return item
    }

    // The interface's own Full screen button and F key drive the real window.
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        if type == "fullscreen" { window?.toggleFullScreen(nil) }
    }

    // The camera and microphone: macOS asks once for the app; the page needs no second prompt.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(origin.host == "127.0.0.1" && origin.port == Int(port) ? .grant : .deny)
    }

    // "Load .cube file…" and the overlay image picker.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = false
        guard let window else { completionHandler(nil); return }
        panel.beginSheetModal(for: window) { completionHandler($0 == .OK ? panel.urls : nil) }
    }

    // Links to anywhere else open in the browser, not in the monitor.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, url.host != "127.0.0.1", url.scheme == "http" || url.scheme == "https" {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }
}

/// A way to check the running app from a script, used during development only:
/// with POCKET_SELFTEST set to a folder, any eval.js written there is run in the
/// page, and its result and a picture of the window are written back.
final class SelfTest {
    static var folder: URL? {
        ProcessInfo.processInfo.environment["POCKET_SELFTEST"].map { URL(fileURLWithPath: $0) }
    }
    private weak var web: WKWebView?
    private let folder: URL
    private var timer: Timer?

    init(web: WKWebView, folder: URL) {
        self.web = web
        self.folder = folder
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
    }

    deinit { timer?.invalidate() }

    private func poll() {
        let script = folder.appendingPathComponent("eval.js")
        guard let web, let source = try? String(contentsOf: script, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: script)
        web.callAsyncJavaScript(source, arguments: [:], in: nil, in: .page) { [folder] result in
            var text: String
            switch result {
            case .success(let value): text = (value as? String) ?? String(describing: value)
            case .failure(let error): text = "ERROR: \(error)"
            }
            web.takeSnapshot(with: nil) { image, _ in
                if let tiff = image?.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: folder.appendingPathComponent("snap.png"))
                } else { text += "\n(no snapshot)" }
                try? text.write(to: folder.appendingPathComponent("result.txt"), atomically: true, encoding: .utf8)
            }
        }
    }
}
