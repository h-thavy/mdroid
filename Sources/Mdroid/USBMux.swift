import Foundation
import Darwin

/// Pure-Swift client for macOS's built-in `/var/run/usbmuxd` daemon.
/// Lists USB-attached iOS devices and sends direct low-latency HTTP requests to
/// any iPhone port (e.g. 8100) without needing `iproxy`, Homebrew, or local loopback proxies.
/// Supports multiple iPhones simultaneously with independent cached DeviceIDs.
enum USBMux {
    struct Device: Equatable {
        let deviceID: Int
        let udid: String
        let connectionType: String
        var isUSB: Bool { connectionType == "USB" }
    }

    struct HTTPResponse {
        let statusCode: Int
        let body: Data
    }

    private static let socketPath = "/var/run/usbmuxd"
    private static let protocolPlist: UInt32 = 1
    private static let messagePlist: UInt32 = 8

    // MARK: - Low-level usbmuxd plist framing

    private static func connectMuxSocket() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd); return nil
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: bytes.count + 1) { dst in
                for i in 0..<bytes.count { dst[i] = CChar(bitPattern: bytes[i]) }
                dst[bytes.count] = 0
            }
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, len)
            }
        }
        guard rc == 0 else { close(fd); return nil }
        return fd
    }

    private static func sendPlist(_ dict: [String: Any], fd: Int32, tag: UInt32) -> Bool {
        guard let body = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) else {
            return false
        }
        var header = Data(capacity: 16 + body.count)
        var l = UInt32(16 + body.count).littleEndian
        var v = protocolPlist.littleEndian
        var m = messagePlist.littleEndian
        var t = tag.littleEndian
        header.append(Data(bytes: &l, count: 4))
        header.append(Data(bytes: &v, count: 4))
        header.append(Data(bytes: &m, count: 4))
        header.append(Data(bytes: &t, count: 4))
        header.append(body)
        return writeAll(fd, header)
    }

    private static func readPlist(fd: Int32, timeoutSec: Int = 3) -> [String: Any]? {
        setTimeout(fd, seconds: timeoutSec)
        guard let header = readExact(fd, 16) else { return nil }
        let totalLen = header.withUnsafeBytes { $0.load(fromByteOffset: 0, as: UInt32.self).littleEndian }
        guard totalLen >= 16, totalLen < 4 << 20 else { return nil }
        let bodyLen = Int(totalLen - 16)
        guard let body = readExact(fd, bodyLen) else { return nil }
        setTimeout(fd, seconds: 0)
        return (try? PropertyListSerialization.propertyList(from: body, options: [], format: nil)) as? [String: Any]
    }

    private static func setTimeout(_ fd: Int32, seconds: Int) {
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(fd, raw.baseAddress! + sent, raw.count - sent, 0)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    private static func readExact(_ fd: Int32, _ count: Int) -> Data? {
        if count == 0 { return Data() }
        var data = Data(count: count)
        var got = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            while got < count {
                let n = Darwin.recv(fd, raw.baseAddress! + got, count - got, 0)
                if n <= 0 { return false }
                got += n
            }
            return true
        }
        return ok ? data : nil
    }

    // MARK: - Device Discovery

    static func listDevices() -> [Device] {
        guard let fd = connectMuxSocket() else { return [] }
        defer { close(fd) }
        let req: [String: Any] = [
            "MessageType": "ListDevices",
            "ClientVersionString": "Mdroid-2.0",
            "ProgName": "Mdroid",
        ]
        guard sendPlist(req, fd: fd, tag: 1),
              let resp = readPlist(fd: fd),
              let list = resp["DeviceList"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { entry in
            guard let id = entry["DeviceID"] as? Int,
                  let props = entry["Properties"] as? [String: Any],
                  let udid = props["SerialNumber"] as? String else { return nil }
            let conn = (props["ConnectionType"] as? String) ?? "USB"
            return Device(deviceID: id, udid: udid, connectionType: conn)
        }
    }

    static func listUSBDevices() -> [Device] {
        listDevices().filter(\.isUSB)
    }

    static func resolveDeviceID(udid: String) -> Int? {
        let devices = listDevices()
        return (devices.first(where: { $0.udid == udid && $0.isUSB })
                ?? devices.first(where: { $0.udid == udid }))?.deviceID
    }

    static func connectToDeviceID(_ deviceID: Int, devicePort: UInt16) -> Int32? {
        guard let fd = connectMuxSocket() else { return nil }
        let req: [String: Any] = [
            "MessageType": "Connect",
            "ClientVersionString": "Mdroid-2.0",
            "ProgName": "Mdroid",
            "DeviceID": deviceID,
            "PortNumber": Int(devicePort.bigEndian),
        ]
        guard sendPlist(req, fd: fd, tag: 2),
              let resp = readPlist(fd: fd, timeoutSec: 2),
              let num = resp["Number"] as? Int, num == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    // MARK: - Direct Zero-Proxy HTTP over USBMux

    /// Sends one HTTP/1.1 request directly through `/var/run/usbmuxd` to `devicePort` on the iPhone
    /// and reads the complete response. Zero local TCP listener, zero extra threads, ~1ms overhead.
    static func httpRequest(deviceID: Int, devicePort: UInt16, method: String, path: String,
                            jsonBody: Data? = nil, timeoutSec: Int = 4) -> HTTPResponse? {
        guard let fd = connectToDeviceID(deviceID, devicePort: devicePort) else { return nil }
        defer { close(fd) }
        setTimeout(fd, seconds: timeoutSec)

        let cleanPath = path.hasPrefix("/") ? path : "/\(path)"
        var header = "\(method) \(cleanPath) HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n"
        if let jsonBody {
            header += "Content-Type: application/json\r\nContent-Length: \(jsonBody.count)\r\n"
        }
        header += "\r\n"

        var reqData = Data(header.utf8)
        if let jsonBody { reqData.append(jsonBody) }
        guard writeAll(fd, reqData) else { return nil }

        // Read until EOF (Connection: close) or full Content-Length
        var raw = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let sep = Data("\r\n\r\n".utf8)
        var expectedTotal: Int?

        while true {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            raw.append(buf, count: n)

            if expectedTotal == nil, let range = raw.range(of: sep) {
                let hdrStr = String(decoding: raw[..<range.lowerBound], as: UTF8.self)
                for line in hdrStr.components(separatedBy: "\r\n") where line.lowercased().hasPrefix("content-length:") {
                    if let cl = Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)) {
                        expectedTotal = range.upperBound + cl
                    }
                }
            }
            if let exp = expectedTotal, raw.count >= exp { break }
        }

        guard let range = raw.range(of: sep) else { return nil }
        let hdrStr = String(decoding: raw[..<range.lowerBound], as: UTF8.self)
        let statusLine = hdrStr.components(separatedBy: "\r\n").first ?? ""
        let parts = statusLine.split(separator: " ")
        guard parts.count >= 2, let code = Int(parts[1]) else { return nil }
        let body = Data(raw[range.upperBound...])
        return HTTPResponse(statusCode: code, body: body)
    }
}
