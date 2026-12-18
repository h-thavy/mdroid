import AppKit
import AVFoundation

/// Shows an Android or iOS phone's live screen (`AVSampleBufferDisplayLayer`) and turns
/// mouse, trackpad, keyboard, and drag-and-drop input into device touch, scroll, key, and file actions.
final class MirrorView: NSView, NSTextInputClient {
    /// Android backend (scrcpy)
    var session: MirrorSession? {
        didSet {
            if let layer = session?.renderer.layer {
                attachVideoLayer(layer)
            } else if iosSession == nil {
                detachVideoLayer()
            }
        }
    }

    /// iOS video backend (CoreMediaIO 60fps zero-copy GPU preview)
    var iosSession: IOSMirrorSession? {
        didSet {
            if let layer = iosSession?.previewLayer {
                attachVideoLayer(layer)
            } else if session == nil {
                detachVideoLayer()
            }
        }
    }

    /// iOS touch/keyboard control backend (XCUITest over USBMux)
    var iosControl: IOSControlClient?

    /// Size of the video stream in device pixels (also the coordinate space for touches).
    var videoSize: CGSize = .zero

    /// Files dropped on the mirror (APKs/IPAs get installed, other files copied on Android).
    var onDropFiles: (([URL]) -> Void)?

    /// Called if the user clicks/types on an iOS mirror while touch control isn't active yet.
    var onIOSViewOnlyInteraction: (() -> Void)?

    private weak var videoLayer: CALayer?
    private var touching = false
    private var iosDownPoint: CGPoint?
    private var iosDownViewPoint: CGPoint?
    private var iosDownTime: TimeInterval = 0
    private var iosDragged = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    private func attachVideoLayer(_ layer: CALayer) {
        if videoLayer === layer { return }
        videoLayer?.removeFromSuperlayer()
        self.layer?.insertSublayer(layer, at: 0)
        videoLayer = layer
        needsLayout = true
    }

    private func detachVideoLayer() {
        videoLayer?.removeFromSuperlayer()
        videoLayer = nil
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

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer?.frame = bounds
        CATransaction.commit()
    }

    // MARK: Coordinate mapping

    /// The rect the video occupies inside the view (aspect fit).
    private var videoRect: CGRect {
        guard videoSize.width > 0, videoSize.height > 0 else { return .zero }
        return AVMakeRect(aspectRatio: videoSize, insideRect: bounds)
    }

    /// Normalized [0, 1] point inside the active video frame.
    private func normalizedPoint(_ event: NSEvent, clamp: Bool) -> CGPoint? {
        let rect = videoRect
        guard rect.width > 0, rect.height > 0 else { return nil }
        let p = convert(event.locationInWindow, from: nil)
        if !clamp && !rect.contains(p) { return nil }
        let nx = min(max((p.x - rect.minX) / rect.width, 0), 1)
        let ny = min(max((p.y - rect.minY) / rect.height, 0), 1)
        return CGPoint(x: nx, y: ny)
    }

    private func devicePoint(_ event: NSEvent, clamp: Bool) -> (Int32, Int32)? {
        guard let norm = normalizedPoint(event, clamp: clamp) else { return nil }
        let x = Int32((norm.x * videoSize.width).rounded(.down).clamped(0, videoSize.width - 1))
        let y = Int32((norm.y * videoSize.height).rounded(.down).clamped(0, videoSize.height - 1))
        return (x, y)
    }

    private func sendAndroidTouch(_ action: UInt8, _ event: NSEvent) {
        guard let session, let (x, y) = devicePoint(event, clamp: action != Control.actionDown) else { return }
        session.send(Control.touch(action: action, x: x, y: y,
                                   width: UInt16(videoSize.width), height: UInt16(videoSize.height)))
    }

    /// Subtle animated tap ring so iOS clicks give immediate tactile visual feedback during demos.
    private func showTouchRipple(at viewPoint: CGPoint) {
        guard let host = layer else { return }
        let ring = CAShapeLayer()
        let size: CGFloat = 26
        ring.frame = CGRect(x: viewPoint.x - size / 2, y: viewPoint.y - size / 2, width: size, height: size)
        ring.path = CGPath(ellipseIn: CGRect(origin: .zero, size: CGSize(width: size, height: size)), transform: nil)
        ring.fillColor = NSColor.white.withAlphaComponent(0.22).cgColor
        ring.strokeColor = NSColor.white.withAlphaComponent(0.75).cgColor
        ring.lineWidth = 1.5
        host.addSublayer(ring)

        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.55
        scale.toValue = 1.35
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.28
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        ring.add(group, forKey: "ripple")
        CATransaction.commit()
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if session != nil {
            guard devicePoint(event, clamp: false) != nil else { return }
            touching = true
            session?.send(Control.press(Keycode.wakeUp))
            sendAndroidTouch(Control.actionDown, event)
            return
        }

        if iosSession != nil {
            guard let norm = normalizedPoint(event, clamp: false) else { return }
            guard let ctrl = iosControl, ctrl.state.isReady else {
                onIOSViewOnlyInteraction?()
                return
            }
            iosDownPoint = norm
            iosDownViewPoint = convert(event.locationInWindow, from: nil)
            iosDownTime = event.timestamp
            iosDragged = false
            touching = true
            if let vp = iosDownViewPoint { showTouchRipple(at: vp) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if session != nil {
            if touching { sendAndroidTouch(Control.actionMove, event) }
            return
        }

        if iosSession != nil, touching, let startVP = iosDownViewPoint {
            let cur = convert(event.locationInWindow, from: nil)
            let dist = hypot(cur.x - startVP.x, cur.y - startVP.y)
            if dist >= 8 { iosDragged = true }
        }
    }

    override func mouseUp(with event: NSEvent) {
        if session != nil {
            if touching { sendAndroidTouch(Control.actionUp, event) }
            touching = false
            return
        }

        if iosSession != nil, touching {
            touching = false
            defer { iosDownPoint = nil; iosDownViewPoint = nil; iosDragged = false }
            guard let ctrl = iosControl, ctrl.state.isReady,
                  let start = iosDownPoint,
                  let end = normalizedPoint(event, clamp: true) else { return }

            let elapsed = max(0.01, event.timestamp - iosDownTime)
            if iosDragged {
                // Estimate gesture speed so quick flicks feel snappy and slow drags track accurately
                let normDist = hypot(Double(end.x - start.x), Double(end.y - start.y))
                let velocity = min(max((normDist * 900) / elapsed, 500), 3200)
                ctrl.drag(nx1: Double(start.x), ny1: Double(start.y),
                          nx2: Double(end.x), ny2: Double(end.y),
                          duration: 0.01, velocity: velocity)
            } else if elapsed >= 0.45 {
                ctrl.longPress(nx: Double(start.x), ny: Double(start.y), duration: min(elapsed, 1.5))
            } else if event.clickCount == 2 {
                ctrl.doubleTap(nx: Double(start.x), ny: Double(start.y))
            } else {
                ctrl.tap(nx: Double(start.x), ny: Double(start.y))
            }
        }
    }

    /// Right click = Back (Android back button / iOS edge swipe-back).
    override func rightMouseDown(with event: NSEvent) {
        if let session {
            session.send(Control.back())
        } else if let ctrl = iosControl, ctrl.state.isReady {
            ctrl.pressButton("back")
        } else if iosSession != nil {
            onIOSViewOnlyInteraction?()
        }
    }

    /// Middle click = Home.
    override func otherMouseDown(with event: NSEvent) {
        if let session {
            session.send(Control.press(Keycode.home))
        } else if let ctrl = iosControl, ctrl.state.isReady {
            ctrl.pressButton("home")
        } else if iosSession != nil {
            onIOSViewOnlyInteraction?()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if let session {
            guard let (x, y) = devicePoint(event, clamp: true) else { return }
            var dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            if event.hasPreciseScrollingDeltas {
                dx /= 12
                dy /= 12
            }
            let h = Float(-dx), v = Float(dy)
            guard h != 0 || v != 0 else { return }
            session.send(Control.scroll(x: x, y: y, width: UInt16(videoSize.width), height: UInt16(videoSize.height),
                                        h: h, v: v))
            return
        }

        if iosSession != nil {
            guard let ctrl = iosControl, ctrl.state.isReady,
                  let anchor = normalizedPoint(event, clamp: true) else { return }
            // Ignore macOS trackpad momentum phase to avoid duplicate post-gesture swipes
            if event.momentumPhase != [] { return }
            var dx = Double(event.scrollingDeltaX), dy = Double(event.scrollingDeltaY)
            if event.hasPreciseScrollingDeltas {
                dx /= 10
                dy /= 10
            } else {
                dx *= 3
                dy *= 3
            }
            guard abs(dx) > 0.05 || abs(dy) > 0.05 else { return }
            ctrl.enqueueScroll(anchor: anchor, deltaX: dx, deltaY: dy)
        }
    }

    // MARK: Keyboard

    private static let specialKeys: [UInt16: Int32] = [
        36: Keycode.enter, 76: Keycode.enter, 51: Keycode.del, 117: Keycode.forwardDel,
        48: Keycode.tab, 53: Keycode.back,
        123: Keycode.dpadLeft, 124: Keycode.dpadRight, 125: Keycode.dpadDown, 126: Keycode.dpadUp,
        115: Keycode.moveHome, 119: Keycode.moveEnd, 116: Keycode.pageUp, 121: Keycode.pageDown,
    ]

    private static let iosSpecialKeys: [UInt16: String] = [
        36: "enter", 76: "enter", 51: "backspace", 117: "backspace",
        48: "tab", 53: "escape",
        123: "left", 124: "right", 125: "down", 126: "up",
    ]

    private func meta(_ flags: NSEvent.ModifierFlags) -> Int32 {
        var m: Int32 = 0
        if flags.contains(.shift) { m |= Keycode.metaShift }
        if flags.contains(.option) { m |= Keycode.metaAlt }
        if flags.contains(.control) { m |= Keycode.metaCtrl }
        return m
    }

    override func keyDown(with event: NSEvent) {
        if let session {
            if let code = Self.specialKeys[event.keyCode] {
                session.send(Control.key(Control.actionDown, code, repeatCount: event.isARepeat ? 1 : 0,
                                         meta: meta(event.modifierFlags)))
                return
            }
            if event.modifierFlags.contains(.control),
               let c = event.charactersIgnoringModifiers?.lowercased().unicodeScalars.first,
               c.value >= 97, c.value <= 122 {
                session.send(Control.press(Keycode.a + Int32(c.value - 97), meta: meta(event.modifierFlags)))
                return
            }
            interpretKeyEvents([event])
            return
        }

        if iosSession != nil {
            guard let ctrl = iosControl, ctrl.state.isReady else {
                onIOSViewOnlyInteraction?()
                return
            }
            if let k = Self.iosSpecialKeys[event.keyCode] {
                if k == "escape" {
                    ctrl.pressButton("back")
                } else {
                    ctrl.sendKey(k)
                }
                return
            }
            interpretKeyEvents([event])
        }
    }

    override func keyUp(with event: NSEvent) {
        if let session, let code = Self.specialKeys[event.keyCode] {
            session.send(Control.key(Control.actionUp, code, meta: meta(event.modifierFlags)))
        }
    }

    func typeText(_ text: String) {
        guard !text.isEmpty else { return }
        if let session {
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
            return
        }
        if let ctrl = iosControl, ctrl.state.isReady {
            ctrl.typeText(text)
        }
    }

    // MARK: NSTextInputClient

    private var marked = NSAttributedString()

    func insertText(_ string: Any, replacementRange: NSRange) {
        let s = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        marked = NSAttributedString()
        typeText(s)
    }

    override func doCommand(by selector: Selector) {}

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
        guard let window else { return .zero }
        let r = convert(NSRect(x: bounds.midX, y: bounds.maxY - 40, width: 1, height: 20), to: nil)
        return window.convertToScreen(r)
    }
}

private extension CGFloat {
    func clamped(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat { Swift.min(Swift.max(self, lo), hi) }
}
