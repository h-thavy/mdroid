import XCTest
import Network
import UIKit

/// Minimal, zero-dependency HTTP control server running inside XCUITest on iOS.
/// Listens on TCP port 8100 (tunneled over USB via usbmuxd) so Mdroid on macOS can
/// send taps, drags, scrolls, text, keys, hardware buttons, and clipboard sync to
/// multiple iPhones simultaneously — with no Apple ID match required.
final class ControlServerTests: XCTestCase {
    private static let port: UInt16 = 8100
    private var listener: NWListener?
    private let netQueue = DispatchQueue(label: "dev.mdroid.ioscontrol.net", qos: .userInteractive)
    private lazy var springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        super.setUp()
        continueAfterFailure = true
    }

    func testRunControlServer() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.port)!)
        self.listener = l

        l.stateUpdateHandler = { state in
            if case .ready = state {
                NSLog("[MdroidControl] READY on port %d", Self.port)
            }
        }
        l.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }
        l.start(queue: netQueue)

        // Keep the XCUITest runner alive until Mdroid stops xcodebuild.
        let forever = expectation(description: "MdroidControlServer")
        wait(for: [forever], timeout: 60 * 60 * 24 * 7)
    }

    // MARK: - Minimal HTTP/1.1 Server

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: netQueue)
        receiveHTTP(conn, buffer: Data())
    }

    private func receiveHTTP(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            if let data, !data.isEmpty {
                var buf = buffer
                buf.append(data)
                if let (method, path, body, keepAlive) = Self.parseHTTP(buf) {
                    self.dispatchRequest(method: method, path: path, body: body) { status, json in
                        self.sendResponse(conn, status: status, json: json, keepAlive: keepAlive) {
                            if keepAlive && !isComplete && error == nil {
                                self.receiveHTTP(conn, buffer: Data())
                            } else {
                                conn.cancel()
                            }
                        }
                    }
                    return
                }
                if !isComplete && error == nil {
                    self.receiveHTTP(conn, buffer: buf)
                    return
                }
            }
            conn.cancel()
        }
    }

    private static func parseHTTP(_ data: Data) -> (String, String, Data, Bool)? {
        let sep = Data("\r\n\r\n".utf8)
        guard let headerEnd = data.range(of: sep) else { return nil }
        let headerData = data[..<headerEnd.lowerBound]
        guard let headerStr = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerStr.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let method = String(parts[0])
        let path = String(parts[1])

        var contentLength = 0
        var keepAlive = true
        for line in lines.dropFirst() {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                contentLength = Int(line.dropFirst(15).trimmingCharacters(in: .whitespaces)) ?? 0
            } else if lower.hasPrefix("connection:") {
                keepAlive = !lower.contains("close")
            }
        }
        let bodyStart = headerEnd.upperBound
        guard data.count - bodyStart >= contentLength else { return nil }
        let body = Data(data[bodyStart..<(bodyStart + contentLength)])
        return (method, path, body, keepAlive)
    }

    private func sendResponse(_ conn: NWConnection, status: Int, json: [String: Any],
                              keepAlive: Bool, completion: @escaping () -> Void) {
        let body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data("{}".utf8)
        let reason = status == 200 ? "OK" : (status == 400 ? "Bad Request" : "Error")
        let header = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        conn.send(content: payload, completion: .contentProcessed { _ in completion() })
    }

    // MARK: - Action Dispatch

    private func dispatchRequest(method: String, path: String, body: Data,
                                 completion: @escaping (Int, [String: Any]) -> Void) {
        // Fast-path health check directly on netQueue (<1ms, never blocks on SpringBoard/main thread!)
        if method == "GET" && path == "/health" {
            completion(200, ["ok": true])
            return
        }

        let json = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        DispatchQueue.main.async { [self] in
            switch (method, path) {
            case ("POST", "/tap"):
                guard let x = num(json["x"]), let y = num(json["y"]) else {
                    completion(400, ["ok": false, "error": "missing x/y"]); return
                }
                self.fastTap(nx: x, ny: y)
                completion(200, ["ok": true])

            case ("POST", "/doubletap"):
                guard let x = num(json["x"]), let y = num(json["y"]) else {
                    completion(400, ["ok": false, "error": "missing x/y"]); return
                }
                self.fastDoubleTap(nx: x, ny: y)
                completion(200, ["ok": true])

            case ("POST", "/longpress"):
                guard let x = num(json["x"]), let y = num(json["y"]) else {
                    completion(400, ["ok": false, "error": "missing x/y"]); return
                }
                let dur = num(json["duration"]) ?? 0.55
                self.fastLongPress(nx: x, ny: y, duration: dur)
                completion(200, ["ok": true])

            case ("POST", "/drag"):
                guard let x1 = num(json["x1"]), let y1 = num(json["y1"]),
                      let x2 = num(json["x2"]), let y2 = num(json["y2"]) else {
                    completion(400, ["ok": false, "error": "missing coords"]); return
                }
                let hold = num(json["duration"]) ?? 0.01
                let vel = num(json["velocity"]) ?? 1800
                let thenHold = num(json["thenHold"]) ?? 0.0
                self.fastDrag(nx1: x1, ny1: y1, nx2: x2, ny2: y2, hold: hold, velocity: vel, thenHold: thenHold)
                completion(200, ["ok": true])

            case ("POST", "/type"):
                guard let text = json["text"] as? String, !text.isEmpty else {
                    completion(400, ["ok": false, "error": "missing text"]); return
                }
                let ok = self.sendTextToSystem(text)
                completion(200, ["ok": ok])

            case ("POST", "/key"):
                guard let key = json["key"] as? String else {
                    completion(400, ["ok": false, "error": "missing key"]); return
                }
                let ok = self.sendSpecialKey(key)
                completion(200, ["ok": ok])

            case ("POST", "/button"):
                guard let name = json["name"] as? String else {
                    completion(400, ["ok": false, "error": "missing name"]); return
                }
                self.pressButton(name)
                completion(200, ["ok": true])

            case ("POST", "/rotate"):
                let target = (json["orientation"] as? String) ?? "next"
                self.rotate(target)
                completion(200, ["ok": true, "orientation": Self.orientationName(XCUIDevice.shared.orientation)])

            case ("POST", "/clipboard/set"):
                let text = (json["text"] as? String) ?? ""
                UIPasteboard.general.string = text
                if (json["paste"] as? Bool) == true {
                    _ = self.sendTextToSystem(text)
                }
                completion(200, ["ok": true])

            case ("GET", "/clipboard"):
                completion(200, ["ok": true, "text": UIPasteboard.general.string ?? ""])

            default:
                completion(404, ["ok": false, "error": "not found"])
            }
        }
    }

    // MARK: - Helpers

    private func num(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }

    private func coord(_ nx: Double, _ ny: Double) -> XCUICoordinate {
        let cx = min(max(nx, 0.001), 0.999)
        let cy = min(max(ny, 0.001), 0.999)
        return springboard.coordinate(withNormalizedOffset: CGVector(dx: cx, dy: cy))
    }

    // MARK: - Low-Latency Direct Touch Synthesis (Zero Quiescence Wait)

    private func screenPoint(_ nx: Double, _ ny: Double) -> CGPoint {
        let bounds = UIScreen.main.bounds
        let cx = min(max(nx, 0.001), 0.999)
        let cy = min(max(ny, 0.001), 0.999)
        return CGPoint(x: bounds.width * cx, y: bounds.height * cy)
    }

    private func fastTap(nx: Double, ny: Double) {
        let p = screenPoint(nx, ny)
        if synthesizeTouch(points: [(p, 0.0), (p, 0.035)]) { return }
        coord(nx, ny).tap()
    }

    private func fastDoubleTap(nx: Double, ny: Double) {
        let p = screenPoint(nx, ny)
        if synthesizeTouch(points: [(p, 0.0), (p, 0.03)]) {
            Thread.sleep(forTimeInterval: 0.06)
            _ = synthesizeTouch(points: [(p, 0.0), (p, 0.03)])
            return
        }
        coord(nx, ny).doubleTap()
    }

    private func fastLongPress(nx: Double, ny: Double, duration: Double) {
        let p = screenPoint(nx, ny)
        if synthesizeTouch(points: [(p, 0.0), (p, max(0.35, duration))]) { return }
        coord(nx, ny).press(forDuration: duration)
    }

    private func fastDrag(nx1: Double, ny1: Double, nx2: Double, ny2: Double,
                          hold: Double, velocity: Double, thenHold: Double) {
        let p1 = screenPoint(nx1, ny1)
        let p2 = screenPoint(nx2, ny2)
        let dist = Double(hypot(p2.x - p1.x, p2.y - p1.y))
        let moveDur = min(max(dist / max(velocity, 300), 0.09), 0.45)
        let tStart = max(0.0, hold)
        let tEnd = tStart + moveDur
        let tLift = tEnd + max(0.0, thenHold)
        if synthesizeTouch(points: [(p1, 0.0), (p1, tStart), (p2, tEnd), (p2, tLift)]) { return }
        coord(nx1, ny1).press(
            forDuration: hold,
            thenDragTo: coord(nx2, ny2),
            withVelocity: XCUIGestureVelocity(velocity),
            thenHoldForDuration: thenHold
        )
    }

    /// Synthesizes a direct touch path via `XCSynthesizedEventRecord` + `XCPointerEventPath`
    /// through `XCTRunnerDaemonSession`, completely skipping XCTest's slow app-quiescence wait.
    private func synthesizeTouch(points: [(CGPoint, Double)]) -> Bool {
        guard points.count >= 2,
              let recordClass = NSClassFromString("XCSynthesizedEventRecord") as? NSObject.Type,
              let pathClass = NSClassFromString("XCPointerEventPath") as? NSObject.Type,
              let sessionClass = NSClassFromString("XCTRunnerDaemonSession") as? NSObject.Type else {
            return false
        }

        let sharedSel = NSSelectorFromString("sharedSession")
        let proxySel = NSSelectorFromString("daemonProxy")
        let synthSel = NSSelectorFromString("_XCT_synthesizeEvent:completion:")
        guard sessionClass.responds(to: sharedSel),
              let session = sessionClass.perform(sharedSel)?.takeUnretainedValue() as? NSObject,
              session.responds(to: proxySel),
              let proxy = session.perform(proxySel)?.takeUnretainedValue() as? NSObject,
              proxy.responds(to: synthSel) else {
            return false
        }

        // Create XCPointerEventPath(forTouchAtPoint:offset:)
        let pathAlloc = pathClass.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject
        let initTouchSel = NSSelectorFromString("initForTouchAtPoint:offset:")
        guard let pathAlloc, pathAlloc.responds(to: initTouchSel),
              let initMethod = class_getInstanceMethod(pathClass, initTouchSel) else { return false }
        typealias InitTouchIMP = @convention(c) (AnyObject, Selector, CGPoint, Double) -> AnyObject?
        let initTouch = unsafeBitCast(method_getImplementation(initMethod), to: InitTouchIMP.self)
        guard let pointerPath = initTouch(pathAlloc, initTouchSel, points[0].0, points[0].1) as? NSObject else {
            return false
        }

        // Move through intermediate points
        let moveSel = NSSelectorFromString("moveToPoint:atOffset:")
        let liftSel = NSSelectorFromString("liftUpAtOffset:")
        guard pointerPath.responds(to: moveSel), pointerPath.responds(to: liftSel),
              let moveMethod = class_getInstanceMethod(type(of: pointerPath), moveSel),
              let liftMethod = class_getInstanceMethod(type(of: pointerPath), liftSel) else { return false }
        typealias MoveIMP = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
        typealias LiftIMP = @convention(c) (AnyObject, Selector, Double) -> Void
        let moveTo = unsafeBitCast(method_getImplementation(moveMethod), to: MoveIMP.self)
        let liftUp = unsafeBitCast(method_getImplementation(liftMethod), to: LiftIMP.self)

        for i in 1..<points.count {
            let prev = points[i - 1].0
            let cur = points[i].0
            if hypot(cur.x - prev.x, cur.y - prev.y) > 0.5 {
                moveTo(pointerPath, moveSel, cur, points[i].1)
            }
        }
        liftUp(pointerPath, liftSel, points.last!.1)

        // Create XCSynthesizedEventRecord(withName:interfaceOrientation:)
        let recAlloc = recordClass.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject
        let initRecSel = NSSelectorFromString("initWithName:interfaceOrientation:")
        let addPathSel = NSSelectorFromString("addPointerEventPath:")
        guard let recAlloc, recAlloc.responds(to: initRecSel),
              let recMethod = class_getInstanceMethod(recordClass, initRecSel) else { return false }
        typealias InitRecIMP = @convention(c) (AnyObject, Selector, NSString, Int) -> AnyObject?
        let initRec = unsafeBitCast(method_getImplementation(recMethod), to: InitRecIMP.self)
        let orientation: Int
        switch XCUIDevice.shared.orientation {
        case .landscapeLeft: orientation = 3
        case .landscapeRight: orientation = 4
        case .portraitUpsideDown: orientation = 2
        default: orientation = 1
        }
        guard let record = initRec(recAlloc, initRecSel, "mdroid" as NSString, orientation) as? NSObject,
              record.responds(to: addPathSel) else { return false }
        record.perform(addPathSel, with: pointerPath)

        // Dispatch via daemonProxy._XCT_synthesizeEvent:completion:
        guard let synthMethod = class_getInstanceMethod(type(of: proxy), synthSel) else { return false }
        typealias SynthIMP = @convention(c) (AnyObject, Selector, AnyObject, @escaping (NSError?) -> Void) -> Void
        let synth = unsafeBitCast(method_getImplementation(synthMethod), to: SynthIMP.self)

        var done = false
        var ok = true
        synth(proxy, synthSel, record) { err in
            if err != nil { ok = false }
            done = true
        }
        let deadline = Date().addingTimeInterval(2.5)
        while !done && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005))
        }
        return done && ok
    }

    private func pressButton(_ name: String) {
        switch name {
        case "home":
            XCUIDevice.shared.press(.home)
        case "volumeUp":
            XCUIDevice.shared.press(.volumeUp)
        case "volumeDown":
            XCUIDevice.shared.press(.volumeDown)
        case "back":
            // Standard iOS edge swipe-back gesture (direct low-latency synthesis)
            fastDrag(nx1: 0.015, ny1: 0.5, nx2: 0.78, ny2: 0.5, hold: 0.0, velocity: 2400, thenHold: 0)
        case "appSwitcher":
            // Standard Face ID swipe-up-and-hold gesture
            fastDrag(nx1: 0.5, ny1: 0.99, nx2: 0.5, ny2: 0.65, hold: 0.0, velocity: 1400, thenHold: 0.30)
        case "notifications":
            fastDrag(nx1: 0.35, ny1: 0.015, nx2: 0.35, ny2: 0.68, hold: 0.0, velocity: 2200, thenHold: 0)
        case "controlCenter":
            fastDrag(nx1: 0.88, ny1: 0.015, nx2: 0.88, ny2: 0.52, hold: 0.0, velocity: 2200, thenHold: 0)
        case "lock":
            // Best-effort lock via XCUIDevice private selector; falls back to home if unavailable
            let sel = NSSelectorFromString("pressLockButton")
            if XCUIDevice.shared.responds(to: sel) {
                XCUIDevice.shared.perform(sel)
            } else {
                XCUIDevice.shared.press(.home)
            }
        default:
            break
        }
    }

    private func rotate(_ target: String) {
        let next: UIDeviceOrientation
        switch target {
        case "portrait": next = .portrait
        case "landscapeLeft": next = .landscapeLeft
        case "landscapeRight": next = .landscapeRight
        case "portraitUpsideDown": next = .portraitUpsideDown
        default:
            switch XCUIDevice.shared.orientation {
            case .portrait: next = .landscapeLeft
            case .landscapeLeft: next = .landscapeRight
            default: next = .portrait
            }
        }
        XCUIDevice.shared.orientation = next
    }

    private static func orientationName(_ o: UIDeviceOrientation) -> String {
        switch o {
        case .landscapeLeft: return "landscapeLeft"
        case .landscapeRight: return "landscapeRight"
        case .portraitUpsideDown: return "portraitUpsideDown"
        default: return "portrait"
        }
    }

    /// Injects text into whichever iOS app currently has keyboard focus.
    /// Uses XCTest's daemon string-synthesis API when available (works across ANY
    /// foreground app without needing its bundle ID), falling back to SpringBoard.
    private func sendTextToSystem(_ text: String) -> Bool {
        if sendStringViaDaemon(text, frequency: 60) {
            return true
        }
        // Fallback: if SpringBoard is focused (Spotlight, passcode, etc.)
        springboard.typeText(text)
        return true
    }

    private func sendSpecialKey(_ key: String) -> Bool {
        let mapped: String
        switch key {
        case "enter": mapped = XCUIKeyboardKey.return.rawValue
        case "backspace": mapped = XCUIKeyboardKey.delete.rawValue
        case "tab": mapped = XCUIKeyboardKey.tab.rawValue
        case "escape": mapped = XCUIKeyboardKey.escape.rawValue
        case "up": mapped = XCUIKeyboardKey.upArrow.rawValue
        case "down": mapped = XCUIKeyboardKey.downArrow.rawValue
        case "left": mapped = XCUIKeyboardKey.leftArrow.rawValue
        case "right": mapped = XCUIKeyboardKey.rightArrow.rawValue
        default: return false
        }
        return sendTextToSystem(mapped)
    }

    /// Calls `XCTRunnerDaemonSession.sharedSession().daemonProxy._XCT_sendString:maximumFrequency:completion:`
    /// via the Obj-C runtime so typing works inside ANY active foreground app (Safari, WhatsApp, demo apps, etc.).
    private func sendStringViaDaemon(_ text: String, frequency: UInt) -> Bool {
        guard let sessionClass = NSClassFromString("XCTRunnerDaemonSession") as? NSObject.Type else { return false }
        let sharedSel = NSSelectorFromString("sharedSession")
        guard sessionClass.responds(to: sharedSel),
              let session = sessionClass.perform(sharedSel)?.takeUnretainedValue() as? NSObject else { return false }
        let proxySel = NSSelectorFromString("daemonProxy")
        guard session.responds(to: proxySel),
              let proxy = session.perform(proxySel)?.takeUnretainedValue() as? NSObject else { return false }

        let sendSel = NSSelectorFromString("_XCT_sendString:maximumFrequency:completion:")
        guard proxy.responds(to: sendSel) else { return false }

        typealias SendIMP = @convention(c) (AnyObject, Selector, NSString, UInt, @escaping (NSError?) -> Void) -> Void
        guard let method = class_getInstanceMethod(type(of: proxy), sendSel) else { return false }
        let imp = unsafeBitCast(method_getImplementation(method), to: SendIMP.self)

        var done = false
        var succeeded = true
        imp(proxy, sendSel, text as NSString, frequency) { err in
            if err != nil { succeeded = false }
            done = true
        }
        let limit = Date().addingTimeInterval(3.0)
        while !done && Date() < limit {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return done && succeeded
    }
}
