import AppKit
import SwiftUI

/// Hosts the modern SwiftUI `OnboardingView` in a sleek dark-glass macOS window.
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    var onFinish: ((_ mirrorAllNow: Bool) -> Void)?
    var currentDevicesProvider: (() -> [PhoneDevice])?

    private let model = OnboardingModel()

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 640),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Welcome to Mdroid"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(red: 0.067, green: 0.072, blue: 0.088, alpha: 1)
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        super.init(window: window)
        window.delegate = self

        let root = OnboardingView(model: model) { [weak self] mirrorAllNow in
            Prefs.hasCompletedOnboarding = true
            self?.close()
            self?.onFinish?(mirrorAllNow)
        }
        let host = NSHostingController(rootView: root)
        // Critical on macOS: prevents SwiftUI transitions from shrinking/clipping the root NSView frame.
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: 720, height: 640))
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    func present(startingAt page: Int = 0) {
        model.step = page
        model.refreshEnvironment(devices: currentDevicesProvider?() ?? [])
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        Prefs.hasCompletedOnboarding = true
    }
}
