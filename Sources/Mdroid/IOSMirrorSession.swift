import Foundation
import AVFoundation
import CoreImage
import CoreMedia
import AppKit
import os

protocol IOSMirrorSessionDelegate: AnyObject {
    func iosSessionDidStart(_ session: IOSMirrorSession)
    func iosSession(_ session: IOSMirrorSession, videoSizeDidChange size: CGSize)
    func iosSession(_ session: IOSMirrorSession, didEndWithError message: String?)
}

/// Captures live 60fps video + audio from a USB-connected iPhone/iPad via CoreMediaIO & AVFoundation.
/// Uses `AVCaptureVideoPreviewLayer` for zero-copy hardware GPU rendering (identical to QuickTime Player),
/// eliminating CPU pixel-format conversion and sample-buffer clock stalls.
final class IOSMirrorSession: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let captureUniqueID: String
    /// Direct zero-copy GPU preview layer — silky locked 60fps!
    let previewLayer: AVCaptureVideoPreviewLayer
    weak var delegate: IOSMirrorSessionDelegate?

    private let session = AVCaptureSession()
    private let videoQueue = DispatchQueue(label: "mdroid.ios.video", qos: .utility)
    private let sessionQueue = DispatchQueue(label: "mdroid.ios.session", qos: .userInitiated)
    private var audioOutput: AVCaptureAudioPreviewOutput?
    private var observers: [NSObjectProtocol] = []
    private var lastSize: CGSize = .zero
    private var stopped = false
    private let stateLock = NSLock()

    private var frameLock = os_unfair_lock()
    private var latestPixelBuffer: CVPixelBuffer?
    private var wantScreenshotFrame = false

    private var _audioMuted: Bool
    var audioMuted: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _audioMuted }
        set {
            stateLock.lock()
            _audioMuted = newValue
            let out = audioOutput
            stateLock.unlock()
            sessionQueue.async {
                out?.volume = newValue ? 0.0 : 1.0
            }
        }
    }

    init(captureUniqueID: String, audioEnabled: Bool) {
        self.captureUniqueID = captureUniqueID
        self._audioMuted = !audioEnabled
        self.previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init()
        previewLayer.videoGravity = .resizeAspect
        previewLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
    }

    deinit {
        stop()
    }

    func start() {
        IOSDevices.enableScreenCaptureDevices()
        sessionQueue.async { [weak self] in
            self?.configureAndStart()
        }
    }

    func stop() {
        stateLock.lock()
        if stopped { stateLock.unlock(); return }
        stopped = true
        let obs = observers
        observers.removeAll()
        stateLock.unlock()

        for o in obs { NotificationCenter.default.removeObserver(o) }
        sessionQueue.async { [session] in
            if session.isRunning { session.stopRunning() }
            for inp in session.inputs { session.removeInput(inp) }
            for out in session.outputs { session.removeOutput(out) }
        }
    }

    private func isStopped() -> Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return stopped
    }

    private func configureAndStart() {
        guard !isStopped() else { return }

        let auth = AVCaptureDevice.authorizationStatus(for: .video)
        if auth == .notDetermined {
            let sem = DispatchSemaphore(value: 0)
            var granted = false
            AVCaptureDevice.requestAccess(for: .video) { ok in
                granted = ok
                sem.signal()
            }
            sem.wait()
            if !granted {
                fail("Camera permission is needed to read iPhone USB video.\nAllow Mdroid in System Settings › Privacy & Security › Camera.")
                return
            }
        } else if auth == .denied || auth == .restricted {
            fail("Camera permission is denied.\nAllow Mdroid in System Settings › Privacy & Security › Camera.")
            return
        }

        guard let device = IOSDevices.captureDevice(forUniqueID: captureUniqueID) else {
            fail("iPhone screen capture stream is not ready. Unlock the phone and tap Trust.")
            return
        }

        session.beginConfiguration()
        if session.canSetSessionPreset(.high) {
            session.sessionPreset = .high
        }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                fail("Could not attach iPhone video input.")
                return
            }
            session.addInput(input)
        } catch {
            session.commitConfiguration()
            fail("Could not open iPhone stream: \(error.localizedDescription)")
            return
        }

        // Native uncompressed pass-through (videoSettings = nil → ZERO CPU pixel conversion!)
        // Used strictly to observe resolution/rotation changes and grab frames on Screenshot (⌘S).
        let videoOut = AVCaptureVideoDataOutput()
        videoOut.alwaysDiscardsLateVideoFrames = true
        videoOut.videoSettings = nil
        videoOut.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(videoOut) {
            session.addOutput(videoOut)
        }

        let audioOut = AVCaptureAudioPreviewOutput()
        audioOut.volume = audioMuted ? 0.0 : 1.0
        if session.canAddOutput(audioOut) {
            session.addOutput(audioOut)
            stateLock.lock()
            self.audioOutput = audioOut
            stateLock.unlock()
        }

        session.commitConfiguration()

        let discObs = NotificationCenter.default.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification,
            object: device,
            queue: nil
        ) { [weak self] _ in
            self?.fail("iPhone disconnected.")
        }
        let errObs = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            let err = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            self?.fail(err?.localizedDescription ?? "iPhone video stream interrupted.")
        }
        stateLock.lock()
        observers = [discObs, errObs]
        stateLock.unlock()

        guard !isStopped() else { return }
        session.startRunning()
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isStopped() else { return }
            self.delegate?.iosSessionDidStart(self)
        }
    }

    private func fail(_ message: String) {
        let wasStopped = isStopped()
        stop()
        guard !wasStopped else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.iosSession(self, didEndWithError: message)
        }
    }

    // MARK: - Resolution & On-Demand Screenshot Tracking

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !isStopped() else { return }

        if let desc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            let dims = CMVideoFormatDescriptionGetDimensions(desc)
            let size = CGSize(width: Int(dims.width), height: Int(dims.height))
            if size.width > 0, size.height > 0, size != lastSize {
                lastSize = size
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.isStopped() else { return }
                    self.delegate?.iosSession(self, videoSizeDidChange: size)
                }
            }
        }

        // Only retain the IOSurface pixel buffer briefly when a screenshot is requested (zero steady-state overhead!)
        os_unfair_lock_lock(&frameLock)
        let grab = wantScreenshotFrame
        if grab, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) {
            latestPixelBuffer = pb
            wantScreenshotFrame = false
        }
        os_unfair_lock_unlock(&frameLock)
    }

    // MARK: - Instant Screenshot

    func captureScreenshotPNG() -> Data? {
        os_unfair_lock_lock(&frameLock)
        latestPixelBuffer = nil
        wantScreenshotFrame = true
        os_unfair_lock_unlock(&frameLock)

        // Wait up to 400ms for the next frame (~16ms at 60fps)
        let deadline = Date().addingTimeInterval(0.4)
        var captured: CVPixelBuffer?
        while Date() < deadline {
            os_unfair_lock_lock(&frameLock)
            captured = latestPixelBuffer
            os_unfair_lock_unlock(&frameLock)
            if captured != nil { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        guard let pb = captured else { return nil }
        let ciImage = CIImage(cvPixelBuffer: pb)
        let ctx = CIContext(options: [.useSoftwareRenderer: false])
        guard let cgImage = ctx.createCGImage(ciImage, from: ciImage.extent) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .png, properties: [:])
    }
}
