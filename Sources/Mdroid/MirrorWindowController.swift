import AppKit

enum Quality: Int, CaseIterable {
    case low, balanced, high

    var title: String {
        switch self {
        case .low: "Low (1024p, 4 Mbps)"
        case .balanced: "Balanced (1600p, 8 Mbps)"
        case .high: "High (native, 16 Mbps)"
        }
    }

    var settings: (maxSize: Int, bitRate: Int) {
        switch self {
        case .low: (1024, 4_000_000)
        case .balanced: (1600, 8_000_000)
        case .high: (0, 16_000_000)
        }
    }
}

enum Prefs {
    static var quality: Quality {
        get { Quality(rawValue: UserDefaults.standard.object(forKey: "quality") as? Int ?? 1) ?? .balanced }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "quality") }
    }
    static var audio: Bool {
        get { UserDefaults.standard.object(forKey: "audio") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "audio") }
    }
    /// Turn on adb-over-Wi-Fi while plugged in, so unplugging keeps mirroring.
    static var autoWifi: Bool {
        get { UserDefaults.standard.object(forKey: "autoWifi") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoWifi") }
    }
    static var screenOffWhileMirroring: Bool {
        get { UserDefaults.standard.bool(forKey: "screenOff") }
        set { UserDefaults.standard.set(newValue, forKey: "screenOff") }
    }
}

/// One window mirroring one phone.
final class MirrorWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, MirrorSessionDelegate {
    private(set) var device: ADB.Device
    /// Same value for the phone whether it's on USB or Wi-Fi.
    let phoneID: String
    var onClose: ((MirrorWindowController) -> Void)?

    private let mirrorView = MirrorView()
    private let overlay = NSStackView()
    private let spinner = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let scrim = NSView()
    private let card = NSView()
    private var recovering = false
    private var autoRetries = 0
    private var connectGeneration = 0
    private let reconnectButton = NSButton(title: "Reconnect", target: nil, action: nil)
    private let toast = NSTextField(labelWithString: "")
    private var session: MirrorSession?
    private var videoSize: CGSize = .zero
    private var screenOff = false

    init(device: ADB.Device) {
        self.device = device
        self.phoneID = Wireless.phoneID(device)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = device.displayName
        window.titleVisibility = .hidden
        window.toolbarStyle = .unifiedCompact
        window.backgroundColor = .black
        window.minSize = NSSize(width: 200, height: 200)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        buildContent()
        buildToolbar()
        window.center()
        window.setFrameAutosaveName("") // positions are per-session
        connect()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: UI

    private func buildContent() {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor

        mirrorView.translatesAutoresizingMaskIntoConstraints = false
        mirrorView.onDropFiles = { [weak self] in self?.handleDrop($0) }
        container.addSubview(mirrorView)

        // Dims the last frame while connecting / disconnected, so it never looks frozen.
        scrim.wantsLayer = true
        scrim.layer?.backgroundColor = NSColor(white: 0, alpha: 0.6).cgColor
        scrim.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scrim)

        spinner.style = .spinning
        spinner.controlSize = .small
        statusLabel.alignment = .center
        statusLabel.textColor = .white
        statusLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        statusLabel.preferredMaxLayoutWidth = 240
        detailLabel.alignment = .center
        detailLabel.textColor = NSColor(white: 1, alpha: 0.7)
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.preferredMaxLayoutWidth = 240
        reconnectButton.target = self
        reconnectButton.action = #selector(reconnect)
        reconnectButton.bezelStyle = .rounded
        reconnectButton.isHidden = true
        overlay.orientation = .vertical
        overlay.spacing = 10
        overlay.alignment = .centerX
        overlay.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        overlay.addArrangedSubview(spinner)
        overlay.addArrangedSubview(statusLabel)
        overlay.addArrangedSubview(detailLabel)
        overlay.addArrangedSubview(reconnectButton)
        overlay.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.appearance = NSAppearance(named: .darkAqua)
        card.layer?.backgroundColor = NSColor(white: 0.13, alpha: 0.95).cgColor
        card.layer?.cornerRadius = 14
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor(white: 1, alpha: 0.08).cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(overlay)
        container.addSubview(card)

        toast.font = .systemFont(ofSize: 12, weight: .medium)
        toast.textColor = .white
        toast.alignment = .center
        toast.wantsLayer = true
        toast.drawsBackground = true
        toast.backgroundColor = NSColor(white: 0.1, alpha: 0.85)
        toast.layer?.cornerRadius = 6
        toast.alphaValue = 0
        toast.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(toast)

        NSLayoutConstraint.activate([
            mirrorView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            mirrorView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            mirrorView.topAnchor.constraint(equalTo: container.topAnchor),
            mirrorView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            scrim.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrim.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrim.topAnchor.constraint(equalTo: container.topAnchor),
            scrim.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: card.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            card.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            card.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -32),
            card.widthAnchor.constraint(greaterThanOrEqualToConstant: 200),
            toast.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -24),
            toast.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -32),
        ])
        window?.contentView = container
    }

    private enum Item: String, CaseIterable {
        case back, home, recents, rotate, screenshot
        var id: NSToolbarItem.Identifier { .init(rawValue) }
        var symbol: String {
            switch self {
            case .back: "chevron.backward"
            case .home: "circle"
            case .recents: "square.on.square"
            case .rotate: "rectangle.portrait.rotate"
            case .screenshot: "camera"
            }
        }
        var label: String {
            switch self {
            case .back: "Back"
            case .home: "Home"
            case .recents: "Recent Apps"
            case .rotate: "Rotate"
            case .screenshot: "Screenshot"
            }
        }
        var action: Selector {
            switch self {
            case .back: #selector(MirrorWindowController.goBack(_:))
            case .home: #selector(MirrorWindowController.goHome(_:))
            case .recents: #selector(MirrorWindowController.recentApps(_:))
            case .rotate: #selector(MirrorWindowController.rotate(_:))
            case .screenshot: #selector(MirrorWindowController.screenshot(_:))
            }
        }
    }

    private func buildToolbar() {
        let toolbar = NSToolbar(identifier: "mirror")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window?.toolbar = toolbar
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Item.back.id, Item.home.id, Item.recents.id, .flexibleSpace, Item.rotate.id, Item.screenshot.id]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let item = Item(rawValue: id.rawValue) else { return nil }
        let t = NSToolbarItem(itemIdentifier: id)
        t.label = item.label
        t.toolTip = item.label
        t.image = NSImage(systemSymbolName: item.symbol, accessibilityDescription: item.label)
        t.isBordered = true
        t.target = self
        t.action = item.action
        return t
    }

    private func showStatus(_ text: String?, detail: String? = nil, busy: Bool, canReconnect: Bool = false) {
        card.isHidden = text == nil
        scrim.isHidden = text == nil
        statusLabel.stringValue = text ?? ""
        detailLabel.stringValue = detail ?? ""
        detailLabel.isHidden = detail == nil
        spinner.isHidden = !busy
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        reconnectButton.isHidden = !canReconnect
    }

    func showToast(_ text: String) {
        toast.stringValue = "  \(text)  "
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; toast.animator().alphaValue = 1 }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(hideToast), object: nil)
        perform(#selector(hideToast), with: nil, afterDelay: 2.5)
    }

    @objc private func hideToast() {
        NSAnimationContext.runAnimationGroup { $0.duration = 0.3; toast.animator().alphaValue = 0 }
    }

    // MARK: Session

    /// (Re)connects. For a USB phone this first makes sure Wi-Fi is ready, so the
    /// cable can be pulled at any time.
    private func connect() {
        recovering = false
        session?.delegate = nil
        session?.stop()
        session = nil
        connectGeneration += 1
        let gen = connectGeneration
        let d = device
        showStatus("Connecting to \(d.displayName)…", busy: true)
        DispatchQueue.global(qos: .userInitiated).async {
            if !d.isWireless && !d.serial.hasPrefix("emulator-") { Wireless.prepare(usbSerial: d.serial) }
            DispatchQueue.main.async {
                guard gen == self.connectGeneration, self.window?.isVisible == true else { return }
                self.startSession()
            }
        }
    }

    private func startSession() {
        let q = Prefs.quality.settings
        let s = MirrorSession(serial: device.serial,
                              settings: .init(maxSize: q.maxSize, bitRate: q.bitRate, maxFps: 60,
                                              screenOff: Prefs.screenOffWhileMirroring,
                                              audio: Prefs.audio))
        s.delegate = self
        session = s
        screenOff = Prefs.screenOffWhileMirroring
        mirrorView.session = s
        s.start()
    }

    @objc func reconnect() {
        autoRetries = 0
        connect()
    }

    /// Lost the phone: keep looking for it (back on USB, or on Wi-Fi) and resume by itself.
    private func startRecovery() {
        recovering = true
        let wifiHint = Prefs.autoWifi ? " or keep it on the same Wi-Fi" : ""
        showStatus("Phone disconnected",
                   detail: "Plug it back in\(wifiHint). Mdroid reconnects automatically.",
                   busy: true, canReconnect: true)
        findPhone(after: 0.3)
    }

    private func findPhone(after delay: TimeInterval) {
        let id = phoneID
        let gen = connectGeneration
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [weak self] in
            var found = Wireless.uniquePhones(ADB.devices()).first { $0.isReady && Wireless.phoneID($0) == id }
            if found == nil, Prefs.autoWifi, let serial = Wireless.wifiSerial(for: id) {
                found = ADB.devices().first { $0.serial == serial }
            }
            DispatchQueue.main.async {
                guard let self, self.recovering, gen == self.connectGeneration, self.window?.isVisible == true else { return }
                guard let found else { self.findPhone(after: 2); return }
                let toWifi = found.isWireless && !self.device.isWireless
                self.device = found
                self.connect()
                if toWifi { self.showToast("Cable unplugged — continuing over Wi-Fi") }
            }
        }
    }

    func sessionDidConnect(_ session: MirrorSession, deviceName: String) {
        if !deviceName.isEmpty { window?.title = deviceName }
        showStatus("Waiting for video…", busy: true)
    }

    func session(_ session: MirrorSession, videoSizeDidChange width: Int, height: Int) {
        let newSize = CGSize(width: width, height: height)
        let old = videoSize
        videoSize = newSize
        mirrorView.videoSize = newSize
        autoRetries = 0
        showStatus(nil, busy: false)
        fitWindow(to: newSize, previous: old)
        window?.makeFirstResponder(mirrorView)
    }

    func session(_ session: MirrorSession, didReceiveClipboard text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast("Copied from phone")
    }

    func session(_ session: MirrorSession, audioUnavailable reason: String) {
        showToast(reason)
    }

    func session(_ session: MirrorSession, didEndWithError message: String?) {
        guard session === self.session else { return }
        // Is the phone still there? Then the server failed: retry a couple of times, then show why.
        // Otherwise it was unplugged / left the Wi-Fi: wait for it to come back.
        let serial = device.serial
        DispatchQueue.global(qos: .userInitiated).async {
            let stillThere = ADB.devices().contains { $0.serial == serial && $0.isReady }
            DispatchQueue.main.async {
                guard session === self.session else { return }
                if !stillThere {
                    self.startRecovery()
                } else if self.autoRetries < 2 {
                    self.autoRetries += 1
                    self.connect()
                } else {
                    self.showStatus("Couldn't mirror this phone", detail: message, busy: false, canReconnect: true)
                }
            }
        }
    }

    /// Sizes the window to the video's aspect ratio. On rotation the scale is kept.
    private func fitWindow(to size: CGSize, previous: CGSize) {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        window.contentAspectRatio = size
        let chrome = window.frame.height - window.contentLayoutRect.height
        let vis = screen.visibleFrame
        let maxW = vis.width * 0.95, maxH = vis.height * 0.95 - chrome

        var scale: CGFloat
        if previous.width > 0, let content = window.contentView?.bounds.size {
            scale = max(content.width / previous.width, content.height / previous.height)
        } else {
            scale = min(vis.height * 0.85 / size.height, maxW / size.width)
        }
        scale = min(scale, maxW / size.width, maxH / size.height)

        let content = NSSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: content))
        let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
        frame.origin = CGPoint(x: center.x - frame.width / 2, y: center.y - frame.height / 2)
        frame.origin.x = min(max(frame.origin.x, vis.minX), vis.maxX - frame.width)
        frame.origin.y = min(max(frame.origin.y, vis.minY), vis.maxY - frame.height)
        window.setFrame(frame, display: true, animate: previous.width > 0)
    }

    func windowWillClose(_ notification: Notification) {
        recovering = false
        connectGeneration += 1
        session?.delegate = nil
        session?.stop()
        session = nil
        onClose?(self)
    }

    func stop() {
        session?.delegate = nil
        session?.stop()
    }

    // MARK: Actions (toolbar + Device menu)

    private func send(_ d: Data) { session?.send(d) }

    @objc func goBack(_ sender: Any?) { send(Control.back()) }
    @objc func goHome(_ sender: Any?) { send(Control.press(Keycode.home)) }
    @objc func recentApps(_ sender: Any?) { send(Control.press(Keycode.appSwitch)) }
    @objc func volumeUp(_ sender: Any?) { send(Control.press(Keycode.volumeUp)) }
    @objc func volumeDown(_ sender: Any?) { send(Control.press(Keycode.volumeDown)) }
    @objc func power(_ sender: Any?) { send(Control.press(Keycode.power)) }
    @objc func rotate(_ sender: Any?) { send(Control.rotate()) }
    @objc func notifications(_ sender: Any?) { send(Control.notifications()) }
    @objc func collapsePanels(_ sender: Any?) { send(Control.collapse()) }

    @objc func toggleScreen(_ sender: Any?) {
        screenOff.toggle()
        send(Control.displayPower(on: !screenOff))
        showToast(screenOff ? "Phone screen off (still mirroring)" : "Phone screen on")
    }

    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        send(Control.setClipboard(text, paste: true))
    }

    @objc func copy(_ sender: Any?) { send(Control.copyFromDevice()) }

    @objc func screenshot(_ sender: Any?) {
        let serial = device.serial
        let name = (window?.title ?? "Phone").replacingOccurrences(of: "/", with: "-")
        DispatchQueue.global(qos: .userInitiated).async {
            let r = ADB.run(["exec-out", "screencap", "-p"], serial: serial, stdoutOnly: true)
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let url = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Desktop/\(name) \(fmt.string(from: Date())).png")
            let ok = r.ok && r.output.starts(with: [0x89, 0x50, 0x4E, 0x47]) && (try? r.output.write(to: url)) != nil
            DispatchQueue.main.async {
                self.showToast(ok ? "Screenshot saved to Desktop" : "Screenshot failed")
            }
        }
    }

    private func handleDrop(_ urls: [URL]) {
        let serial = device.serial
        showToast(urls.count == 1 ? "Sending \(urls[0].lastPathComponent)…" : "Sending \(urls.count) files…")
        DispatchQueue.global(qos: .userInitiated).async {
            var failures: [String] = []
            for url in urls {
                let r = url.pathExtension.lowercased() == "apk"
                    ? ADB.run(["install", "-r", url.path], serial: serial)
                    : ADB.run(["push", url.path, "/sdcard/Download/"], serial: serial)
                if !r.ok { failures.append(url.lastPathComponent) }
            }
            DispatchQueue.main.async {
                if failures.isEmpty {
                    let apks = urls.allSatisfy { $0.pathExtension.lowercased() == "apk" }
                    self.showToast(apks ? "Installed" : "Copied to Downloads on the phone")
                } else {
                    self.showToast("Failed: \(failures.joined(separator: ", "))")
                }
            }
        }
    }
}
