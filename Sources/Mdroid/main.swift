import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let launcher = LauncherWindowController()
    private var mirrors: [MirrorWindowController] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMenu()
        launcher.onMirror = { [weak self] in self?.openMirror($0) }
        // A phone that turns up later (plugged in, or back on the Wi-Fi) opens by itself.
        launcher.onPhoneAppeared = { [weak self] d in
            guard let self, !self.mirrors.contains(where: { $0.phoneID == Wireless.phoneID(d) }) else { return }
            if self.mirrors.isEmpty { self.openMirror(d) }
        }
        // With exactly one phone ready, go straight to mirroring.
        launcher.refresh { [weak self] devices in
            guard let self else { return }
            let ready = devices.filter(\.isReady)
            // `open -a "Mdroid" --args --serial <serial>` mirrors a specific phone.
            let args = CommandLine.arguments
            if let i = args.firstIndex(of: "--serial"), i + 1 < args.count,
               let d = ready.first(where: { $0.serial == args[i + 1] }) {
                self.openMirror(d)
            } else if ready.count == 1 {
                self.openMirror(ready[0])
            } else {
                self.launcher.showWindow(nil)
            }
        }
        launcher.startPolling()
        if CommandLine.arguments.contains("--pair") { launcher.showPairing() }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { launcher.showWindow(nil) }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        mirrors.forEach { $0.stop() }
    }

    private func openMirror(_ device: ADB.Device) {
        if let existing = mirrors.first(where: { $0.phoneID == Wireless.phoneID(device) }) {
            existing.showWindow(nil)
            return
        }
        let m = MirrorWindowController(device: device)
        m.onClose = { [weak self] c in self?.mirrors.removeAll { $0 === c } }
        mirrors.append(m)
        m.showWindow(nil)
        launcher.close()
    }

    @objc func showDevices(_ sender: Any?) { launcher.showWindow(nil) }

    @objc func setQuality(_ sender: NSMenuItem) {
        guard let q = Quality(rawValue: sender.tag) else { return }
        Prefs.quality = q
        mirrors.forEach { $0.reconnect() }
    }

    @objc func toggleAudio(_ sender: NSMenuItem) {
        Prefs.audio.toggle()
        mirrors.forEach { $0.reconnect() }
    }

    @objc func toggleAutoWifi(_ sender: NSMenuItem) {
        Prefs.autoWifi.toggle()
    }

    @objc func connectWifi(_ sender: Any?) {
        launcher.showPairing()
    }

    @objc func toggleScreenOffDefault(_ sender: NSMenuItem) {
        Prefs.screenOffWhileMirroring.toggle()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(setQuality(_:)) { item.state = item.tag == Prefs.quality.rawValue ? .on : .off }
        if item.action == #selector(toggleAutoWifi(_:)) { item.state = Prefs.autoWifi ? .on : .off }
        if item.action == #selector(toggleAudio(_:)) { item.state = Prefs.audio ? .on : .off }
        if item.action == #selector(toggleScreenOffDefault(_:)) { item.state = Prefs.screenOffWhileMirroring ? .on : .off }
        return true
    }

    // MARK: Menu

    private func buildMenu() -> NSMenu {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: "About Mdroid", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        let quality = NSMenu()
        for q in Quality.allCases {
            let i = quality.addItem(withTitle: q.title, action: #selector(setQuality(_:)), keyEquivalent: "")
            i.tag = q.rawValue
            i.target = self
        }
        app.addItem(withTitle: "Video Quality", action: nil, keyEquivalent: "").submenu = quality
        app.addItem(withTitle: "Keep Mirroring over Wi-Fi When Unplugged", action: #selector(toggleAutoWifi(_:)), keyEquivalent: "").target = self
        app.addItem(withTitle: "Play Phone Audio on Mac", action: #selector(toggleAudio(_:)), keyEquivalent: "").target = self
        app.addItem(withTitle: "Turn Phone Screen Off While Mirroring", action: #selector(toggleScreenOffDefault(_:)), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Mdroid", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Mdroid", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = app

        let file = NSMenu(title: "File")
        file.addItem(withTitle: "Devices…", action: #selector(showDevices(_:)), keyEquivalent: "n").target = self
        file.addItem(withTitle: "Connect with Wi-Fi…", action: #selector(connectWifi(_:)), keyEquivalent: "").target = self
        file.addItem(withTitle: "Reconnect", action: #selector(MirrorWindowController.reconnect), keyEquivalent: "r")
        file.addItem(.separator())
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = file

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Copy from Phone", action: #selector(MirrorWindowController.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste to Phone", action: #selector(MirrorWindowController.paste(_:)), keyEquivalent: "v")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit

        let device = NSMenu(title: "Phone")
        func add(_ title: String, _ sel: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command) {
            let i = device.addItem(withTitle: title, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
        }
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!), down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        add("Back", #selector(MirrorWindowController.goBack(_:)), "b")
        add("Home", #selector(MirrorWindowController.goHome(_:)), "h", [.command, .shift])
        add("Recent Apps", #selector(MirrorWindowController.recentApps(_:)), "s", [.command, .shift])
        device.addItem(.separator())
        add("Volume Up", #selector(MirrorWindowController.volumeUp(_:)), up)
        add("Volume Down", #selector(MirrorWindowController.volumeDown(_:)), down)
        add("Power", #selector(MirrorWindowController.power(_:)), "p")
        add("Rotate", #selector(MirrorWindowController.rotate(_:)), "r", [.command, .shift])
        device.addItem(.separator())
        add("Open Notifications", #selector(MirrorWindowController.notifications(_:)), "n", [.command, .shift])
        add("Close Panels", #selector(MirrorWindowController.collapsePanels(_:)), "n", [.command, .shift, .option])
        add("Turn Screen Off / On", #selector(MirrorWindowController.toggleScreen(_:)), "o", [.command, .shift])
        device.addItem(.separator())
        add("Save Screenshot to Desktop", #selector(MirrorWindowController.screenshot(_:)), "s")
        main.addItem(withTitle: "Phone", action: nil, keyEquivalent: "").submenu = device

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = window
        NSApp.windowsMenu = window
        return main
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
/// Headless check used during development:
/// Mdroid --serial <serial> --tap <fx> <fy>   taps at a fraction of the screen, then exits.
final class TapTest: MirrorSessionDelegate {
    let session: MirrorSession
    let fx: Double, fy: Double
    init(serial: String, fx: Double, fy: Double) {
        session = MirrorSession(serial: serial, settings: .init(maxSize: 1024, bitRate: 2_000_000, maxFps: 30, screenOff: false, audio: false))
        self.fx = fx; self.fy = fy
        session.delegate = self
        session.start()
    }
    func sessionDidConnect(_ session: MirrorSession, deviceName: String) { print("connected:", deviceName) }
    func session(_ session: MirrorSession, videoSizeDidChange width: Int, height: Int) {
        print("video:", width, "x", height)
        let x = Int32(Double(width) * fx), y = Int32(Double(height) * fy)
        let w = UInt16(width), h = UInt16(height)
        session.send(Control.touch(action: Control.actionDown, x: x, y: y, width: w, height: h))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            session.send(Control.touch(action: Control.actionUp, x: x, y: y, width: w, height: h))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { session.stop(); exit(0) }
    }
    func session(_ session: MirrorSession, didReceiveClipboard text: String) {}
    func session(_ session: MirrorSession, didEndWithError message: String?) { print("ended:", message ?? ""); exit(1) }
}

let args = CommandLine.arguments
if let t = args.firstIndex(of: "--tap"), t + 2 < args.count, let s = args.firstIndex(of: "--serial"), s + 1 < args.count,
   let fx = Double(args[t + 1]), let fy = Double(args[t + 2]), (0...1).contains(fx), (0...1).contains(fy) {
    let test = TapTest(serial: args[s + 1], fx: fx, fy: fy)
    withExtendedLifetime(test) { RunLoop.main.run() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
