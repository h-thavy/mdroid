import AppKit

/// The device list: shows each phone once (USB or Wi-Fi), plus "Connect with Wi-Fi".
final class LauncherWindowController: NSWindowController, NSWindowDelegate {
    var onMirror: ((ADB.Device) -> Void)?
    /// Called when a phone shows up that wasn't there before (plugged in, or found on Wi-Fi).
    var onPhoneAppeared: ((ADB.Device) -> Void)?

    private let list = NSStackView()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyDetail = NSTextField(wrappingLabelWithString: "")
    private let emptyState = NSStackView()
    private let guide = SetupGuideView()
    private var usbPhones: [USBPhones.Phone] = []
    private var adbDevices: [ADB.Device] = []
    private var timer: Timer?
    private(set) var phones: [ADB.Device] = []
    private var refreshing = false
    private var pairing: PairingController?

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 260),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Mdroid"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        build()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        emptyTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        emptyTitle.alignment = .center
        emptyDetail.font = .systemFont(ofSize: 12)
        emptyDetail.textColor = .secondaryLabelColor
        emptyDetail.alignment = .center
        emptyState.orientation = .vertical
        emptyState.spacing = 6
        emptyState.addArrangedSubview(emptyTitle)
        emptyState.addArrangedSubview(emptyDetail)

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 10

        let wifi = NSButton(title: "No cable? Connect with Wi-Fi…", target: self, action: #selector(showPairing))
        wifi.image = NSImage(systemSymbolName: "wifi", accessibilityDescription: nil)
        wifi.imagePosition = .imageLeading
        wifi.bezelStyle = .inline
        wifi.isBordered = false
        wifi.contentTintColor = .linkColor

        let stack = NSStackView(views: [guide, emptyState, list, wifi])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 22, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in [list, emptyState, guide] {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true
        }

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 400),
        ])
        window?.contentView = content
        render(all: [])
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        refresh()
        startPolling()
    }

    /// Keep watching for phones even while the window is closed, so plugging one in
    /// (or coming home to the same Wi-Fi) starts mirroring by itself.
    func startPolling() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh(completion: (([ADB.Device]) -> Void)? = nil) {
        guard !refreshing else { return }
        refreshing = true
        DispatchQueue.global(qos: .userInitiated).async {
            var all = ADB.devices()
            if !all.contains(where: \.isReady) {
                Wireless.reconnectKnown(present: all)
                all = ADB.devices()
            }
            let unique = Wireless.uniquePhones(all).filter { $0.isReady || !$0.isWireless }
            let usb = USBPhones.connected()
            DispatchQueue.main.async {
                self.refreshing = false
                let usbChanged = usb != self.usbPhones || all.map(\.state) != self.adbDevices.map(\.state)
                self.usbPhones = usb
                self.adbDevices = all
                let oldIDs = Set(self.phones.filter(\.isReady).map(Wireless.phoneID))
                let changed = unique != self.phones
                self.phones = unique
                if changed || usbChanged || self.list.arrangedSubviews.isEmpty { self.render(all: all) }
                if completion == nil {
                    for d in unique where d.isReady && !oldIDs.contains(Wireless.phoneID(d)) {
                        self.onPhoneAppeared?(d)
                    }
                }
                completion?(unique)
            }
        }
    }

    private func render(all: [ADB.Device]) {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let ready = phones.filter(\.isReady)
        if ADB.path == nil {
            guide.isHidden = true
            list.isHidden = true
            emptyState.isHidden = false
            emptyTitle.stringValue = "adb is missing"
            emptyDetail.stringValue = "Reinstall Mdroid, or in Terminal run:\nbrew install --cask android-platform-tools"
        } else if ready.isEmpty || ProcessInfo.processInfo.environment["MDROID_PREVIEW_GUIDE"] != nil {
            // Walk the user through it, following what the phone is doing.
            emptyState.isHidden = true
            list.isHidden = true
            guide.isHidden = false
            guide.update(guideState(all: all))
        } else {
            emptyState.isHidden = true
            guide.isHidden = true
            list.isHidden = false
            for d in phones { list.addArrangedSubview(row(for: d)) }
        }
        window?.layoutIfNeeded()
    }

    private func guideState(all: [ADB.Device]) -> SetupGuideView.State {
        // Dev only: MDROID_PREVIEW_GUIDE=plug|samsung|xiaomi|allow|unlock shows a guide state.
        switch ProcessInfo.processInfo.environment["MDROID_PREVIEW_GUIDE"] {
        case "plug": return .plugIn
        case "samsung": return .enableDebugging(.init(name: "Galaxy S25", brand: .samsung, serial: nil))
        case "xiaomi": return .enableDebugging(.init(name: "Redmi Note 14", brand: .xiaomi, serial: nil))
        case "allow": return .allow(name: "Pixel 10 Pro XL")
        case "unlock": return .unlock(name: "Pixel 10 Pro XL")
        default: break
        }
        let usbName = usbPhones.first?.name ?? "Your phone"
        if let d = all.first(where: { $0.state == "unauthorized" }) {
            return .allow(name: d.model.isEmpty ? usbName : d.displayName)
        }
        if all.contains(where: { $0.state == "offline" && !$0.isWireless }) {
            return .unlock(name: usbName)
        }
        let adbSerials = Set(all.map(\.serial))
        if let phone = usbPhones.first(where: { $0.serial.map { !adbSerials.contains($0) } ?? true }) {
            return .enableDebugging(phone)
        }
        return .plugIn
    }

    private func row(for d: ADB.Device) -> NSView {
        let symbol = d.isWireless ? "wifi" : "cable.connector"
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let name = NSTextField(labelWithString: d.displayName)
        name.font = .systemFont(ofSize: 13, weight: .medium)
        let detailText: String
        switch d.state {
        case "device": detailText = d.isWireless ? "Wi-Fi" : "USB"
        case "unauthorized": detailText = "Tap “Allow” on the phone"
        default: detailText = d.state.capitalized
        }
        let detail = NSTextField(labelWithString: detailText)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = d.state == "unauthorized" ? .systemOrange : .secondaryLabelColor
        let labels = NSStackView(views: [name, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let mirror = NSButton(title: "Mirror", target: self, action: #selector(mirror(_:)))
        mirror.identifier = .init(d.serial)
        mirror.bezelStyle = .rounded
        mirror.isEnabled = d.isReady
        if phones.filter(\.isReady).count == 1 && d.isReady { mirror.keyEquivalent = "\r" }

        let row = NSStackView(views: [icon, labels, spacer, mirror])
        row.spacing = 10
        return row
    }

    @objc private func mirror(_ sender: NSButton) {
        guard let d = phones.first(where: { $0.serial == sender.identifier?.rawValue }) else { return }
        onMirror?(d)
    }

    @objc func showPairing() {
        showWindow(nil)
        let p = PairingController()
        p.onCancel = { [weak self] in self?.dismissPairing() }
        p.onConnected = { [weak self] d in
            self?.dismissPairing()
            self?.refresh()
            self?.onMirror?(d)
        }
        pairing = p
        window?.contentViewController?.presentAsSheet(p) ?? presentSheet(p)
    }

    private func presentSheet(_ p: PairingController) {
        let sheet = NSWindow(contentViewController: p)
        sheet.styleMask = [.titled]
        window?.beginSheet(sheet)
    }

    private func dismissPairing() {
        if let sheet = window?.attachedSheet { window?.endSheet(sheet) }
        pairing = nil
    }
}
