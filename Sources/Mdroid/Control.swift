import Foundation

/// Encoders for scrcpy-server v5.0.1 control messages (client → device).
/// Wire format: big-endian, see server/.../control/ControlMessageReader.java.
enum Control {
    // Message types
    private static let injectKeycode: UInt8 = 0
    private static let injectText: UInt8 = 1
    private static let injectTouch: UInt8 = 2
    private static let injectScroll: UInt8 = 3
    private static let backOrScreenOn: UInt8 = 4
    private static let expandNotifications: UInt8 = 5
    private static let collapsePanels: UInt8 = 7
    private static let getClipboard: UInt8 = 8
    private static let setClipboard: UInt8 = 9
    private static let setDisplayPower: UInt8 = 10
    private static let rotateDevice: UInt8 = 11
    private static let resetVideo: UInt8 = 17

    // android.view.MotionEvent / KeyEvent actions
    static let actionDown: UInt8 = 0
    static let actionUp: UInt8 = 1
    static let actionMove: UInt8 = 2

    /// INJECT_TEXT payloads larger than this are rejected by the server.
    static let maxTextBytes = 300

    private static let genericFingerPointer: UInt64 = UInt64(bitPattern: -2)

    static func touch(action: UInt8, x: Int32, y: Int32, width: UInt16, height: UInt16) -> Data {
        var d = Data([injectTouch, action])
        d.be(genericFingerPointer)
        d.be(UInt32(bitPattern: x)); d.be(UInt32(bitPattern: y))
        d.be(width); d.be(height)
        d.be(action == actionUp ? UInt16(0) : UInt16(0xFFFF)) // pressure, u16 fixed point
        d.be(UInt32(0)) // action button
        d.be(UInt32(0)) // buttons
        return d
    }

    /// `h`/`v` are in "wheel notches", range [-16, 16].
    static func scroll(x: Int32, y: Int32, width: UInt16, height: UInt16, h: Float, v: Float) -> Data {
        func fixed(_ f: Float) -> UInt16 {
            let norm = max(-1, min(1, f / 16))
            let i = min(0x7FFF, Int32(norm * 32768))
            return UInt16(bitPattern: Int16(i))
        }
        var d = Data([injectScroll])
        d.be(UInt32(bitPattern: x)); d.be(UInt32(bitPattern: y))
        d.be(width); d.be(height)
        d.be(fixed(h)); d.be(fixed(v))
        d.be(UInt32(0))
        return d
    }

    static func key(_ action: UInt8, _ keycode: Int32, repeatCount: Int32 = 0, meta: Int32 = 0) -> Data {
        var d = Data([injectKeycode, action])
        d.be(UInt32(bitPattern: keycode))
        d.be(UInt32(bitPattern: repeatCount))
        d.be(UInt32(bitPattern: meta))
        return d
    }

    /// A full press: key down followed by key up.
    static func press(_ keycode: Int32, meta: Int32 = 0) -> Data {
        key(actionDown, keycode, meta: meta) + key(actionUp, keycode, meta: meta)
    }

    static func text(_ s: String) -> Data {
        let bytes = Data(s.utf8.prefix(maxTextBytes))
        var d = Data([injectText])
        d.be(UInt32(bytes.count))
        return d + bytes
    }

    static func back() -> Data { Data([backOrScreenOn, actionDown, backOrScreenOn, actionUp]) }

    static func setClipboard(_ s: String, paste: Bool) -> Data {
        let bytes = Data(s.utf8)
        var d = Data([setClipboard])
        d.be(UInt64(0)) // sequence (0 = no ack wanted)
        d.append(paste ? 1 : 0)
        d.be(UInt32(bytes.count))
        return d + bytes
    }

    /// Asks the device to press COPY and send its clipboard back.
    static func copyFromDevice() -> Data { Data([getClipboard, 1]) }
    static func displayPower(on: Bool) -> Data { Data([setDisplayPower, on ? 1 : 0]) }
    static func rotate() -> Data { Data([rotateDevice]) }
    static func notifications() -> Data { Data([expandNotifications]) }
    static func collapse() -> Data { Data([collapsePanels]) }
    static func requestKeyFrame() -> Data { Data([resetVideo]) }
}

/// Android KeyEvent keycodes used by the client.
enum Keycode {
    static let home: Int32 = 3
    static let back: Int32 = 4
    static let dpadUp: Int32 = 19, dpadDown: Int32 = 20, dpadLeft: Int32 = 21, dpadRight: Int32 = 22
    static let volumeUp: Int32 = 24, volumeDown: Int32 = 25
    static let power: Int32 = 26
    static let a: Int32 = 29 // KEYCODE_A..KEYCODE_Z are contiguous
    static let tab: Int32 = 61
    static let enter: Int32 = 66
    static let del: Int32 = 67
    static let pageUp: Int32 = 92, pageDown: Int32 = 93
    static let escape: Int32 = 111
    static let forwardDel: Int32 = 112
    static let moveHome: Int32 = 122, moveEnd: Int32 = 123
    static let appSwitch: Int32 = 187
    static let wakeUp: Int32 = 224 // wakes the screen; does nothing if it is already on

    // Meta state flags
    static let metaShift: Int32 = 0x41    // SHIFT_ON | SHIFT_LEFT_ON
    static let metaAlt: Int32 = 0x12      // ALT_ON | ALT_LEFT_ON
    static let metaCtrl: Int32 = 0x3000   // CTRL_ON | CTRL_LEFT_ON
}

extension Data {
    mutating func be<T: FixedWidthInteger>(_ v: T) {
        Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) }
    }

    func readBE<T: FixedWidthInteger>(_: T.Type, at offset: Int) -> T {
        var v: T = 0
        for i in 0..<MemoryLayout<T>.size {
            v = (v << 8) | T(self[startIndex + offset + i])
        }
        return v
    }
}
