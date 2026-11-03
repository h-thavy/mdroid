import Foundation
import IOKit

/// Sees Android phones on USB *before* USB debugging is on (adb can't), so the setup
/// guide can say "your Pixel is plugged in — now turn on USB debugging".
enum USBPhones {
    struct Phone: Equatable {
        let name: String     // e.g. "Pixel 10 Pro XL"
        let brand: Brand
        let serial: String?  // usually equals the adb serial
    }

    enum Brand: Equatable {
        case pixel, samsung, xiaomi, oppo, vivo, huawei, motorola, other

        /// How to enable USB debugging, in the brand's own menu names.
        var steps: [String] {
            switch self {
            case .samsung:
                return ["Open Settings › About phone › Software information.",
                        "Tap Build number 7 times (enter your PIN if asked).",
                        "Go back to Settings › Developer options and turn on USB debugging."]
            case .xiaomi:
                return ["Open Settings › About phone.",
                        "Tap OS version (or MIUI version) 7 times.",
                        "Go to Settings › Additional settings › Developer options.",
                        "Turn on USB debugging and USB debugging (Security settings). The second one lets you control the phone."]
            case .oppo:
                return ["Open Settings › About device › Version.",
                        "Tap Build number 7 times.",
                        "Go to Settings › Additional settings › Developer options and turn on USB debugging."]
            case .vivo:
                return ["Open Settings › System management › About phone › Software version.",
                        "Tap Software version 7 times.",
                        "Go to Settings › System management › Developer options and turn on USB debugging."]
            case .huawei:
                return ["Open Settings › About phone.",
                        "Tap Build number 7 times.",
                        "Go to Settings › System & updates › Developer options and turn on USB debugging."]
            case .pixel, .motorola, .other:
                return ["Open Settings › About phone.",
                        "Scroll down and tap Build number 7 times (enter your PIN if asked).",
                        "Go to Settings › System › Developer options and turn on USB debugging."]
            }
        }
    }

    /// USB vendor IDs of Android phone makers.
    private static let vendors: [Int: Brand] = [
        0x18D1: .pixel,     // Google
        0x04E8: .samsung,
        0x2717: .xiaomi,
        0x22D9: .oppo,      // Oppo, Realme
        0x2A70: .oppo,      // OnePlus (ColorOS)
        0x2D95: .vivo,
        0x12D1: .huawei,    // Huawei, Honor
        0x339B: .huawei,    // Honor
        0x22B8: .motorola,
        0x2E04: .other,     // HMD / Nokia
        0x0FCE: .other,     // Sony
        0x1004: .other,     // LG
        0x0BB4: .other,     // HTC
        0x0B05: .other,     // Asus
        0x17EF: .other,     // Lenovo
        0x19D2: .other,     // ZTE
        0x2B4C: .other,     // Nothing
        0x1D5B: .other,     // Transsion (Tecno, Infinix, itel)
        0x29A9: .other,     // Fairphone
    ]

    static func connected() -> [Phone] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }

        var phones: [Phone] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }
            func prop(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let vid = prop("idVendor") as? Int, let brand = vendors[vid] else { continue }
            let product = (prop("USB Product Name") as? String) ?? (prop("kUSBProductString") as? String) ?? "Android phone"
            let serial = (prop("USB Serial Number") as? String) ?? (prop("kUSBSerialNumberString") as? String)
            phones.append(Phone(name: product, brand: brand, serial: serial))
        }
        return phones
    }
}
