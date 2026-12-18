import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let launcher = LauncherWindowController()
    private lazy var onboarding = OnboardingWindowController()
    private var mirrors: [MirrorWindowController] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Enable CoreMediaIO screen capture immediately so USB iPhones appear right away.
        IOSDevices.enableScreenCaptureDevices()

        NSApp.mainMenu = buildMenu()
        launcher.onMirror = { [weak self] in self?.openMirror($0, closeLauncherIfSingle: false) }
        launcher.onStopMirror = { [weak self] id in self?.closeMirror(deviceID: id) }
        launcher.onMirrorAll = { [weak self] list in self?.openAllMirrors(list) }
        launcher.onTileMirrors = { [weak self] in self?.tileAllMirrors() }
        launcher.onShowWalkthrough = { [weak self] in self?.showOnboarding(nil) }
        launcher.onPrefsChanged = { [weak self] in self?.applyGlobalPrefs() }
        launcher.onAudioPrefChanged = { [weak self] in self?.mirrors.forEach { $0.reconnect() } }
        launcher.isMirroringProvider = { [weak self] id in
            self?.mirrors.contains(where: { $0.deviceID == id }) ?? false
        }
        launcher.iosControlStateProvider = { [weak self] id in
            self?.mirrors.first(where: { $0.deviceID == id })?.currentIOSControlState
        }
        launcher.activeMirrorCountProvider = { [weak self] in
            self?.mirrors.count ?? 0
        }

        onboarding.currentDevicesProvider = { [weak self] in
            self?.launcher.devices ?? []
        }
        onboarding.onFinish = { [weak self] mirrorAllNow in
            guard let self else { return }
            let ready = self.launcher.devices.filter(\.isReadyToMirror)
            if mirrorAllNow && !ready.isEmpty {
                self.openAllMirrors(ready)
            } else {
                self.launcher.showWindow(nil)
            }
        }

        // Plugging in a single device when nothing is open mirrors it smoothly;
        // when 1+ devices are already connected, the Devices Hub updates live so you can add a 2nd phone anytime.
        launcher.onPhoneAppeared = { [weak self] d in
            guard let self else { return }
            self.launcher.reloadDisplay()
            guard !self.mirrors.contains(where: { $0.deviceID == d.id }) else { return }
            if self.mirrors.isEmpty && !(self.launcher.window?.isVisible ?? false) {
                self.openMirror(d, closeLauncherIfSingle: true)
            }
        }

        let args = CommandLine.arguments
        launcher.refresh { [weak self] devices in
            guard let self else { return }
            let ready = devices.filter(\.isReadyToMirror)

            // CLI: `--serial <serial/udid>` mirrors a specific phone
            if let i = args.firstIndex(of: "--serial"), i + 1 < args.count {
                let target = args[i + 1]
                if let match = ready.first(where: { d in
                    switch d {
                    case .android(let a): return a.serial == target
                    case .ios(let ios): return ios.udid == target || ios.id == target
                    }
                }) {
                    self.openMirror(match, closeLauncherIfSingle: true)
                    return
                }
            }

            // CLI: `--mirror-all` immediately opens all ready phones side-by-side
            if args.contains("--mirror-all") && !ready.isEmpty {
                self.openAllMirrors(ready)
                return
            }

            // First-run onboarding & interactive walkthrough (or explicit `--onboarding`)
            if !Prefs.hasCompletedOnboarding || args.contains("--onboarding") {
                self.onboarding.present(startingAt: 0)
                return
            }

            if ready.count == 1 && !args.contains("--hub") {
                self.openMirror(ready[0], closeLauncherIfSingle: true)
            } else {
                self.launcher.showWindow(nil)
            }
        }

        launcher.startPolling()
        if args.contains("--pair") { launcher.showPairing() }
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

    // MARK: - Multi-Device Mirror Management

    private func openMirror(_ phone: PhoneDevice, closeLauncherIfSingle: Bool) {
        if let existing = mirrors.first(where: { $0.deviceID == phone.id }) {
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }

        // Smart placement: when opening a 2nd phone, place it beside the existing mirror instead of on top!
        let origin = suggestedOriginForNewMirror()
        let m = MirrorWindowController(phone: phone, initialOrigin: origin)
        m.onClose = { [weak self] c in
            self?.mirrors.removeAll { $0 === c }
            self?.launcher.reloadDisplay()
        }
        m.onStateChanged = { [weak self] in
            self?.launcher.reloadDisplay()
        }
        m.onDragDelta = { [weak self] leader, dx, dy in
            guard let self, Prefs.stickWindows else { return }
            for other in self.mirrors where other !== leader && other.window?.isVisible == true {
                other.shiftOriginProgrammatically(dx: dx, dy: dy)
            }
        }
        m.onToggleStick = { [weak self] in
            self?.toggleStickWindows(nil)
        }
        mirrors.append(m)
        m.showWindow(nil)
        launcher.reloadDisplay()

        if closeLauncherIfSingle && mirrors.count == 1 {
            launcher.close()
        } else if mirrors.count >= 2 {
            // Auto-tile smoothly after video dimensions settle so 2-phone demos line up cleanly!
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.mirrors.count >= 2 else { return }
                self.tileAllMirrors()
            }
        }
    }

    private func closeMirror(deviceID: String) {
        guard let m = mirrors.first(where: { $0.deviceID == deviceID }) else { return }
        m.window?.performClose(nil)
    }

    private func openAllMirrors(_ list: [PhoneDevice]) {
        for phone in list where phone.isReadyToMirror {
            openMirror(phone, closeLauncherIfSingle: false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.tileAllMirrors()
        }
    }

    private func suggestedOriginForNewMirror() -> CGPoint? {
        guard let lastFrame = mirrors.last?.window?.frame,
              let vis = (mirrors.last?.window?.screen ?? NSScreen.main)?.visibleFrame else { return nil }
        let gap: CGFloat = 18
        var x = lastFrame.maxX + gap
        if x + lastFrame.width > vis.maxX {
            x = max(vis.minX + gap, lastFrame.minX - lastFrame.width - gap)
        }
        return CGPoint(x: x, y: lastFrame.origin.y)
    }

    /// Arranges all open mirror windows neatly side-by-side in the center of the screen —
    /// ideal for demoing 2 iPhones or an iPhone + Android together.
    @objc func tileAllMirrors() {
        let active = mirrors.filter { $0.window?.isVisible == true }
        guard !active.isEmpty, let screen = active.first?.window?.screen ?? NSScreen.main else { return }

        let vis = screen.visibleFrame
        let outerMargin: CGFloat = 24
        let gap: CGFloat = 18
        let usableW = vis.width - outerMargin * 2 - gap * CGFloat(max(0, active.count - 1))
        let targetH = min(vis.height * 0.84, vis.height - outerMargin * 2)

        // Compute ideal widths at targetH respecting each phone's exact aspect ratio
        let ratios = active.map { m -> CGFloat in
            let r = m.currentAspectRatio
            return r.width / max(1, r.height)
        }
        let chromeHeights = active.map { m -> CGFloat in
            guard let w = m.window else { return 38 }
            return w.frame.height - w.contentLayoutRect.height
        }
        let maxChrome = chromeHeights.max() ?? 38
        var contentH = targetH - maxChrome
        let totalWAtTargetH = ratios.reduce(0) { $0 + contentH * $1 }

        if totalWAtTargetH > usableW && totalWAtTargetH > 0 {
            contentH *= (usableW / totalWAtTargetH)
        }

        let widths = ratios.map { (contentH * $0).rounded() }
        let totalW = widths.reduce(0, +) + gap * CGFloat(max(0, active.count - 1))
        var x = vis.minX + ((vis.width - totalW) / 2).rounded()

        for (idx, m) in active.enumerated() {
            guard let w = m.window else { continue }
            let chrome = chromeHeights[idx]
            let frameW = widths[idx]
            let frameH = (contentH + chrome).rounded()
            let y = vis.minY + ((vis.height - frameH) / 2).rounded()
            m.setFrameProgrammatically(NSRect(x: x, y: y, width: frameW, height: frameH), animate: true)
            w.orderFront(nil)
            x += frameW + gap
        }
    }

    private func applyGlobalPrefs() {
        let pin = Prefs.alwaysOnTop
        mirrors.forEach {
            $0.applyGlobalPinPreference(pin)
            $0.updateStickUI()
        }
    }

    @objc func toggleStickWindows(_ sender: Any?) {
        Prefs.stickWindows.toggle()
        let stuck = Prefs.stickWindows
        mirrors.forEach { $0.updateStickUI() }
        launcher.reloadDisplay()
        if stuck && mirrors.count >= 2 {
            tileAllMirrors()
        }
        let msg = stuck ? "Windows stuck together — drag any phone to move all" : "Windows separated — move independently"
        mirrors.first?.showToast(msg)
    }

    // MARK: - Menu Actions

    @objc func showDevices(_ sender: Any?) { launcher.showWindow(nil) }

    @objc func showOnboarding(_ sender: Any?) { onboarding.present(startingAt: 0) }

    @objc func mirrorAllAction(_ sender: Any?) {
        let ready = launcher.devices.filter(\.isReadyToMirror)
        if ready.isEmpty {
            launcher.showWindow(nil)
        } else {
            openAllMirrors(ready)
        }
    }

    @objc func setQuality(_ sender: NSMenuItem) {
        guard let q = Quality(rawValue: sender.tag) else { return }
        Prefs.quality = q
        mirrors.filter { !$0.isIOS }.forEach { $0.reconnect() }
    }

    @objc func toggleAudio(_ sender: NSMenuItem) {
        Prefs.audio.toggle()
        mirrors.forEach { $0.reconnect() }
    }

    @objc func toggleAutoWifi(_ sender: NSMenuItem) {
        Prefs.autoWifi.toggle()
    }

    @objc func toggleAutoIOSControl(_ sender: NSMenuItem) {
        Prefs.autoIOSControl.toggle()
        launcher.reloadDisplay()
    }

    @objc func toggleAlwaysOnTop(_ sender: NSMenuItem) {
        Prefs.alwaysOnTop.toggle()
        applyGlobalPrefs()
        launcher.reloadDisplay()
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
        if item.action == #selector(toggleAutoIOSControl(_:)) { item.state = Prefs.autoIOSControl ? .on : .off }
        if item.action == #selector(toggleAlwaysOnTop(_:)) { item.state = Prefs.alwaysOnTop ? .on : .off }
        if item.action == #selector(toggleStickWindows(_:)) { item.state = Prefs.stickWindows ? .on : .off }
        if item.action == #selector(toggleAudio(_:)) { item.state = Prefs.audio ? .on : .off }
        if item.action == #selector(toggleScreenOffDefault(_:)) { item.state = Prefs.screenOffWhileMirroring ? .on : .off }
        if item.action == #selector(tileAllMirrors) { return mirrors.count >= 2 }
        return true
    }

    // MARK: - Menu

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
        app.addItem(withTitle: "Android Video Quality", action: nil, keyEquivalent: "").submenu = quality
        app.addItem(withTitle: "Auto-Start iOS Touch Control", action: #selector(toggleAutoIOSControl(_:)), keyEquivalent: "").target = self
        app.addItem(withTitle: "Float Mirror Windows on Top", action: #selector(toggleAlwaysOnTop(_:)), keyEquivalent: "").target = self
        app.addItem(withTitle: "Keep Mirroring Android over Wi-Fi", action: #selector(toggleAutoWifi(_:)), keyEquivalent: "").target = self
        app.addItem(withTitle: "Play Phone Audio on Mac", action: #selector(toggleAudio(_:)), keyEquivalent: "").target = self
        app.addItem(withTitle: "Turn Android Screen Off While Mirroring", action: #selector(toggleScreenOffDefault(_:)), keyEquivalent: "").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Mdroid", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Mdroid", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = app

        let file = NSMenu(title: "File")
        file.addItem(withTitle: "Devices Hub…", action: #selector(showDevices(_:)), keyEquivalent: "n").target = self
        let mirrorAll = file.addItem(withTitle: "Mirror All Ready Phones", action: #selector(mirrorAllAction(_:)), keyEquivalent: "m")
        mirrorAll.keyEquivalentModifierMask = [.command, .shift]
        mirrorAll.target = self
        file.addItem(withTitle: "Connect Android with Wi-Fi…", action: #selector(connectWifi(_:)), keyEquivalent: "").target = self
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
        add("Recent Apps / App Switcher", #selector(MirrorWindowController.recentApps(_:)), "s", [.command, .shift])
        device.addItem(.separator())
        add("Volume Up", #selector(MirrorWindowController.volumeUp(_:)), up)
        add("Volume Down", #selector(MirrorWindowController.volumeDown(_:)), down)
        add("Power / Lock", #selector(MirrorWindowController.power(_:)), "p")
        add("Rotate", #selector(MirrorWindowController.rotate(_:)), "r", [.command, .shift])
        device.addItem(.separator())
        add("Open Notifications", #selector(MirrorWindowController.notifications(_:)), "n", [.command, .shift])
        add("Control Center (iOS)", #selector(MirrorWindowController.controlCenter(_:)), "c", [.command, .shift])
        add("Close Panels", #selector(MirrorWindowController.collapsePanels(_:)), "n", [.command, .shift, .option])
        add("Turn Android Screen Off / On", #selector(MirrorWindowController.toggleScreen(_:)), "o", [.command, .shift])
        device.addItem(.separator())
        add("Enable / Toggle iOS Touch Control", #selector(MirrorWindowController.toggleIOSControl(_:)), "t", [.command, .shift])
        add("Mute / Unmute Window Audio", #selector(MirrorWindowController.toggleMute(_:)), "m", [.command, .option])
        add("Pin Window on Top", #selector(MirrorWindowController.togglePinOnTop(_:)), "p", [.command, .option])
        device.addItem(.separator())
        add("Save Screenshot to Desktop", #selector(MirrorWindowController.screenshot(_:)), "s")
        main.addItem(withTitle: "Phone", action: nil, keyEquivalent: "").submenu = device

        let window = NSMenu(title: "Window")
        let tile = window.addItem(withTitle: "Tile All Phones Side-by-Side", action: #selector(tileAllMirrors), keyEquivalent: "t")
        tile.keyEquivalentModifierMask = [.command, .option]
        tile.target = self
        let stick = window.addItem(withTitle: "Stick Windows Together", action: #selector(toggleStickWindows(_:)), keyEquivalent: "l")
        stick.keyEquivalentModifierMask = [.command, .option]
        stick.target = self
        window.addItem(.separator())
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = window
        NSApp.windowsMenu = window

        let help = NSMenu(title: "Help")
        let guide = help.addItem(withTitle: "Welcome & User Guide", action: #selector(showOnboarding(_:)), keyEquivalent: "?")
        guide.keyEquivalentModifierMask = [.command, .shift]
        guide.target = self
        main.addItem(withTitle: "Help", action: nil, keyEquivalent: "").submenu = help
        NSApp.helpMenu = help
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
