import AppKit
import AVFoundation

/// Shows the phone's screen and turns mouse, trackpad and keyboard input into
/// touch, scroll and key events on the phone.
final class MirrorView: NSView, NSTextInputClient {
    var session: MirrorSession? {
        didSet {
            displayLayer?.removeFromSuperlayer()
            if let layer = session?.renderer.layer {
                self.layer?.addSublayer(layer)
                displayLayer = layer
                needsLayout = true
            }
        }
    }
    /// Size of the video stream in device pixels (also the coordinate space for touches).
    var videoSize: CGSize = .zero
    private weak var displayLayer: AVSampleBufferDisplayLayer?
    private var touching = false

    /// Files dropped on the mirror (APKs get installed, other files copied to Downloads).
    var onDropFiles: (([URL]) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        registerForDraggedTypes([.fileURL])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer?.frame = bounds
        CATransaction.commit()
    }

    // MARK: Coordinate mapping

    /// The rect the video occupies inside the view (aspect fit).
    private var videoRect: CGRect {
        guard videoSize.width > 0, videoSize.height > 0 else { return .zero }
        return AVMakeRect(aspectRatio: videoSize, insideRect: bounds)
    }

    private func devicePoint(_ event: NSEvent, clamp: Bool) -> (Int32, Int32)? {
        let rect = videoRect
        guard rect.width > 0 else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        if !clamp && !rect.contains(p) { return nil }
        let nx = min(max((p.x - rect.minX) / rect.width, 0), 1)
        let ny = min(max((p.y - rect.minY) / rect.height, 0), 1)
        let x = Int32((nx * videoSize.width).rounded(.down).clamped(0, videoSize.width - 1))
        let y = Int32((ny * videoSize.height).rounded(.down).clamped(0, videoSize.height - 1))
        return (x, y)
    }

    private func sendTouch(_ action: UInt8, _ event: NSEvent) {
        guard let session, let (x, y) = devicePoint(event, clamp: action != Control.actionDown) else { return }
        session.send(Control.touch(action: action, x: x, y: y,
                                   width: UInt16(videoSize.width), height: UInt16(videoSize.height)))
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard devicePoint(event, clamp: false) != nil else { return }
        touching = true
        // If the phone went to sleep (common over Wi-Fi, where it can't be kept awake by
        // charging), a click wakes it instead of hitting a black screen.
        session?.send(Control.press(Keycode.wakeUp))
        sendTouch(Control.actionDown, event)
    }

    override func mouseDragged(with event: NSEvent) {
        if touching { sendTouch(Control.actionMove, event) }
    }

    override func mouseUp(with event: NSEvent) {
        if touching { sendTouch(Control.actionUp, event) }
        touching = false
    }

    /// Right click = Back (or wakes the screen if it is off).
    override func rightMouseDown(with event: NSEvent) { session?.send(Control.back()) }

    /// Middle click = Home.
    override func otherMouseDown(with event: NSEvent) { session?.send(Control.press(Keycode.home)) }

    override func scrollWheel(with event: NSEvent) {
        guard let session, let (x, y) = devicePoint(event, clamp: true) else { return }
        var dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas {
            // Trackpad / Magic Mouse report points; ~12 points per wheel notch feels natural.
            dx /= 12
            dy /= 12
        }
        let h = Float(-dx), v = Float(dy)
        guard h != 0 || v != 0 else { return }
        session.send(Control.scroll(x: x, y: y, width: UInt16(videoSize.width), height: UInt16(videoSize.height),
                                    h: h, v: v))
    }

    // MARK: Keyboard

    private static let specialKeys: [UInt16: Int32] = [
        36: Keycode.enter, 76: Keycode.enter, 51: Keycode.del, 117: Keycode.forwardDel,
        48: Keycode.tab, 53: Keycode.back,
        123: Keycode.dpadLeft, 124: Keycode.dpadRight, 125: Keycode.dpadDown, 126: Keycode.dpadUp,
        115: Keycode.moveHome, 119: Keycode.moveEnd, 116: Keycode.pageUp, 121: Keycode.pageDown,
    ]

    private func meta(_ flags: NSEvent.ModifierFlags) -> Int32 {
        var m: Int32 = 0
        if flags.contains(.shift) { m |= Keycode.metaShift }
        if flags.contains(.option) { m |= Keycode.metaAlt }
        if flags.contains(.control) { m |= Keycode.metaCtrl }
        return m
    }

    override func keyDown(with event: NSEvent) {
        guard let session else { return }
        if let code = Self.specialKeys[event.keyCode] {
            session.send(Control.key(Control.actionDown, code, repeatCount: event.isARepeat ? 1 : 0,
                                     meta: meta(event.modifierFlags)))
            return
        }
        // Ctrl+letter (select all, copy, cut, paste, undo inside Android text fields)
        if event.modifierFlags.contains(.control),
           let c = event.charactersIgnoringModifiers?.lowercased().unicodeScalars.first,
           c.value >= 97, c.value <= 122 {
            session.send(Control.press(Keycode.a + Int32(c.value - 97), meta: meta(event.modifierFlags)))
            return
        }
        // Everything else goes through the input method, so dead keys and IMEs work.
        interpretKeyEvents([event])
    }

    override func keyUp(with event: NSEvent) {
        if let code = Self.specialKeys[event.keyCode] {
            session?.send(Control.key(Control.actionUp, code, meta: meta(event.modifierFlags)))
        }
    }

    /// Android only injects characters its key map knows (ASCII). Anything else,
    /// e.g. accents, Khmer or emoji, is pasted through the phone's clipboard instead.
    func typeText(_ text: String) {
        guard let session, !text.isEmpty else { return }
        if text.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x20 }) {
            var rest = Substring(text)
            while !rest.isEmpty {
                let chunk = rest.prefix(Control.maxTextBytes)
                session.send(Control.text(String(chunk)))
                rest = rest.dropFirst(chunk.count)
            }
        } else {
            session.send(Control.setClipboard(text, paste: true))
        }
    }

    // MARK: NSTextInputClient (minimal: no inline composition, committed text only)

    private var marked = NSAttributedString()

    func insertText(_ string: Any, replacementRange: NSRange) {
        let s = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        marked = NSAttributedString()
        typeText(s)
    }

    override func doCommand(by selector: Selector) {} // special keys are handled in keyDown

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? NSAttributedString) ?? NSAttributedString(string: (string as? String) ?? "")
    }

    func unmarkText() { marked = NSAttributedString() }
    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func markedRange() -> NSRange { marked.length > 0 ? NSRange(location: 0, length: marked.length) : NSRange(location: NSNotFound, length: 0) }
    func hasMarkedText() -> Bool { marked.length > 0 }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        // Place IME candidate windows near the bottom of the mirrored screen.
        guard let window else { return .zero }
        let r = convert(NSRect(x: bounds.midX, y: bounds.maxY - 40, width: 1, height: 20), to: nil)
        return window.convertToScreen(r)
    }
}

private extension CGFloat {
    func clamped(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat { Swift.min(Swift.max(self, lo), hi) }
}
