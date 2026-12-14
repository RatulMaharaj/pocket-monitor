import Combine
import AppKit
import SwiftUI

// Pocket Monitor lives in the menu bar. The monitor itself is a window opened
// from there, on demand, either windowed or filling the screen.

@main
struct PocketMonitorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent(app: delegate, camera: delegate.camera)
        } label: {
            Image("MenuBarIcon")
                .accessibilityLabel("Pocket Monitor")
        }
        .menuBarExtraStyle(.menu)
    }
}

struct MenuBarContent: View {
    @ObservedObject var app: AppDelegate
    @ObservedObject var camera: VirtualCamera

    var body: some View {
        Button(app.monitorOpen ? "Show Monitor" : "Open Monitor") { app.openMonitor(fullScreen: false) }
            .keyboardShortcut("o")
        Button("Open Monitor Full Screen") { app.openMonitor(fullScreen: true) }
            .keyboardShortcut("f")
        if app.monitorOpen {
            Button("Close Monitor") { app.closeMonitor() }
        }

        Divider()

        if camera.available {
            Toggle("Virtual Camera", isOn: Binding(get: { camera.wanted && camera.status != .off }, set: { camera.set(on: $0) }))
            if !camera.detail.isEmpty { Text(camera.detail) }
            Button("Remove Virtual Camera…") { camera.uninstall() }
            Divider()
        }

        Button("Show Recordings") { NSWorkspace.shared.open(app.recordingsFolder()) }

        Divider()

        Text("Pocket Monitor \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
        Button("Quit Pocket Monitor") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var monitorOpen = false
    private let api = Api()
    let camera = VirtualCamera()
    private var server: LocalServer?
    private var cameraWatch: AnyCancellable?
    /// The window was closed by hand while the virtual camera kept the page running.
    private var putAway = false
    private var monitor: MonitorWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let server = LocalServer { [api] request, reply in api.handle(request, reply: reply) }
        api.camera = camera
        // With the window put away and the virtual camera switched off, nothing needs
        // the picture any more: close the page so the camera is released.
        cameraWatch = camera.$status.receive(on: DispatchQueue.main).sink { [weak self] status in
            guard let self, self.putAway, status != .on, let window = self.monitor?.window else { return }
            self.putAway = false
            window.close()
        }
        if server.start(preferred: 8378) {
            api.port = server.port
            self.server = server
        }
        NSApp.mainMenu = MainMenu.build(target: self)
        // Opened by hand from Finder or the Dock, show the monitor straight away;
        // started at login it stays quietly in the menu bar.
        if !(notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool == false) || SelfTest.folder != nil {
            if ProcessInfo.processInfo.environment["POCKET_NO_WINDOW"] == nil { openMonitor(fullScreen: false) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) { api.gimbal.shutdown() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMonitor(fullScreen: false)
        return false
    }

    func recordingsFolder() -> URL {
        try? FileManager.default.createDirectory(at: Recorder.folder, withIntermediateDirectories: true)
        return Recorder.folder
    }

    @objc func openMonitorWindow() { openMonitor(fullScreen: false) }

    func openMonitor(fullScreen: Bool) {
        guard let port = server?.port else {
            let alert = NSAlert()
            alert.messageText = "Pocket Monitor could not start"
            alert.informativeText = "It was unable to open a local port for its interface. Quit and open it again."
            alert.runModal()
            return
        }
        if monitor == nil {
            let controller = MonitorWindowController(port: port)
            controller.onClose = { [weak self] in
                self?.monitor = nil
                self?.monitorOpen = false
                NSApp.setActivationPolicy(.accessory) // back to the menu bar only
            }
            controller.keepsRunning = { [weak self] in self?.camera.status == .on }
            controller.onHide = { [weak self] in
                self?.putAway = true
                self?.monitorOpen = false
                NSApp.setActivationPolicy(.accessory)
            }
            monitor = controller
        }
        monitorOpen = true
        putAway = false
        NSApp.setActivationPolicy(.regular) // a Dock icon and menus while the window is up
        NSApp.activate(ignoringOtherApps: true)
        monitor?.show(fullScreen: fullScreen)
    }

    func closeMonitor() { monitor?.window?.performClose(nil) }
}

/// The menus shown while the monitor window is open.
enum MainMenu {
    static func build(target: AppDelegate) -> NSMenu {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: "About Pocket Monitor", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Pocket Monitor", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Pocket Monitor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu(app, "Pocket Monitor"))

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu(edit, "Edit"))

        let window = NSMenu(title: "Window")
        let open = window.addItem(withTitle: "Monitor", action: #selector(AppDelegate.openMonitorWindow), keyEquivalent: "1")
        open.target = target
        window.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f").keyEquivalentModifierMask = [.command, .control]
        window.addItem(.separator())
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(submenu(window, "Window"))
        NSApp.windowsMenu = window
        return main
    }

    private static func submenu(_ menu: NSMenu, _ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
