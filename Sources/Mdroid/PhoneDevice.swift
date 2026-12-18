import Foundation

/// Unified representation of any connected Android or iOS device in Mdroid 2.0.
enum PhoneDevice: Equatable {
    case android(ADB.Device)
    case ios(IOSDevices.Device)

    enum Platform: String, CaseIterable {
        case android = "Android"
        case ios = "iOS"
    }

    var platform: Platform {
        switch self {
        case .android: return .android
        case .ios: return .ios
        }
    }

    /// Stable identifier across USB / Wi-Fi reconnects.
    var id: String {
        switch self {
        case .android(let d): return "android:\(Wireless.phoneID(d))"
        case .ios(let d): return "ios:\(d.id)"
        }
    }

    var displayName: String {
        switch self {
        case .android(let d): return d.displayName
        case .ios(let d): return d.name
        }
    }

    var modelSubtitle: String {
        switch self {
        case .android(let d):
            let transport = d.isWireless ? "Wi-Fi" : "USB"
            return "Android · \(transport)"
        case .ios(let d):
            var parts: [String] = []
            if !d.model.isEmpty && d.model != d.name { parts.append(d.model) }
            if !d.osVersion.isEmpty { parts.append("iOS \(d.osVersion)") }
            else { parts.append("iOS") }
            parts.append(d.isUSB ? "USB" : "Wi-Fi")
            return parts.joined(separator: " · ")
        }
    }

    var isWireless: Bool {
        switch self {
        case .android(let d): return d.isWireless
        case .ios(let d): return !d.isUSB
        }
    }

    var isReadyToMirror: Bool {
        switch self {
        case .android(let d): return d.isReady
        case .ios(let d): return d.canMirror
        }
    }

    var warningMessage: String? {
        switch self {
        case .android(let d):
            if d.state == "unauthorized" { return "Tap “Allow” on the phone" }
            if !d.isReady { return d.state.capitalized }
            return nil
        case .ios(let d):
            if d.needsTrust { return "Unlock iPhone & tap “Trust”" }
            if !d.canMirror { return "Waiting for USB screen stream…" }
            return nil
        }
    }
}
