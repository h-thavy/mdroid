import Foundation
import Darwin

protocol MirrorSessionDelegate: AnyObject {
    func sessionDidConnect(_ session: MirrorSession, deviceName: String)
    func session(_ session: MirrorSession, videoSizeDidChange width: Int, height: Int)
    func session(_ session: MirrorSession, didReceiveClipboard text: String)
    func session(_ session: MirrorSession, didEndWithError message: String?)
    func session(_ session: MirrorSession, audioUnavailable reason: String)
}

extension MirrorSessionDelegate {
    func session(_ session: MirrorSession, audioUnavailable reason: String) {}
}

/// One mirroring connection to one device:
/// pushes scrcpy-server, starts it over `adb shell`, tunnels its sockets with
/// `adb forward`, then reads video on one socket and exchanges control messages on another.
final class MirrorSession {
    static let serverVersion = "5.0.1"
    private static let remotePath = "/data/local/tmp/mdroid-server.jar"

    struct Settings {
        var maxSize: Int
        var bitRate: Int
        var maxFps: Int
        var screenOff: Bool
        var audio: Bool
    }

    let serial: String
    let settings: Settings
    let renderer = VideoRenderer()
    weak var delegate: MirrorSessionDelegate?

    private let scid = UInt32.random(in: 1..<0x7FFF_FFFF)
    private var port: Int?
    private var server: Process?
    private var serverLog = Data()
    private var videoFD: Int32 = -1
    private var controlFD: Int32 = -1
    private var audioFD: Int32 = -1
    /// Socket being handshaked during startup, so stop() can interrupt it.
    private var pendingFD: Int32 = -1
    private var audioPlayer: AudioPlayer?
    private var _audioMuted = false
    private let lock = NSLock()

    var audioMuted: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _audioMuted }
        set {
            lock.lock()
            _audioMuted = newValue
            let p = audioPlayer
            lock.unlock()
            p?.setMuted(newValue)
        }
    }
    private var stopped = false
    private let writeQueue = DispatchQueue(label: "mdroid.control")

    init(serial: String, settings: Settings) {
        self.serial = serial
        self.settings = settings
        renderer.onNeedKeyFrame = { [weak self] in self?.send(Control.requestKeyFrame()) }
    }

    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    /// Sockets are only shut down in stop() (which unblocks every worker) and closed here,
    /// once no worker can still be using them, so a descriptor number is never reused
    /// by another session while an old thread still holds it.
    deinit {
        for fd in [videoFD, audioFD, controlFD] where fd >= 0 { close(fd) }
    }

    // MARK: Lifecycle

    func start() {
        Thread.detachNewThread { [self] in
            do {
                try connect()
                runVideoLoop()
            } catch {
                finish(error: (error as? LocalizedError)?.errorDescription ?? "\(error)")
            }
        }
    }

    /// Idempotent; cleans up whatever exists at the time it is called.
    func stop() {
        lock.lock()
        stopped = true
        let fds = [videoFD, audioFD, controlFD, pendingFD]
        let player = audioPlayer; audioPlayer = nil
        let srv = server; server = nil
        let fwd = port; port = nil
        lock.unlock()
        for fd in fds where fd >= 0 { Darwin.shutdown(fd, SHUT_RDWR) }
        player?.stop()
        srv?.terminate()
        if let fwd {
            let serial = serial
            DispatchQueue.global(qos: .utility).async {
                ADB.run(["forward", "--remove", "tcp:\(fwd)"], serial: serial)
            }
        }
    }

    private func finish(error: String?) {
        let wasStopped = isStopped
        stop()
        guard !wasStopped else { return } // closed by the user: no error to report
        DispatchQueue.main.async { self.delegate?.session(self, didEndWithError: error) }
    }

    private func checkStopped() throws {
        if isStopped { throw SessionError("Stopped") }
    }

    struct SessionError: LocalizedError {
        let errorDescription: String?
        init(_ m: String) { errorDescription = m }
    }

    private func connect() throws {
        guard let local = Bundle.main.url(forResource: "scrcpy-server", withExtension: nil)
                ?? Self.devServerURL() else {
            throw SessionError("scrcpy-server is missing from the app bundle.")
        }
        let push = ADB.run(["push", local.path, Self.remotePath], serial: serial)
        guard push.ok else { throw SessionError("Could not copy the server to the phone:\n\(push.text)") }

        let socketName = String(format: "scrcpy_%08x", scid)
        let fwd = ADB.run(["forward", "tcp:0", "localabstract:\(socketName)"], serial: serial)
        guard fwd.ok, let p = Int(fwd.text) else { throw SessionError("adb forward failed:\n\(fwd.text)") }
        lock.lock(); port = p; lock.unlock()
        try checkStopped()

        try launchServer()
        try checkStopped()

        // The adb forward accepts our TCP connection even before the server listens;
        // the server's dummy byte tells us the tunnel really reached it.
        var video: Int32 = -1
        for _ in 0..<100 {
            if isStopped { throw SessionError("Stopped") }
            lock.lock(); let srv = server; lock.unlock()
            if let srv, !srv.isRunning { break }
            if let fd = Self.connectLocal(port: p) {
                lock.lock(); pendingFD = fd; lock.unlock()
                Self.setReceiveTimeout(fd, seconds: 3) // bounded handshake
                var byte: UInt8 = 0
                let got = recv(fd, &byte, 1, 0) == 1
                Self.setReceiveTimeout(fd, seconds: 0)
                lock.lock(); pendingFD = -1; lock.unlock()
                if got { video = fd; break }
                close(fd)
            }
            usleep(100_000)
        }
        guard video >= 0 else { throw SessionError(serverFailureMessage("The server on the phone did not start.")) }
        var audio: Int32 = -1
        if settings.audio {
            guard let fd = Self.connectLocal(port: p) else {
                close(video)
                throw SessionError("Could not open the audio channel.")
            }
            audio = fd
        }
        guard let control = Self.connectLocal(port: p) else {
            close(video)
            if audio >= 0 { close(audio) }
            throw SessionError("Could not open the control channel.")
        }
        lock.lock(); videoFD = video; audioFD = audio; controlFD = control; port = nil; lock.unlock()
        // All sockets are connected; the tunnel is no longer needed, and removing it
        // now means nothing is left behind even if the app is killed.
        ADB.run(["forward", "--remove", "tcp:\(p)"], serial: serial)
        try checkStopped()

        guard let meta = readExact(video, 64) else { throw SessionError(serverFailureMessage("Connection lost.")) }
        let name = String(decoding: meta.prefix { $0 != 0 }, as: UTF8.self)

        guard let codec = readExact(video, 4) else { throw SessionError(serverFailureMessage("Connection lost.")) }
        let codecID = codec.readBE(UInt32.self, at: 0)
        if codecID == 0 || codecID == 1 {
            throw SessionError(serverFailureMessage("The phone could not start screen capture."))
        }
        guard codecID == 0x6832_3634 else { throw SessionError("Unexpected video codec 0x\(String(codecID, radix: 16))") }

        DispatchQueue.main.async { self.delegate?.sessionDidConnect(self, deviceName: name) }
        if settings.screenOff { send(Control.displayPower(on: false)) }

        Thread.detachNewThread { [weak self] in self?.runControlReader(control) }
        if audio >= 0 {
            Thread.detachNewThread { [weak self] in self?.runAudioLoop(audio) }
        }
    }

    /// When running with `swift run`, Resources/ is next to the package.
    private static func devServerURL() -> URL? {
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            let candidate = dir.appendingPathComponent("Resources/scrcpy-server")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            dir.deleteLastPathComponent()
        }
        return nil
    }

    private func launchServer() throws {
        let args = [
            "shell", "CLASSPATH=\(Self.remotePath)", "app_process", "/",
            "com.genymobile.scrcpy.Server", Self.serverVersion,
            String(format: "scid=%08x", scid),
            "log_level=info",
            "tunnel_forward=true",
            "audio=\(settings.audio)",
            "audio_codec=raw",
            "video_codec=h264",
            "max_size=\(settings.maxSize)",
            "video_bit_rate=\(settings.bitRate)",
            "max_fps=\(settings.maxFps)",
            "stay_awake=true",
            "clipboard_autosync=false",
        ]
        let p = try ADB.makeProcess(args, serial: serial)
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            guard let self, !chunk.isEmpty else { h.readabilityHandler = nil; return }
            self.lock.lock()
            self.serverLog.append(chunk)
            if self.serverLog.count > 8192 { self.serverLog = self.serverLog.suffix(8192) }
            self.lock.unlock()
        }
        try p.run()
        lock.lock(); server = p; lock.unlock()
    }

    private func serverFailureMessage(_ base: String) -> String {
        lock.lock(); let log = String(decoding: serverLog, as: UTF8.self); lock.unlock()
        let lines = log.split(separator: "\n").filter { $0.contains("ERROR") || $0.contains("Exception") || $0.contains("WARN") }
        guard !lines.isEmpty else { return base }
        return base + "\n\n" + lines.suffix(6).joined(separator: "\n")
    }

    // MARK: Video

    private func runVideoLoop() {
        let fd = videoFD
        while !isStopped {
            guard let header = readExact(fd, 12) else { break }
            let first = header.readBE(UInt64.self, at: 0)
            if first & (1 << 63) != 0 {
                // Session packet: a new capture session started (e.g. after rotation).
                let w = Int(header.readBE(UInt32.self, at: 4))
                let h = Int(header.readBE(UInt32.self, at: 8))
                DispatchQueue.main.async { self.delegate?.session(self, videoSizeDidChange: w, height: h) }
                continue
            }
            let isConfig = first & (1 << 62) != 0
            let isKey = first & (1 << 61) != 0
            let length = Int(header.readBE(UInt32.self, at: 8))
            guard length > 0, length < 64 << 20, let packet = readExact(fd, length) else { break }
            if isConfig {
                renderer.handleConfig(packet)
            } else {
                renderer.handleFrame(packet, keyFrame: isKey)
            }
        }
        finish(error: serverFailureMessage("The phone disconnected."))
    }

    // MARK: Audio

    /// Audio is best-effort: if the phone can't capture it (Android < 11, or the
    /// capture fails) mirroring carries on without sound.
    private func runAudioLoop(_ fd: Int32) {
        guard let codec = readExact(fd, 4)?.readBE(UInt32.self, at: 0) else { return }
        guard codec == 0x0072_6177 else { // "raw"; 0 = disabled by the phone, 1 = error
            let reason = codec == 0 ? "This phone can't share its audio (needs Android 11+)." : "The phone could not capture audio."
            DispatchQueue.main.async { self.delegate?.session(self, audioUnavailable: reason) }
            return
        }
        let player = AudioPlayer()
        guard player.start() else { return }
        lock.lock()
        if stopped { lock.unlock(); player.stop(); return }
        player.setMuted(_audioMuted)
        audioPlayer = player
        lock.unlock()
        while !isStopped {
            guard let header = readExact(fd, 12) else { break }
            let first = header.readBE(UInt64.self, at: 0)
            let length = Int(header.readBE(UInt32.self, at: 8))
            guard length >= 0, length < 1 << 20, let packet = readExact(fd, length) else { break }
            if first & (1 << 62) == 0 { player.enqueue(packet) } // skip config packets
            if Self.debug { audioStats(packet) }
        }
    }

    private var statBytes = 0, statPeak: Int16 = 0, statStart = Date()
    private func audioStats(_ packet: Data) {
        statBytes += packet.count
        packet.withUnsafeBytes { for v in $0.bindMemory(to: Int16.self) { statPeak = max(statPeak, v == .min ? .max : abs(v)) } }
        if Date().timeIntervalSince(statStart) >= 1 {
            print("audio: \(statBytes) B/s, peak \(statPeak)")
            statBytes = 0; statPeak = 0; statStart = Date()
        }
    }

    // MARK: Control

    static let debug = ProcessInfo.processInfo.environment["MDROID_DEBUG"] != nil

    func send(_ message: Data) {
        if Self.debug { print("control →", message.map { String(format: "%02x", $0) }.joined()) }
        writeQueue.async { [weak self] in
            guard let self else { return }
            self.lock.lock(); let fd = self.controlFD; let stopped = self.stopped; self.lock.unlock()
            guard fd >= 0, !stopped else { return }
            message.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.send(fd, raw.baseAddress! + offset, raw.count - offset, 0)
                    if n <= 0 { return }
                    offset += n
                }
            }
        }
    }

    /// Device → client messages. Only clipboard is used; others are parsed and skipped.
    private func runControlReader(_ fd: Int32) {
        while !isStopped {
            guard let type = readExact(fd, 1)?.first else { return }
            switch type {
            case 0: // clipboard
                guard let len = readExact(fd, 4)?.readBE(UInt32.self, at: 0),
                      let body = readExact(fd, Int(len)) else { return }
                let text = String(decoding: body, as: UTF8.self)
                DispatchQueue.main.async { self.delegate?.session(self, didReceiveClipboard: text) }
            case 1: // clipboard ack
                guard readExact(fd, 8) != nil else { return }
            case 2: // uhid output
                guard readExact(fd, 2) != nil,
                      let len = readExact(fd, 2)?.readBE(UInt16.self, at: 0),
                      readExact(fd, Int(len)) != nil else { return }
            default:
                return
            }
        }
    }

    // MARK: Sockets

    private func readExact(_ fd: Int32, _ count: Int) -> Data? {
        if count == 0 { return Data() }
        var data = Data(count: count)
        var got = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            while got < count {
                let n = recv(fd, raw.baseAddress! + got, count - got, 0)
                if n <= 0 { return false }
                got += n
            }
            return true
        }
        return ok ? data : nil
    }

    private static func setReceiveTimeout(_ fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private static func connectLocal(port: Int) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if r != 0 { close(fd); return nil }
        return fd
    }
}
