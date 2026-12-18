import Foundation

/// Manages the one-time cached `xcodebuild build-for-testing` of `IOSControlRunner` per signing team,
/// so launching touch control on 2+ iPhones simultaneously builds only once and reuses the artifact.
final class IOSControlBuildManager {
    static let shared = IOSControlBuildManager()

    private let lock = NSLock()
    private var inFlightBuilds: [String: [(Result<URL, Error>) -> Void]] = [:]

    struct BuildError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static var cacheRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mdroid/IOSControlBuild-v3", isDirectory: true)
    }

    static func runnerProjectURL() -> URL? {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("IOSControlRunner/MdroidControl.xcodeproj"),
           FileManager.default.fileExists(atPath: bundled.path) {
            return bundled
        }
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = dir.appendingPathComponent("IOSControlRunner/MdroidControl.xcodeproj")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    static func existingXCTestRun(for teamID: String) -> URL? {
        let products = cacheRoot
            .appendingPathComponent(teamID, isDirectory: true)
            .appendingPathComponent("Build/Products", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil) else {
            return nil
        }
        return items.first { $0.pathExtension == "xctestrun" }
    }

    func ensureBuilt(teamID: String, udid: String, forceRebuild: Bool = false,
                     onProgress: ((String) -> Void)? = nil,
                     completion: @escaping (Result<URL, Error>) -> Void) {
        if !forceRebuild, let existing = Self.existingXCTestRun(for: teamID) {
            completion(.success(existing))
            return
        }

        lock.lock()
        if var waiters = inFlightBuilds[teamID] {
            waiters.append(completion)
            inFlightBuilds[teamID] = waiters
            lock.unlock()
            onProgress?("Building iOS control helper…")
            return
        }
        inFlightBuilds[teamID] = [completion]
        lock.unlock()

        onProgress?("Building iOS control helper (one-time)…")

        DispatchQueue.global(qos: .userInitiated).async {
            let result = self.runBuild(teamID: teamID, udid: udid)
            self.lock.lock()
            let waiters = self.inFlightBuilds.removeValue(forKey: teamID) ?? []
            self.lock.unlock()
            for cb in waiters { cb(result) }
        }
    }

    private func runBuild(teamID: String, udid: String) -> Result<URL, Error> {
        guard IOSDevices.hasXcode else {
            return .failure(BuildError("Xcode is required to build the iOS control helper. Install Xcode from the App Store."))
        }
        guard let projectURL = Self.runnerProjectURL() else {
            return .failure(BuildError("IOSControlRunner project is missing from the app bundle."))
        }

        let derived = Self.cacheRoot.appendingPathComponent(teamID, isDirectory: true)
        try? FileManager.default.createDirectory(at: derived, withIntermediateDirectories: true)

        let bundlePrefix = "dev.mdroid.ioscontrol.\(teamID.lowercased())"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcodebuild")
        p.arguments = [
            "build-for-testing",
            "-project", projectURL.path,
            "-scheme", "MdroidControl",
            "-configuration", "Release",
            "-destination", "id=\(udid)",
            "-derivedDataPath", derived.path,
            "-allowProvisioningUpdates",
            "DEVELOPMENT_TEAM=\(teamID)",
            "MDROID_BUNDLE_PREFIX=\(bundlePrefix)",
        ]
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe

        do {
            try p.run()
        } catch {
            return .failure(BuildError("Could not run xcodebuild: \(error.localizedDescription)"))
        }
        let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()

        if p.terminationStatus == 0, let xctestrun = Self.existingXCTestRun(for: teamID) {
            return .success(xctestrun)
        }
        let log = String(decoding: outputData, as: UTF8.self)
        return .failure(BuildError(Self.summarizeBuildError(log)))
    }

    private static func summarizeBuildError(_ log: String) -> String {
        if log.contains("No profiles for") || log.contains("not registered") || log.contains("No devices") {
            return "This iPhone isn't registered with your Xcode signing team yet. Open Xcode › Settings › Accounts or plug the phone in with Xcode open once."
        }
        if log.contains("Developer Mode") {
            return "Enable Developer Mode on the iPhone: Settings › Privacy & Security › Developer Mode."
        }
        if log.contains("Signing for") && log.contains("requires a development team") {
            return "Select an Apple Development Team in Mdroid Settings."
        }
        let errLines = log.split(separator: "\n")
            .filter { $0.contains("error:") || $0.contains("Error:") }
            .suffix(3)
            .map(String.init)
        if !errLines.isEmpty {
            return errLines.joined(separator: "\n")
        }
        return "Could not build iOS control helper. Make sure Xcode is signed in with an Apple ID."
    }
}

/// Manages one iPhone's XCUITest control server (`xcodebuild test-without-building`)
/// and sends direct zero-proxy HTTP touch/drag/scroll/keyboard/button commands straight over `/var/run/usbmuxd`.
final class IOSControlClient {
    enum State: Equatable {
        case idle
        case starting(String)
        case ready
        case failed(String)

        var isReady: Bool {
            if case .ready = self { return true }
            return false
        }
        var isStarting: Bool {
            if case .starting = self { return true }
            return false
        }
    }

    let udid: String
    private static let devicePort: UInt16 = 8100
    var onStateChange: ((State) -> Void)?
    private(set) var state: State = .idle {
        didSet {
            guard state != oldValue else { return }
            let s = state
            DispatchQueue.main.async { [weak self] in self?.onStateChange?(s) }
        }
    }

    private var cachedDeviceID: Int?
    private var runnerProcess: Process?
    private var runnerLog = Data()
    private let lock = NSLock()
    private var stopped = false
    private let commandQueue = DispatchQueue(label: "mdroid.ios.control.cmd", qos: .userInteractive)

    // Smooth scroll coalescing
    private var pendingScrollDX: Double = 0
    private var pendingScrollDY: Double = 0
    private var pendingScrollAnchor: CGPoint = CGPoint(x: 0.5, y: 0.5)
    private var scrollWorkItem: DispatchWorkItem?

    init(udid: String) {
        self.udid = udid
    }

    deinit {
        stop()
    }

    func start(teamID: String? = nil) {
        lock.lock()
        if case .starting = state { lock.unlock(); return }
        if case .ready = state { lock.unlock(); return }
        stopped = false
        runnerLog.removeAll()
        cachedDeviceID = nil
        lock.unlock()

        let resolvedTeam = teamID ?? Prefs.iosTeamID ?? IOSDevices.availableSigningTeams().first?.teamID
        guard let team = resolvedTeam, !team.isEmpty else {
            state = .failed("No Xcode Apple Development Team found. Sign in to Xcode › Settings › Accounts once.")
            return
        }

        state = .starting("Connecting touch control…")

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self, !self.isStopped() else { return }

            // 1. Fast-path: check if control server is ALREADY running on this iPhone!
            if self.checkHealthSync(timeoutSec: 1) {
                self.state = .ready
                return
            }

            // 2. Ensure control runner is built (cached after first time)
            IOSControlBuildManager.shared.ensureBuilt(
                teamID: team,
                udid: self.udid,
                onProgress: { [weak self] msg in
                    guard let self, !self.isStopped() else { return }
                    self.state = .starting(msg)
                },
                completion: { [weak self] result in
                    guard let self, !self.isStopped() else { return }
                    switch result {
                    case .failure(let err):
                        self.state = .failed(err.localizedDescription)
                    case .success(let xctestrun):
                        self.launchRunner(xctestrun: xctestrun, teamID: team, allowRebuild: true)
                    }
                }
            )
        }
    }

    func stop() {
        lock.lock()
        stopped = true
        let p = runnerProcess; runnerProcess = nil
        cachedDeviceID = nil
        lock.unlock()

        scrollWorkItem?.cancel()
        scrollWorkItem = nil
        if let p, p.isRunning { p.terminate() }
        state = .idle
    }

    private func isStopped() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return stopped
    }

    private func launchRunner(xctestrun: URL, teamID: String, allowRebuild: Bool) {
        guard !isStopped() else { return }
        state = .starting("Starting touch control on iPhone…")

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcodebuild")
        p.arguments = [
            "test-without-building",
            "-xctestrun", xctestrun.path,
            "-destination", "id=\(udid)",
            "-only-testing:ControlUITests/ControlServerTests/testRunControlServer",
        ]
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            guard let self, !chunk.isEmpty else { h.readabilityHandler = nil; return }
            self.lock.lock()
            self.runnerLog.append(chunk)
            if self.runnerLog.count > 16384 { self.runnerLog = self.runnerLog.suffix(16384) }
            self.lock.unlock()
        }

        do {
            try p.run()
        } catch {
            state = .failed("Could not launch control runner: \(error.localizedDescription)")
            return
        }

        lock.lock()
        runnerProcess = p
        lock.unlock()

        // Poll /health directly over USBMux until runner comes up (~4-8s on cold launch)
        let deadline = Date().addingTimeInterval(35)
        var sawReadyLog = false
        while Date() < deadline && !isStopped() {
            lock.lock()
            if !sawReadyLog, String(decoding: runnerLog, as: UTF8.self).contains("READY on port 8100") {
                sawReadyLog = true
            }
            lock.unlock()

            if checkHealthSync(timeoutSec: 2) {
                state = .ready
                monitorRunnerExit(p)
                return
            }
            if !p.isRunning {
                break
            }
            Thread.sleep(forTimeInterval: sawReadyLog ? 0.2 : 0.45)
        }

        guard !isStopped() else { return }

        lock.lock()
        let logText = String(decoding: runnerLog, as: UTF8.self)
        lock.unlock()

        if allowRebuild && !sawReadyLog && (logText.contains("profile") || logText.contains("provision") || logText.contains("code signature")) {
            p.terminate()
            state = .starting("Registering this iPhone for touch control…")
            IOSControlBuildManager.shared.ensureBuilt(
                teamID: teamID,
                udid: udid,
                forceRebuild: true,
                onProgress: { [weak self] msg in
                    guard let self, !self.isStopped() else { return }
                    self.state = .starting(msg)
                },
                completion: { [weak self] result in
                    guard let self, !self.isStopped() else { return }
                    switch result {
                    case .failure(let err):
                        self.state = .failed(err.localizedDescription)
                    case .success(let freshRun):
                        self.launchRunner(xctestrun: freshRun, teamID: teamID, allowRebuild: false)
                    }
                }
            )
            return
        }

        if p.isRunning { p.terminate() }
        state = .failed(Self.summarizeLaunchError(logText))
    }

    private func monitorRunnerExit(_ p: Process) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            p.waitUntilExit()
            guard let self, !self.isStopped() else { return }
            self.state = .failed("Touch control stopped on iPhone. Click the hand icon to restart.")
        }
    }

    private static func summarizeLaunchError(_ log: String) -> String {
        if log.contains("Developer Mode") {
            return "Turn on Developer Mode on this iPhone:\nSettings › Privacy & Security › Developer Mode."
        }
        if log.contains("verify") || log.contains("Untrusted") || log.contains("trust") {
            return "Trust the developer certificate on this iPhone:\nSettings › General › VPN & Device Management."
        }
        if log.contains("locked") || log.contains("Passcode") {
            return "Unlock the iPhone first, then click Retry."
        }
        return "Touch control couldn't start. Make sure the iPhone is unlocked and Developer Mode is enabled."
    }

    // MARK: - Direct Zero-Proxy HTTP over USBMux

    private func sendDirect(method: String, path: String, jsonBody: Data? = nil, timeoutSec: Int = 4) -> USBMux.HTTPResponse? {
        lock.lock()
        let devID = cachedDeviceID
        lock.unlock()

        if let devID,
           let resp = USBMux.httpRequest(deviceID: devID, devicePort: Self.devicePort,
                                         method: method, path: path, jsonBody: jsonBody, timeoutSec: timeoutSec) {
            return resp
        }

        // Resolve fresh DeviceID (handles initial connect or USB re-enumeration)
        guard let freshID = USBMux.resolveDeviceID(udid: udid) else { return nil }
        lock.lock()
        cachedDeviceID = freshID
        lock.unlock()
        return USBMux.httpRequest(deviceID: freshID, devicePort: Self.devicePort,
                                  method: method, path: path, jsonBody: jsonBody, timeoutSec: timeoutSec)
    }

    private func checkHealthSync(timeoutSec: Int) -> Bool {
        guard let resp = sendDirect(method: "GET", path: "/health", timeoutSec: timeoutSec),
              resp.statusCode == 200 else { return false }
        return String(decoding: resp.body, as: UTF8.self).contains("\"ok\":true")
    }

    private func post(_ path: String, body: [String: Any], completion: (([String: Any]?) -> Void)? = nil) {
        guard state.isReady else {
            completion?(nil)
            return
        }
        let payload = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
        commandQueue.async { [weak self] in
            guard let self, !self.isStopped() else { completion?(nil); return }
            let resp = self.sendDirect(method: "POST", path: path, jsonBody: payload, timeoutSec: 4)
            let parsed = resp.flatMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
            if let completion {
                DispatchQueue.main.async { completion(parsed) }
            }
        }
    }

    private func get(_ path: String, completion: @escaping ([String: Any]?) -> Void) {
        guard state.isReady else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        commandQueue.async { [weak self] in
            guard let self, !self.isStopped() else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let resp = self.sendDirect(method: "GET", path: path, timeoutSec: 4)
            let parsed = resp.flatMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
            DispatchQueue.main.async { completion(parsed) }
        }
    }

    // MARK: - Control Actions

    func tap(nx: Double, ny: Double) {
        post("/tap", body: ["x": nx, "y": ny])
    }

    func doubleTap(nx: Double, ny: Double) {
        post("/doubletap", body: ["x": nx, "y": ny])
    }

    func longPress(nx: Double, ny: Double, duration: Double = 0.6) {
        post("/longpress", body: ["x": nx, "y": ny, "duration": duration])
    }

    func drag(nx1: Double, ny1: Double, nx2: Double, ny2: Double, duration: Double = 0.01, velocity: Double = 1800) {
        post("/drag", body: [
            "x1": nx1, "y1": ny1,
            "x2": nx2, "y2": ny2,
            "duration": duration,
            "velocity": velocity,
        ])
    }

    func enqueueScroll(anchor: CGPoint, deltaX: Double, deltaY: Double) {
        guard state.isReady else { return }
        pendingScrollAnchor = anchor
        pendingScrollDX += deltaX
        pendingScrollDY += deltaY
        scrollWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let dx = self.pendingScrollDX
            let dy = self.pendingScrollDY
            let a = self.pendingScrollAnchor
            self.pendingScrollDX = 0
            self.pendingScrollDY = 0

            let normDX = min(max(dx * 0.018, -0.55), 0.55)
            let normDY = min(max(dy * 0.018, -0.55), 0.55)
            guard abs(normDX) > 0.015 || abs(normDY) > 0.015 else { return }

            let x1 = min(max(Double(a.x), 0.15), 0.85)
            let y1 = min(max(Double(a.y), 0.18), 0.82)
            let x2 = min(max(x1 + normDX, 0.04), 0.96)
            let y2 = min(max(y1 + normDY, 0.04), 0.96)
            self.drag(nx1: x1, ny1: y1, nx2: x2, ny2: y2, duration: 0.01, velocity: 2200)
        }
        scrollWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.075, execute: item)
    }

    func typeText(_ text: String) {
        guard !text.isEmpty else { return }
        if text.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x20 }) {
            post("/type", body: ["text": text])
        } else {
            post("/clipboard/set", body: ["text": text, "paste": true])
        }
    }

    func sendKey(_ key: String) {
        post("/key", body: ["key": key])
    }

    func pressButton(_ name: String) {
        post("/button", body: ["name": name])
    }

    func rotate(_ orientation: String = "next") {
        post("/rotate", body: ["orientation": orientation])
    }

    func setClipboard(_ text: String, paste: Bool) {
        post("/clipboard/set", body: ["text": text, "paste": paste])
    }

    func getClipboard(completion: @escaping (String?) -> Void) {
        get("/clipboard") { json in
            completion(json?["text"] as? String)
        }
    }
}
