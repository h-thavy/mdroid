import Foundation

/// Thin wrapper around the `adb` command-line tool.
enum ADB {
    /// Finds adb even when the app is launched from Finder (which gives it a minimal PATH).
    static let path: String? = {
        let env = ProcessInfo.processInfo.environment
        var candidates: [String] = []
        if let p = env["ADB"] { candidates.append(p) }
        for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
            if let home = env[key] { candidates.append(home + "/platform-tools/adb") }
        }
        candidates += [
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            NSHomeDirectory() + "/Library/Android/sdk/platform-tools/adb",
            // where install.sh puts Google's platform-tools when Homebrew isn't available
            NSHomeDirectory() + "/Library/Application Support/Mdroid/platform-tools/adb",
        ]
        candidates += (env["PATH"] ?? "").split(separator: ":").map { "\($0)/adb" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    struct Result {
        let status: Int32
        let output: Data
        var text: String { String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        var ok: Bool { status == 0 }
    }

    enum Failure: LocalizedError {
        case notInstalled
        var errorDescription: String? {
            "adb was not found. Install it with: brew install --cask android-platform-tools"
        }
    }

    static func makeProcess(_ args: [String], serial: String? = nil) throws -> Process {
        guard let path else { throw Failure.notInstalled }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = (serial.map { ["-s", $0] } ?? []) + args
        p.standardInput = FileHandle.nullDevice
        return p
    }

    /// Runs adb synchronously. Call off the main thread. stdout and stderr are merged
    /// unless `stdoutOnly` is set (needed for binary output such as screencap).
    @discardableResult
    static func run(_ args: [String], serial: String? = nil, stdoutOnly: Bool = false,
                    timeout: TimeInterval? = nil) -> Result {
        guard let p = try? makeProcess(args, serial: serial) else {
            return Result(status: -1, output: Data(Failure.notInstalled.errorDescription!.utf8))
        }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = stdoutOnly ? FileHandle.nullDevice : pipe
        do { try p.run() } catch {
            return Result(status: -1, output: Data(error.localizedDescription.utf8))
        }
        if let timeout { // e.g. `adb connect` to a phone that is no longer on the network
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if p.isRunning { p.terminate() } }
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Result(status: p.terminationStatus, output: data)
    }

    struct Device: Equatable {
        let serial: String
        let state: String          // "device", "unauthorized", "offline", ...
        let model: String
        var isReady: Bool { state == "device" }
        var isWireless: Bool { serial.contains(":") || serial.contains("._adb-tls-connect") }
        var displayName: String { model.isEmpty ? serial : model.replacingOccurrences(of: "_", with: " ") }
        /// mDNS (Wireless debugging) serials look like `adb-<serial>-<suffix>._adb-tls-connect._tcp`.
        var tlsPhoneSerial: String? {
            guard serial.hasPrefix("adb-"), serial.contains("._adb-tls-connect") else { return nil }
            let body = serial.dropFirst(4).prefix { $0 != "." }
            guard let dash = body.lastIndex(of: "-") else { return String(body) }
            return String(body[..<dash])
        }
    }

    static func devices() -> [Device] {
        let r = run(["devices", "-l"])
        guard r.ok else { return [] }
        return r.text.split(separator: "\n").dropFirst().compactMap { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 2 else { return nil }
            let model = parts.first { $0.hasPrefix("model:") }.map { String($0.dropFirst(6)) } ?? ""
            return Device(serial: parts[0], state: parts[1], model: model)
        }
    }

    /// Reads the phone's Wi-Fi IPv4 address (used to switch a USB device to wireless).
    static func wifiAddress(serial: String) -> String? {
        let r = run(["shell", "ip", "-f", "inet", "addr", "show", "wlan0"], serial: serial)
        guard let range = r.text.range(of: #"inet (\d+\.\d+\.\d+\.\d+)"#, options: .regularExpression) else { return nil }
        return String(r.text[range].dropFirst(5))
    }
}
