import Foundation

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
    /// Turn on adb-over-Wi-Fi while plugged in, so unplugging keeps mirroring (Android).
    static var autoWifi: Bool {
        get { UserDefaults.standard.object(forKey: "autoWifi") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoWifi") }
    }
    static var screenOffWhileMirroring: Bool {
        get { UserDefaults.standard.bool(forKey: "screenOff") }
        set { UserDefaults.standard.set(newValue, forKey: "screenOff") }
    }
    /// Float mirror windows above other apps (great for live demos & screen sharing).
    static var alwaysOnTop: Bool {
        get { UserDefaults.standard.bool(forKey: "alwaysOnTop") }
        set { UserDefaults.standard.set(newValue, forKey: "alwaysOnTop") }
    }
    /// Link open mirror windows together so dragging one moves all of them in lockstep.
    static var stickWindows: Bool {
        get { UserDefaults.standard.object(forKey: "stickWindows") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "stickWindows") }
    }
    /// Automatically start the lightweight XCUITest touch/keyboard helper when mirroring an iPhone.
    static var autoIOSControl: Bool {
        get { UserDefaults.standard.object(forKey: "autoIOSControl") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoIOSControl") }
    }
    /// Selected Apple Development Team ID for signing the iOS touch control helper.
    static var iosTeamID: String? {
        get { UserDefaults.standard.string(forKey: "iosTeamID") }
        set { UserDefaults.standard.set(newValue, forKey: "iosTeamID") }
    }
    /// Tracks whether the user has completed the Mdroid 2.0 onboarding walkthrough.
    static var hasCompletedOnboarding: Bool {
        get { UserDefaults.standard.bool(forKey: "hasCompletedOnboarding_v2") }
        set { UserDefaults.standard.set(newValue, forKey: "hasCompletedOnboarding_v2") }
    }
}
