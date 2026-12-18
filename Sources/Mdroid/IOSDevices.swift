import Foundation
import AVFoundation
import CoreMediaIO
import IOKit

/// Discovers USB-connected iPhones & iPads using CoreMediaIO (for 60fps native video + audio),
/// usbmuxd (for instant USB UDID detection), and `xcrun devicectl` (for model name, iOS version,
/// and Developer Mode status). Works with ANY Apple ID — no iPhone Mirroring restriction.
enum IOSDevices {
    struct Device: Equatable {
        /// Unique identifier (UDID when known, otherwise CoreMediaIO capture uniqueID).
        let id: String
        /// Hardware UDID (e.g. `00008030-001A14C60A68802E`) used for touch control & app install.
        let udid: String?
        /// CoreMediaIO `AVCaptureDevice.uniqueID` used to open the 60fps video+audio stream.
        let captureUniqueID: String?
        /// User-friendly name (e.g. "Hang Chanthavy").
        let name: String
        /// Hardware model (e.g. "iPhone 11 Pro Max").
        let model: String
        /// OS version (e.g. "27.2.1" or "18.7.12").
        let osVersion: String
        /// True when plugged in over USB and ready for CoreMediaIO screen mirroring.
        let canMirror: Bool
        /// True when iOS Developer Mode is enabled (or unknown/not yet checked).
        let developerModeEnabled: Bool
        /// True if plugged in over USB but not yet trusted ("Trust This Computer").
        let needsTrust: Bool
        /// True when connected over USB (false if only seen on Wi-Fi via devicectl).
        let isUSB: Bool
    }

    struct SigningTeam: Equatable {
        let teamID: String
        let teamName: String
        let provisionedCount: Int
        var displayName: String {
            teamName.isEmpty ? teamID : "\(teamName) (\(teamID))"
        }
    }

    struct DeviceCtlInfo {
        let udid: String
        let name: String
        let model: String
        let osVersion: String
        let isWired: Bool
        let developerModeEnabled: Bool
    }

    private static var cmioEnabled = false
    private static let lock = NSLock()
    private static var cachedDeviceCtl: [String: DeviceCtlInfo] = [:]
    private static var lastDeviceCtlRefresh = Date.distantPast
    private static var deviceCtlInFlight = false

    /// Must be called once at app launch so macOS exposes USB iPhones as AVCaptureDevices.
    static func enableScreenCaptureDevices() {
        guard !cmioEnabled else { return }
        cmioEnabled = true
        var prop = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var allow: UInt32 = 1
        CMIOObjectSetPropertyData(
            CMIOObjectID(kCMIOObjectSystemObject),
            &prop,
            0,
            nil,
            UInt32(MemoryLayout<UInt32>.size),
            &allow
        )
    }

    /// Returns live `AVCaptureDevice` instances for all currently mirrorable USB iOS devices.
    static func captureDevices() -> [AVCaptureDevice] {
        enableScreenCaptureDevices()
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external],
            mediaType: .muxed,
            position: .unspecified
        )
        return session.devices.filter { $0.hasMediaType(.muxed) || $0.modelID.contains("iOS") }
    }

    static func captureDevice(forUniqueID uid: String) -> AVCaptureDevice? {
        captureDevices().first { $0.uniqueID == uid }
    }

    /// Discovers all connected iPhones/iPads. Call off the main thread.
    static func discover() -> [Device] {
        enableScreenCaptureDevices()
        let captures = captureDevices()
        let usbMuxDevices = USBMux.listUSBDevices()
        refreshDeviceCtlIfNeeded(force: !usbMuxDevices.isEmpty && cachedDeviceCtl.isEmpty)

        lock.lock()
        let infoByUDID = cachedDeviceCtl
        lock.unlock()

        var usedUDIDs = Set<String>()
        var result: [Device] = []

        // 1. Start with every mirrorable CoreMediaIO capture device (USB + trusted).
        for cap in captures {
            let capClean = cap.uniqueID.replacingOccurrences(of: "-", with: "").lowercased()
            var matchedUDID: String?

            // Strategy A: Direct UDID match (macOS 14–15 where uniqueID == UDID)
            if let direct = usbMuxDevices.first(where: {
                $0.udid.replacingOccurrences(of: "-", with: "").lowercased() == capClean
            }) {
                matchedUDID = direct.udid
            }

            // Strategy B: Match capture localizedName to devicectl wired device name (macOS 26–27)
            if matchedUDID == nil {
                matchedUDID = usbMuxDevices.first(where: { mux in
                    !usedUDIDs.contains(mux.udid) && infoByUDID[mux.udid]?.name == cap.localizedName
                })?.udid
            }

            // Strategy C: If capture localizedName matches any devicectl name
            if matchedUDID == nil {
                matchedUDID = infoByUDID.values.first(where: {
                    !usedUDIDs.contains($0.udid) && $0.name == cap.localizedName
                })?.udid
            }

            // Strategy D: Single remaining USB mux device fallback
            if matchedUDID == nil {
                let remaining = usbMuxDevices.filter { !usedUDIDs.contains($0.udid) }
                if remaining.count == 1 {
                    matchedUDID = remaining[0].udid
                }
            }

            if let u = matchedUDID { usedUDIDs.insert(u) }
            let info = matchedUDID.flatMap { infoByUDID[$0] }
            let id = matchedUDID ?? cap.uniqueID

            result.append(Device(
                id: id,
                udid: matchedUDID,
                captureUniqueID: cap.uniqueID,
                name: info?.name ?? cap.localizedName,
                model: info?.model ?? "iPhone",
                osVersion: info?.osVersion ?? "",
                canMirror: true,
                developerModeEnabled: info?.developerModeEnabled ?? true,
                needsTrust: false,
                isUSB: true
            ))
        }

        // 2. USB devices seen by usbmuxd that aren't exposing CoreMediaIO yet (usually awaiting "Trust" or waking up).
        for mux in usbMuxDevices where !usedUDIDs.contains(mux.udid) {
            let info = infoByUDID[mux.udid]
            result.append(Device(
                id: mux.udid,
                udid: mux.udid,
                captureUniqueID: nil,
                name: info?.name ?? "iPhone",
                model: info?.model ?? "iPhone (USB)",
                osVersion: info?.osVersion ?? "",
                canMirror: false,
                developerModeEnabled: info?.developerModeEnabled ?? false,
                needsTrust: info == nil,
                isUSB: true
            ))
            usedUDIDs.insert(mux.udid)
        }

        // 3. Fallback: USB Apple mobile devices seen via IOKit before usbmuxd/trust completes.
        if result.isEmpty {
            for usbName in rawUSBApplePhones() {
                result.append(Device(
                    id: "usb-ios-\(usbName)",
                    udid: nil,
                    captureUniqueID: nil,
                    name: usbName,
                    model: "iOS Device",
                    osVersion: "",
                    canMirror: false,
                    developerModeEnabled: false,
                    needsTrust: true,
                    isUSB: true
                ))
            }
        }

        return result
    }

    /// Queries `xcrun devicectl list devices` in the background (throttled every 6s).
    static func refreshDeviceCtlIfNeeded(force: Bool = false) {
        lock.lock()
        let stale = Date().timeIntervalSince(lastDeviceCtlRefresh) > 6
        guard (force || stale) && !deviceCtlInFlight else { lock.unlock(); return }
        deviceCtlInFlight = true
        lock.unlock()

        let work = {
            defer {
                lock.lock()
                lastDeviceCtlRefresh = Date()
                deviceCtlInFlight = false
                lock.unlock()
            }
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("mdroid-devicectl-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: tmp) }

            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            p.arguments = ["devicectl", "list", "devices", "--json-output", tmp.path]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            do {
                try p.run()
                let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: timer)
                p.waitUntilExit()
                timer.cancel()
            } catch {
                return
            }

            guard let data = try? Data(contentsOf: tmp),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let res = root["result"] as? [String: Any],
                  let list = res["devices"] as? [[String: Any]] else { return }

            var parsed: [String: DeviceCtlInfo] = [:]
            for item in list {
                let hw = item["hardwareProperties"] as? [String: Any] ?? [:]
                let props = item["deviceProperties"] as? [String: Any] ?? [:]
                let conn = item["connectionProperties"] as? [String: Any] ?? [:]
                guard let udid = hw["udid"] as? String, !udid.isEmpty else { continue }
                let reality = hw["reality"] as? String ?? "physical"
                guard reality == "physical" else { continue }
                let name = (props["name"] as? String) ?? "iPhone"
                let model = (hw["marketingName"] as? String) ?? (hw["productType"] as? String) ?? "iPhone"
                let os = (props["osVersionNumber"] as? String) ?? ""
                let transport = (conn["transportType"] as? String) ?? ""
                let devMode = (props["developerModeStatus"] as? String) ?? "enabled"
                parsed[udid] = DeviceCtlInfo(
                    udid: udid,
                    name: name,
                    model: model,
                    osVersion: os,
                    isWired: transport == "wired",
                    developerModeEnabled: devMode == "enabled"
                )
            }
            lock.lock()
            cachedDeviceCtl = parsed
            lock.unlock()
        }

        if force {
            work()
        } else {
            DispatchQueue.global(qos: .utility).async(execute: work)
        }
    }

    /// Detects Apple mobile devices on USB via IOKit (even before Trust is accepted).
    private static func rawUSBApplePhones() -> [String] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }

        var names: [String] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            func prop(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let vid = prop("idVendor") as? Int, vid == 0x05AC else { continue }
            let isIOS = (prop("SupportsIPhoneOS") as? Bool) == true
            let product = (prop("USB Product Name") as? String) ?? (prop("kUSBProductString") as? String) ?? ""
            if isIOS || product.contains("iPhone") || product.contains("iPad") {
                names.append(product.isEmpty ? "iPhone" : product)
            }
        }
        return names
    }

    // MARK: - Signing Teams & App Install

    /// Discovers Apple Development Team IDs available on this Mac from Xcode's provisioning profiles
    /// (sorted with teams that have the most provisioned devices first).
    static func availableSigningTeams() -> [SigningTeam] {
        let dirs = [
            NSHomeDirectory() + "/Library/Developer/Xcode/UserData/Provisioning Profiles",
            NSHomeDirectory() + "/Library/MobileDevice/Provisioning Profiles",
        ]
        var teams: [String: SigningTeam] = [:]
        for dir in dirs {
            guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for file in files where file.hasSuffix(".mobileprovision") {
                let path = dir + "/" + file
                guard let raw = try? Data(contentsOf: URL(fileURLWithPath: path)) else { continue }
                // Extract embedded XML plist directly (no subprocess needed!)
                let startToken = Data("<plist".utf8)
                let endToken = Data("</plist>".utf8)
                guard let s = raw.range(of: startToken), let e = raw.range(of: endToken), s.lowerBound < e.upperBound else {
                    continue
                }
                let xml = raw[s.lowerBound..<e.upperBound]
                guard let dict = (try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil)) as? [String: Any],
                      let ids = dict["TeamIdentifier"] as? [String], let tid = ids.first else { continue }
                let name = (dict["TeamName"] as? String) ?? ""
                let devCount = (dict["ProvisionedDevices"] as? [String])?.count ?? 0
                if let existing = teams[tid] {
                    if devCount > existing.provisionedCount {
                        teams[tid] = SigningTeam(teamID: tid, teamName: name, provisionedCount: devCount)
                    }
                } else {
                    teams[tid] = SigningTeam(teamID: tid, teamName: name, provisionedCount: devCount)
                }
            }
        }
        return teams.values.sorted {
            if $0.provisionedCount != $1.provisionedCount { return $0.provisionedCount > $1.provisionedCount }
            return $0.teamName < $1.teamName
        }
    }

    /// True if full Xcode (not just Command Line Tools) is available for building/running the iOS control helper.
    static var hasXcode: Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["-p"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return p.terminationStatus == 0 && out.contains("Xcode")
    }

    /// Installs an `.ipa` or `.app` onto an iOS device via `xcrun devicectl`.
    static func installApp(url: URL, udid: String) -> (ok: Bool, message: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["devicectl", "device", "install", "app", "--device", udid, url.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return (p.terminationStatus == 0, text)
        } catch {
            return (false, error.localizedDescription)
        }
    }
}
