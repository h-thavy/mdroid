import Foundation

/// Makes Wi-Fi automatic.
///
/// * Cable path (any Android): while a phone is on USB, Mdroid turns on adb-over-Wi-Fi
///   (`adb tcpip 5555`, once per phone boot) and remembers the phone's Wi-Fi address.
///   Unplug the cable and mirroring carries on over Wi-Fi; open Mdroid later on the same
///   network and it reconnects by itself.
/// * No cable (Android 11+): QR pairing with Wireless debugging (see PairingController).
///   After that, adb finds the phone over mDNS whenever Wireless debugging is on.
enum Wireless {
    static let port = 5555

    /// USB serial → last known Wi-Fi IPv4 address.
    private static var known: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: "knownPhones") as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "knownPhones") }
    }

    /// One identity per physical phone, whichever way it is connected.
    static func phoneID(_ d: ADB.Device) -> String {
        if let s = d.tlsPhoneSerial { return s }
        if d.serial.contains(":") {
            let ip = String(d.serial.split(separator: ":")[0])
            if let usb = known.first(where: { $0.value == ip })?.key { return usb }
        }
        return d.serial
    }

    /// Collapses USB + Wi-Fi entries of the same phone into one, preferring USB (faster).
    static func uniquePhones(_ devices: [ADB.Device]) -> [ADB.Device] {
        func rank(_ d: ADB.Device) -> Int { !d.isReady ? 3 : (d.isWireless ? 1 : 0) }
        var best: [String: ADB.Device] = [:]
        var order: [String] = []
        for d in devices {
            let id = phoneID(d)
            if let cur = best[id] {
                if rank(d) < rank(cur) { best[id] = d }
            } else {
                best[id] = d
                order.append(id)
            }
        }
        return order.compactMap { best[$0] }
    }

    /// Called (off the main thread) before mirroring a USB phone. Returns quickly when
    /// Wi-Fi is already set up; otherwise restarts the phone's adb in TCP mode (~2 s, once per boot).
    static func prepare(usbSerial: String) {
        guard Prefs.autoWifi, let ip = ADB.wifiAddress(serial: usbSerial) else { return }
        known[usbSerial] = ip
        let current = ADB.run(["shell", "getprop", "service.adb.tcp.port"], serial: usbSerial).text
        if current != String(port) {
            ADB.run(["tcpip", String(port)], serial: usbSerial)
            // adbd restarts: wait for the USB connection to come back
            Thread.sleep(forTimeInterval: 1)
            for _ in 0..<20 {
                if ADB.devices().contains(where: { $0.serial == usbSerial && $0.isReady }) { break }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        ADB.run(["connect", "\(ip):\(port)"], timeout: 4)
    }

    /// The Wi-Fi serial for a phone, connecting if needed. Used when its cable is unplugged.
    static func wifiSerial(for phone: String) -> String? {
        let devices = ADB.devices()
        if let d = devices.first(where: { $0.isReady && $0.isWireless && phoneID($0) == phone }) { return d.serial }
        guard let ip = known[phone] else { return nil }
        let r = ADB.run(["connect", "\(ip):\(port)"], timeout: 4)
        guard r.text.contains("connected to") else { return nil }
        let serial = "\(ip):\(port)"
        for _ in 0..<10 {
            if ADB.devices().contains(where: { $0.serial == serial && $0.isReady }) { return serial }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return nil
    }

    private static var lastReconnect = Date.distantPast

    /// Tries remembered phones that aren't connected (at most every 10 s). Off the main thread.
    static func reconnectKnown(present: [ADB.Device]) {
        guard Prefs.autoWifi, Date().timeIntervalSince(lastReconnect) > 10 else { return }
        lastReconnect = Date()
        let presentIDs = Set(present.filter(\.isReady).map(phoneID))
        let missing = known.filter { !presentIDs.contains($0.key) }
        guard !missing.isEmpty else { return }
        let group = DispatchGroup()
        for ip in Set(missing.values) {
            DispatchQueue.global().async(group: group) {
                ADB.run(["connect", "\(ip):\(port)"], timeout: 3)
            }
        }
        group.wait()
    }
}
