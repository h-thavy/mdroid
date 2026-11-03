import AppKit
import CoreImage.CIFilterBuiltins

/// "Connect with Wi-Fi": shows a QR code the phone scans from
/// Settings › Developer options › Wireless debugging › Pair device with QR code.
/// adb then finds the phone over mDNS, pairs, and connects. No cable, Android 11+.
final class PairingController: NSViewController {
    var onConnected: ((ADB.Device) -> Void)?
    var onCancel: (() -> Void)?

    private let name = "mdroid-" + String((0..<6).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement()! })
    private let code = String(format: "%06d", Int.random(in: 0...999_999))
    private let status = NSTextField(labelWithString: "Waiting for your phone…")
    private let spinner = NSProgressIndicator()
    private var cancelled = false
    private var before: Set<String> = []

    override func loadView() {
        let title = NSTextField(labelWithString: "Connect with Wi-Fi")
        title.font = .systemFont(ofSize: 17, weight: .semibold)

        let qr = NSImageView(image: Self.qrImage("WIFI:T:ADB;S:\(name);P:\(code);;", size: 220))
        qr.wantsLayer = true
        qr.layer?.cornerRadius = 10
        qr.layer?.masksToBounds = true
        qr.widthAnchor.constraint(equalToConstant: 220).isActive = true
        qr.heightAnchor.constraint(equalToConstant: 220).isActive = true

        let steps = NSStackView(views: [
            Self.step(1, "Put your phone on the same Wi-Fi as this Mac."),
            Self.step(2, "On the phone, open Settings › System › Developer options › Wireless debugging and turn it on."),
            Self.step(3, "Tap “Pair device with QR code” and scan this code."),
        ])
        steps.orientation = .vertical
        steps.alignment = .leading
        steps.spacing = 8

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        let statusRow = NSStackView(views: [spinner, status])
        statusRow.spacing = 6

        let note = NSTextField(wrappingLabelWithString:
            "You only pair once. After that Mdroid connects by itself whenever Wireless debugging is on. Needs Android 11 or newer — on older phones, plug in the cable once instead.")
        note.font = .systemFont(ofSize: 11)
        note.textColor = .tertiaryLabelColor

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPairing))
        cancel.keyEquivalent = "\u{1b}"

        let stack = NSStackView(views: [title, qr, steps, statusRow, note, cancel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 26, bottom: 18, right: 26)
        stack.setCustomSpacing(18, after: qr)
        for v in [steps, note] {
            v.widthAnchor.constraint(equalToConstant: 320).isActive = true
        }
        stack.widthAnchor.constraint(equalToConstant: 372).isActive = true
        view = stack
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        Thread.detachNewThread { [weak self] in self?.pairLoop() }
    }

    @objc private func cancelPairing() {
        cancelled = true
        onCancel?()
    }

    private func setStatus(_ s: String) {
        DispatchQueue.main.async { self.status.stringValue = s }
    }

    private func pairLoop() {
        before = Set(ADB.devices().map(\.serial))
        // 1. Wait for the phone to advertise our pairing service.
        var address: String?
        while !cancelled, address == nil {
            address = ADB.run(["mdns", "services"], timeout: 5).text
                .split(separator: "\n")
                .first { $0.contains(name) && $0.contains("_adb-tls-pairing") }
                .flatMap { $0.split(whereSeparator: { $0 == "\t" || $0 == " " }).last.map(String.init) }
            if address == nil { Thread.sleep(forTimeInterval: 1) }
        }
        guard !cancelled, let address else { return }

        // 2. Pair.
        setStatus("Pairing…")
        let r = ADB.run(["pair", address, code], timeout: 20)
        guard r.text.contains("Successfully paired") else {
            setStatus("Pairing failed. Scan the code again.")
            return
        }

        // 3. adb auto-connects paired phones it sees over mDNS; nudge it if it doesn't.
        setStatus("Paired! Connecting…")
        for attempt in 0..<30 where !cancelled {
            if let d = ADB.devices().first(where: { $0.isReady && $0.isWireless && !before.contains($0.serial) }) {
                DispatchQueue.main.async { self.onConnected?(d) }
                return
            }
            if attempt % 5 == 4 {
                let services = ADB.run(["mdns", "services"], timeout: 5).text.split(separator: "\n")
                for line in services where line.contains("_adb-tls-connect") {
                    if let addr = line.split(whereSeparator: { $0 == "\t" || $0 == " " }).last {
                        ADB.run(["connect", String(addr)], timeout: 4)
                    }
                }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        setStatus("Paired, but couldn't connect. Check both are on the same Wi-Fi.")
    }

    private static func step(_ n: Int, _ text: String) -> NSView {
        let badge = NSTextField(labelWithString: "\(n)")
        badge.font = .systemFont(ofSize: 11, weight: .bold)
        badge.alignment = .center
        badge.textColor = .white
        badge.wantsLayer = true
        badge.drawsBackground = true
        badge.backgroundColor = NSColor(red: 0.13, green: 0.71, blue: 0.45, alpha: 1)
        badge.layer?.cornerRadius = 9
        badge.widthAnchor.constraint(equalToConstant: 18).isActive = true
        badge.heightAnchor.constraint(equalToConstant: 18).isActive = true
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 13)
        let row = NSStackView(views: [badge, label])
        row.alignment = .top
        row.spacing = 8
        return row
    }

    private static func qrImage(_ text: String, size: CGFloat) -> NSImage {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage else { return NSImage() }
        let padded = out.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let rep = NSCIImageRep(ciImage: padded)
        let img = NSImage(size: NSSize(width: size, height: size))
        img.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()
        NSGraphicsContext.current?.imageInterpolation = .none
        rep.draw(in: NSRect(x: 12, y: 12, width: size - 24, height: size - 24))
        img.unlockFocus()
        return img
    }
}
