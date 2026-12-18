import AppKit

/// One window mirroring and controlling either an Android phone (scrcpy) or an iPhone/iPad (CoreMediaIO + XCUITest).
final class MirrorWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
                                    MirrorSessionDelegate, IOSMirrorSessionDelegate {
    private(set) var phone: PhoneDevice
    /// Stable ID across USB/Wi-Fi reconnects (`android:...` or `ios:...`).
    let deviceID: String
    var onClose: ((MirrorWindowController) -> Void)?
    var onStateChanged: (() -> Void)?
    /// Called during live window drags with (dx, dy) delta so linked/stuck windows move in lockstep.
    var onDragDelta: ((MirrorWindowController, CGFloat, CGFloat) -> Void)?
    /// Called when the user toggles the Stick / Separate link button in the toolbar.
    var onToggleStick: (() -> Void)?
    /// Guard set by AppDelegate while programmatically moving/tiling windows to prevent feedback loops.
    var isProgrammaticMove = false
    private var lastFrameOrigin: CGPoint = .zero

    var isIOS: Bool { phone.platform == .ios }
    var currentIOSControlState: IOSControlClient.State? { iosControl?.state }
    var currentAspectRatio: CGSize { videoSize.width > 0 && videoSize.height > 0 ? videoSize : CGSize(width: 9, height: 19.5) }

    private let mirrorView = MirrorView()
    private let overlay = NSStackView()
    private let spinner = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let scrim = NSView()
    private let card = NSView()
    private let reconnectButton = NSButton(title: "Reconnect", target: nil, action: nil)
    private let toast = NSTextField(labelWithString: "")

    // Non-blocking compact iOS control banner (never obscures the live video!)
    private let controlBanner = NSView()
    private let controlBannerSpinner = NSProgressIndicator()
    private let controlBannerLabel = NSTextField(wrappingLabelWithString: "")
    private let controlBannerAction = NSButton(title: "Retry", target: nil, action: nil)
    private let controlBannerClose = NSButton()

    private var recovering = false
    private var autoRetries = 0
    private var connectGeneration = 0
    private var videoSize: CGSize = .zero
    private var screenOff = false
    private var audioMuted: Bool
    private var pinnedOnTop: Bool

    // Android session
    private var androidSession: MirrorSession?
    // iOS video/audio + touch control sessions
    private var iosSession: IOSMirrorSession?
    private var iosControl: IOSControlClient?

    // Compact toolbar buttons (zero `>>` overflow even on narrow phone windows!)
    private var iosControlBtn: NSButton?
    private var stickBtn: NSButton?
    private var muteBtn: NSButton?
    private var pinBtn: NSButton?

    init(phone: PhoneDevice, initialOrigin: CGPoint? = nil) {
        self.phone = phone
        self.deviceID = phone.id
        self.audioMuted = !Prefs.audio
        self.pinnedOnTop = Prefs.alwaysOnTop

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = phone.displayName
        window.titleVisibility = .visible
        window.toolbarStyle = .unifiedCompact
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = .black
        window.minSize = NSSize(width: 220, height: 220)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.level = Prefs.alwaysOnTop ? .floating : .normal
        super.init(window: window)
        window.delegate = self
        buildContent()
        buildToolbar()
        if let origin = initialOrigin {
            window.setFrameOrigin(origin)
        } else {
            window.center()
        }
        lastFrameOrigin = window.frame.origin
        window.setFrameAutosaveName("")
        connect()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - UI

    private func buildContent() {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor

        mirrorView.translatesAutoresizingMaskIntoConstraints = false
        mirrorView.onDropFiles = { [weak self] in self?.handleDrop($0) }
        mirrorView.onIOSViewOnlyInteraction = { [weak self] in self?.handleIOSViewOnlyTap() }
        container.addSubview(mirrorView)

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
        detailLabel.textColor = NSColor(white: 1, alpha: 0.72)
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

        // Compact non-blocking iOS Control Banner at top of video
        buildControlBanner(in: container)

        toast.font = .systemFont(ofSize: 12, weight: .medium)
        toast.textColor = .white
        toast.alignment = .center
        toast.wantsLayer = true
        toast.drawsBackground = true
        toast.backgroundColor = NSColor(white: 0.1, alpha: 0.88)
        toast.layer?.cornerRadius = 7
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
            card.widthAnchor.constraint(greaterThanOrEqualToConstant: 210),

            toast.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -24),
            toast.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -32),
        ])
        window?.contentView = container
    }

    private func buildControlBanner(in container: NSView) {
        controlBanner.wantsLayer = true
        controlBanner.appearance = NSAppearance(named: .darkAqua)
        controlBanner.layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.92).cgColor
        controlBanner.layer?.cornerRadius = 10
        controlBanner.layer?.borderWidth = 1
        controlBanner.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
        controlBanner.isHidden = true
        controlBanner.translatesAutoresizingMaskIntoConstraints = false

        controlBannerSpinner.style = .spinning
        controlBannerSpinner.controlSize = .small

        controlBannerLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        controlBannerLabel.textColor = .white
        controlBannerLabel.maximumNumberOfLines = 3

        controlBannerAction.target = self
        controlBannerAction.action = #selector(toggleIOSControl(_:))
        controlBannerAction.bezelStyle = .rounded
        controlBannerAction.controlSize = .small

        controlBannerClose.target = self
        controlBannerClose.action = #selector(dismissControlBanner)
        controlBannerClose.isBordered = false
        controlBannerClose.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss")
        controlBannerClose.contentTintColor = NSColor(white: 1, alpha: 0.6)

        let row = NSStackView(views: [controlBannerSpinner, controlBannerLabel, controlBannerAction, controlBannerClose])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 7, left: 10, bottom: 7, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        controlBanner.addSubview(row)
        container.addSubview(controlBanner)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: controlBanner.topAnchor),
            row.bottomAnchor.constraint(equalTo: controlBanner.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: controlBanner.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: controlBanner.trailingAnchor),

            controlBanner.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            controlBanner.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            controlBanner.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -24),
        ])
    }

    @objc private func dismissControlBanner() {
        controlBanner.isHidden = true
    }

    // MARK: - Compact Zero-Overflow Toolbar

    private static let controlsToolbarID = NSToolbarItem.Identifier("mdroid.compactControls")

    private func buildToolbar() {
        let toolbar = NSToolbar(identifier: isIOS ? "mirror-ios-v2" : "mirror-android-v2")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window?.toolbar = toolbar
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.controlsToolbarID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.controlsToolbarID]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard id == Self.controlsToolbarID else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)

        func makeBtn(_ symbol: String, tip: String, action: Selector) -> NSButton {
            let b = NSButton(frame: NSRect(x: 0, y: 0, width: 24, height: 22))
            b.bezelStyle = .accessoryBarAction
            b.isBordered = false
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            b.symbolConfiguration = .init(pointSize: 12.5, weight: .medium)
            b.contentTintColor = NSColor(white: 1, alpha: 0.78)
            b.toolTip = tip
            b.target = self
            b.action = action
            b.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                b.widthAnchor.constraint(equalToConstant: 24),
                b.heightAnchor.constraint(equalToConstant: 22),
            ])
            return b
        }

        let back = makeBtn("chevron.backward", tip: "Back (⌘B)", action: #selector(goBack(_:)))
        let home = makeBtn("circle", tip: "Home (⇧⌘H)", action: #selector(goHome(_:)))
        let recents = makeBtn("square.on.square", tip: "App Switcher (⇧⌘S)", action: #selector(recentApps(_:)))

        let div = NSView()
        div.wantsLayer = true
        div.layer?.backgroundColor = NSColor(white: 1, alpha: 0.14).cgColor
        div.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            div.widthAnchor.constraint(equalToConstant: 1),
            div.heightAnchor.constraint(equalToConstant: 14),
        ])

        var views: [NSView] = [back, home, recents, div]
        if isIOS {
            let ctrl = makeBtn("hand.tap", tip: "Touch Control (⇧⌘T)", action: #selector(toggleIOSControl(_:)))
            iosControlBtn = ctrl
            views.append(ctrl)
        }
        let stick = makeBtn("link", tip: "Stick / Separate Windows (⌥⌘L)", action: #selector(toggleStick(_:)))
        stickBtn = stick
        let mute = makeBtn("speaker.wave.2", tip: "Mute / Unmute Audio (⌥⌘M)", action: #selector(toggleMute(_:)))
        muteBtn = mute
        let pin = makeBtn("pin", tip: "Pin on Top (⌥⌘P)", action: #selector(togglePinOnTop(_:)))
        pinBtn = pin
        let rot = makeBtn("rectangle.portrait.rotate", tip: "Rotate (⇧⌘R)", action: #selector(rotate(_:)))
        let shot = makeBtn("camera", tip: "Screenshot (⌘S)", action: #selector(screenshot(_:)))
        views.append(contentsOf: [stick, mute, pin, rot, shot])

        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false

        item.view = stack
        updateStickUI()
        updateMuteUI()
        updatePinUI()
        updateIOSControlUI()
        return item
    }

    func updateStickUI() {
        let stuck = Prefs.stickWindows
        stickBtn?.image = NSImage(
            systemSymbolName: stuck ? "link.circle.fill" : "link",
            accessibilityDescription: stuck ? "Windows Stuck Together" : "Windows Separate"
        )
        stickBtn?.contentTintColor = stuck ? .systemBlue : NSColor(white: 1, alpha: 0.65)
        stickBtn?.toolTip = stuck
            ? "Windows Stuck Together — drag any phone to move all (click to separate, ⌥⌘L)"
            : "Windows Separate — click to stick phones together (⌥⌘L)"
    }

    private func updateMuteUI() {
        muteBtn?.image = NSImage(
            systemSymbolName: audioMuted ? "speaker.slash.fill" : "speaker.wave.2",
            accessibilityDescription: audioMuted ? "Unmute Audio" : "Mute Audio"
        )
        muteBtn?.contentTintColor = audioMuted ? .systemOrange : NSColor(white: 1, alpha: 0.78)
        muteBtn?.toolTip = audioMuted ? "Unmute Phone Audio (⌥⌘M)" : "Mute Phone Audio (⌥⌘M)"
    }

    private func updatePinUI() {
        pinBtn?.image = NSImage(
            systemSymbolName: pinnedOnTop ? "pin.fill" : "pin",
            accessibilityDescription: "Float on Top"
        )
        pinBtn?.contentTintColor = pinnedOnTop ? .systemBlue : NSColor(white: 1, alpha: 0.78)
        pinBtn?.toolTip = pinnedOnTop ? "Unpin Window from Top (⌥⌘P)" : "Pin Window on Top (⌥⌘P)"
    }

    private func updateIOSControlUI() {
        guard isIOS else { return }
        let state = iosControl?.state ?? .idle
        switch state {
        case .ready:
            iosControlBtn?.image = NSImage(systemSymbolName: "hand.tap.fill", accessibilityDescription: "Touch Control Active")
            iosControlBtn?.contentTintColor = .systemGreen
            iosControlBtn?.toolTip = "Touch & Keyboard Control Active (click to pause)"
            controlBannerSpinner.stopAnimation(nil)
            controlBanner.isHidden = true
        case .starting(let msg):
            iosControlBtn?.image = NSImage(systemSymbolName: "hourglass", accessibilityDescription: "Starting Touch Control")
            iosControlBtn?.contentTintColor = .systemBlue
            iosControlBtn?.toolTip = msg
            controlBannerSpinner.isHidden = false
            controlBannerSpinner.startAnimation(nil)
            controlBannerLabel.stringValue = msg
            controlBannerAction.isHidden = true
            controlBanner.isHidden = false
        case .failed(let err):
            iosControlBtn?.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Touch Control Issue")
            iosControlBtn?.contentTintColor = .systemOrange
            iosControlBtn?.toolTip = err
            controlBannerSpinner.isHidden = true
            controlBannerSpinner.stopAnimation(nil)
            controlBannerLabel.stringValue = err
            controlBannerAction.title = "Retry"
            controlBannerAction.isHidden = false
            controlBanner.isHidden = false
        case .idle:
            iosControlBtn?.image = NSImage(systemSymbolName: "hand.tap", accessibilityDescription: "Enable Touch Control")
            iosControlBtn?.contentTintColor = NSColor(white: 1, alpha: 0.65)
            iosControlBtn?.toolTip = "Enable Touch & Keyboard Control on this iPhone (⇧⌘T)"
            controlBannerSpinner.stopAnimation(nil)
            controlBanner.isHidden = true
        }
    }

    @objc func toggleStick(_ sender: Any?) {
        onToggleStick?()
    }

    /// Moves this window programmatically without triggering stick-move recursion.
    func setFrameProgrammatically(_ rect: NSRect, animate: Bool) {
        guard let window else { return }
        isProgrammaticMove = true
        window.setFrame(rect, display: true, animate: animate)
        lastFrameOrigin = rect.origin
        isProgrammaticMove = false
    }

    func shiftOriginProgrammatically(dx: CGFloat, dy: CGFloat) {
        guard let window else { return }
        isProgrammaticMove = true
        var origin = window.frame.origin
        origin.x += dx
        origin.y += dy
        window.setFrameOrigin(origin)
        lastFrameOrigin = origin
        isProgrammaticMove = false
    }

    func windowDidMove(_ notification: Notification) {
        guard let window else { return }
        let cur = window.frame.origin
        if isProgrammaticMove {
            lastFrameOrigin = cur
            return
        }
        let dx = cur.x - lastFrameOrigin.x
        let dy = cur.y - lastFrameOrigin.y
        lastFrameOrigin = cur
        if abs(dx) > 0.01 || abs(dy) > 0.01 {
            onDragDelta?(self, dx, dy)
        }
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

    func applyGlobalPinPreference(_ pinned: Bool) {
        pinnedOnTop = pinned
        window?.level = pinned ? .floating : .normal
        updatePinUI()
    }

    // MARK: - Session Lifecycle

    private func connect() {
        recovering = false
        teardownSessions()
        connectGeneration += 1
        let gen = connectGeneration

        switch phone {
        case .android(let d):
            showStatus("Connecting to \(d.displayName)…", busy: true)
            DispatchQueue.global(qos: .userInitiated).async {
                if !d.isWireless && !d.serial.hasPrefix("emulator-") { Wireless.prepare(usbSerial: d.serial) }
                DispatchQueue.main.async {
                    guard gen == self.connectGeneration, self.window?.isVisible == true else { return }
                    self.startAndroidSession(d)
                }
            }

        case .ios(let d):
            showStatus("Opening \(d.name)…", detail: "Starting 60fps USB screen & audio stream", busy: true)
            startIOSSession(d)
        }
    }

    private func teardownSessions() {
        androidSession?.delegate = nil
        androidSession?.stop()
        androidSession = nil

        iosSession?.delegate = nil
        iosSession?.stop()
        iosSession = nil

        iosControl?.onStateChange = nil
        iosControl?.stop()
        iosControl = nil

        mirrorView.session = nil
        mirrorView.iosSession = nil
        mirrorView.iosControl = nil
    }

    private func startAndroidSession(_ d: ADB.Device) {
        let q = Prefs.quality.settings
        let s = MirrorSession(
            serial: d.serial,
            settings: .init(maxSize: q.maxSize, bitRate: q.bitRate, maxFps: 60,
                            screenOff: Prefs.screenOffWhileMirroring,
                            audio: Prefs.audio)
        )
        s.audioMuted = audioMuted
        s.delegate = self
        androidSession = s
        screenOff = Prefs.screenOffWhileMirroring
        mirrorView.session = s
        s.start()
    }

    private func startIOSSession(_ d: IOSDevices.Device) {
        guard let capUID = d.captureUniqueID else {
            showStatus("Waiting for \(d.name)…",
                       detail: "Unlock the iPhone and tap “Trust This Computer”.",
                       busy: true, canReconnect: true)
            startIOSRecovery()
            return
        }
        let s = IOSMirrorSession(captureUniqueID: capUID, audioEnabled: !audioMuted)
        s.delegate = self
        iosSession = s
        mirrorView.iosSession = s
        s.start()

        if let udid = d.udid {
            let ctrl = IOSControlClient(udid: udid)
            ctrl.onStateChange = { [weak self] state in
                guard let self else { return }
                self.updateIOSControlUI()
                if case .ready = state {
                    self.showToast("Touch & keyboard control active")
                }
                self.onStateChanged?()
            }
            iosControl = ctrl
            mirrorView.iosControl = ctrl
            updateIOSControlUI()
            if Prefs.autoIOSControl && d.developerModeEnabled && IOSDevices.hasXcode {
                ctrl.start()
            }
        }
    }

    @objc func reconnect() {
        autoRetries = 0
        connect()
    }

    // MARK: - Android Session Delegate & Recovery

    private func startAndroidRecovery() {
        recovering = true
        let wifiHint = Prefs.autoWifi ? " or keep it on the same Wi-Fi" : ""
        showStatus("Phone disconnected",
                   detail: "Plug it back in\(wifiHint). Mdroid reconnects automatically.",
                   busy: true, canReconnect: true)
        findAndroidPhone(after: 0.3)
    }

    private func findAndroidPhone(after delay: TimeInterval) {
        guard case .android(let current) = phone else { return }
        let id = Wireless.phoneID(current)
        let gen = connectGeneration
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [weak self] in
            var found = Wireless.uniquePhones(ADB.devices()).first { $0.isReady && Wireless.phoneID($0) == id }
            if found == nil, Prefs.autoWifi, let serial = Wireless.wifiSerial(for: id) {
                found = ADB.devices().first { $0.serial == serial }
            }
            DispatchQueue.main.async {
                guard let self, self.recovering, gen == self.connectGeneration, self.window?.isVisible == true else { return }
                guard let found else { self.findAndroidPhone(after: 2); return }
                let toWifi = found.isWireless && !current.isWireless
                self.phone = .android(found)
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
        handleVideoSizeChange(CGSize(width: width, height: height))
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
        guard session === androidSession, case .android(let d) = phone else { return }
        let serial = d.serial
        DispatchQueue.global(qos: .userInitiated).async {
            let stillThere = ADB.devices().contains { $0.serial == serial && $0.isReady }
            DispatchQueue.main.async {
                guard session === self.androidSession else { return }
                if !stillThere {
                    self.startAndroidRecovery()
                } else if self.autoRetries < 2 {
                    self.autoRetries += 1
                    self.connect()
                } else {
                    self.showStatus("Couldn't mirror this phone", detail: message, busy: false, canReconnect: true)
                }
            }
        }
    }

    // MARK: - iOS Session Delegate & Recovery

    func iosSessionDidStart(_ session: IOSMirrorSession) {
        guard session === iosSession else { return }
        showStatus("Waiting for iPhone display…", detail: "Wake or unlock the iPhone if its screen is off.", busy: true)
    }

    func iosSession(_ session: IOSMirrorSession, videoSizeDidChange size: CGSize) {
        guard session === iosSession else { return }
        handleVideoSizeChange(size)
    }

    func iosSession(_ session: IOSMirrorSession, didEndWithError message: String?) {
        guard session === iosSession else { return }
        iosControl?.stop()
        updateIOSControlUI()
        onStateChanged?()
        if let message, message.contains("Camera permission") {
            showStatus("Camera permission required", detail: message, busy: false, canReconnect: true)
            return
        }
        startIOSRecovery()
    }

    private func startIOSRecovery() {
        recovering = true
        showStatus("iPhone disconnected",
                   detail: "Plug the USB cable back in and unlock it. Mdroid will resume automatically.",
                   busy: true, canReconnect: true)
        findIOSPhone(after: 1.0)
    }

    private func findIOSPhone(after delay: TimeInterval) {
        let targetID = deviceID
        let gen = connectGeneration
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [weak self] in
            let found = IOSDevices.discover().first { "ios:\($0.id)" == targetID && $0.canMirror }
            DispatchQueue.main.async {
                guard let self, self.recovering, gen == self.connectGeneration, self.window?.isVisible == true else { return }
                guard let found else { self.findIOSPhone(after: 2.0); return }
                self.phone = .ios(found)
                self.connect()
                self.showToast("iPhone reconnected")
            }
        }
    }

    private func handleVideoSizeChange(_ newSize: CGSize) {
        let old = videoSize
        videoSize = newSize
        mirrorView.videoSize = newSize
        autoRetries = 0
        showStatus(nil, busy: false)
        fitWindow(to: newSize, previous: old)
        window?.makeFirstResponder(mirrorView)
    }

    private func handleIOSViewOnlyTap() {
        guard isIOS else { return }
        if let ctrl = iosControl {
            if ctrl.state.isStarting {
                showToast("Starting touch control… ready in a few seconds")
            } else {
                showToast("View-only — click the hand icon in the toolbar to enable touch control")
            }
        } else {
            showToast("View-only mode — reconnect USB to enable touch control")
        }
    }

    // MARK: - Window Sizing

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
            scale = min(vis.height * 0.82 / size.height, maxW / size.width)
        }
        scale = min(scale, maxW / size.width, maxH / size.height)

        let content = NSSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: content))
        let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
        frame.origin = CGPoint(x: center.x - frame.width / 2, y: center.y - frame.height / 2)
        frame.origin.x = min(max(frame.origin.x, vis.minX), vis.maxX - frame.width)
        frame.origin.y = min(max(frame.origin.y, vis.minY), vis.maxY - frame.height)
        setFrameProgrammatically(frame, animate: previous.width > 0)
    }

    func windowWillClose(_ notification: Notification) {
        recovering = false
        connectGeneration += 1
        teardownSessions()
        onClose?(self)
    }

    func stop() {
        recovering = false
        connectGeneration += 1
        teardownSessions()
    }

    // MARK: - Unified Actions (Android & iOS)

    private func sendAndroid(_ d: Data) { androidSession?.send(d) }

    private func requireIOSControl(_ action: (IOSControlClient) -> Void) {
        if let ctrl = iosControl, ctrl.state.isReady {
            action(ctrl)
        } else {
            handleIOSViewOnlyTap()
        }
    }

    @objc func goBack(_ sender: Any?) {
        if isIOS { requireIOSControl { $0.pressButton("back") } }
        else { sendAndroid(Control.back()) }
    }

    @objc func goHome(_ sender: Any?) {
        if isIOS { requireIOSControl { $0.pressButton("home") } }
        else { sendAndroid(Control.press(Keycode.home)) }
    }

    @objc func recentApps(_ sender: Any?) {
        if isIOS { requireIOSControl { $0.pressButton("appSwitcher") } }
        else { sendAndroid(Control.press(Keycode.appSwitch)) }
    }

    @objc func volumeUp(_ sender: Any?) {
        if isIOS { requireIOSControl { $0.pressButton("volumeUp") } }
        else { sendAndroid(Control.press(Keycode.volumeUp)) }
    }

    @objc func volumeDown(_ sender: Any?) {
        if isIOS { requireIOSControl { $0.pressButton("volumeDown") } }
        else { sendAndroid(Control.press(Keycode.volumeDown)) }
    }

    @objc func power(_ sender: Any?) {
        if isIOS { requireIOSControl { $0.pressButton("lock") } }
        else { sendAndroid(Control.press(Keycode.power)) }
    }

    @objc func rotate(_ sender: Any?) {
        if isIOS { requireIOSControl { $0.rotate("next") } }
        else { sendAndroid(Control.rotate()) }
    }

    @objc func notifications(_ sender: Any?) {
        if isIOS { requireIOSControl { $0.pressButton("notifications") } }
        else { sendAndroid(Control.notifications()) }
    }

    @objc func controlCenter(_ sender: Any?) {
        if isIOS { requireIOSControl { $0.pressButton("controlCenter") } }
        else { sendAndroid(Control.notifications()) }
    }

    @objc func collapsePanels(_ sender: Any?) {
        if isIOS { requireIOSControl { $0.pressButton("home") } }
        else { sendAndroid(Control.collapse()) }
    }

    @objc func toggleScreen(_ sender: Any?) {
        guard !isIOS else {
            showToast("Screen-off mirroring is Android only")
            return
        }
        screenOff.toggle()
        sendAndroid(Control.displayPower(on: !screenOff))
        showToast(screenOff ? "Phone screen off (still mirroring)" : "Phone screen on")
    }

    @objc func toggleMute(_ sender: Any?) {
        audioMuted.toggle()
        androidSession?.audioMuted = audioMuted
        iosSession?.audioMuted = audioMuted
        updateMuteUI()
        showToast(audioMuted ? "Window audio muted" : "Window audio unmuted")
    }

    @objc func togglePinOnTop(_ sender: Any?) {
        pinnedOnTop.toggle()
        window?.level = pinnedOnTop ? .floating : .normal
        updatePinUI()
        showToast(pinnedOnTop ? "Pinned on top" : "Unpinned")
    }

    @objc func toggleIOSControl(_ sender: Any?) {
        guard isIOS, let ctrl = iosControl else { return }
        switch ctrl.state {
        case .ready:
            ctrl.stop()
            updateIOSControlUI()
            showToast("Touch control paused (View-Only)")
            onStateChanged?()
        case .starting:
            showToast("Starting touch control… please wait")
        case .idle, .failed:
            ctrl.start()
            updateIOSControlUI()
            onStateChanged?()
        }
    }

    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        if isIOS {
            requireIOSControl { $0.setClipboard(text, paste: true) }
        } else {
            sendAndroid(Control.setClipboard(text, paste: true))
        }
    }

    @objc func copy(_ sender: Any?) {
        if isIOS {
            requireIOSControl { ctrl in
                ctrl.getClipboard { [weak self] text in
                    guard let self, let text, !text.isEmpty else {
                        self?.showToast("iPhone clipboard is empty")
                        return
                    }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    self.showToast("Copied from iPhone")
                }
            }
        } else {
            sendAndroid(Control.copyFromDevice())
        }
    }

    @objc func screenshot(_ sender: Any?) {
        let name = (window?.title ?? "Phone").replacingOccurrences(of: "/", with: "-")
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/\(name) \(fmt.string(from: Date())).png")

        if isIOS {
            guard let ios = iosSession else { showToast("Screenshot failed"); return }
            DispatchQueue.global(qos: .userInitiated).async {
                let png = ios.captureScreenshotPNG()
                let ok = png != nil && (try? png!.write(to: url)) != nil
                DispatchQueue.main.async {
                    self.showToast(ok ? "Screenshot saved to Desktop" : "Screenshot failed")
                }
            }
            return
        }

        guard case .android(let d) = phone else { return }
        let serial = d.serial
        DispatchQueue.global(qos: .userInitiated).async {
            let r = ADB.run(["exec-out", "screencap", "-p"], serial: serial, stdoutOnly: true)
            let ok = r.ok && r.output.starts(with: [0x89, 0x50, 0x4E, 0x47]) && (try? r.output.write(to: url)) != nil
            DispatchQueue.main.async {
                self.showToast(ok ? "Screenshot saved to Desktop" : "Screenshot failed")
            }
        }
    }

    private func handleDrop(_ urls: [URL]) {
        switch phone {
        case .android(let d):
            let serial = d.serial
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

        case .ios(let d):
            guard let udid = d.udid else {
                showToast("App install requires USB connection")
                return
            }
            let apps = urls.filter { ["ipa", "app"].contains($0.pathExtension.lowercased()) }
            guard !apps.isEmpty else {
                showToast("Drop an .ipa or .app bundle to install on iPhone")
                return
            }
            showToast("Installing \(apps[0].lastPathComponent)…")
            DispatchQueue.global(qos: .userInitiated).async {
                var failures: [String] = []
                for url in apps {
                    let res = IOSDevices.installApp(url: url, udid: udid)
                    if !res.ok { failures.append(url.lastPathComponent) }
                }
                DispatchQueue.main.async {
                    self.showToast(failures.isEmpty ? "Installed on iPhone" : "Install failed: \(failures.joined(separator: ", "))")
                }
            }
        }
    }
}
