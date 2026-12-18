import AppKit
import SwiftUI

/// Hosts the modern SwiftUI `DevicesHubView` and manages live USB/Wi-Fi polling for Android & iOS.
final class LauncherWindowController: NSWindowController, NSWindowDelegate {
    var onMirror: ((PhoneDevice) -> Void)?
    var onStopMirror: ((String) -> Void)?
    var onMirrorAll: (([PhoneDevice]) -> Void)?
    var onTileMirrors: (() -> Void)?
    var onShowWalkthrough: (() -> Void)?
    var onPhoneAppeared: ((PhoneDevice) -> Void)?
    var onPrefsChanged: (() -> Void)?
    var onAudioPrefChanged: (() -> Void)?

    var isMirroringProvider: ((String) -> Bool)?
    var iosControlStateProvider: ((String) -> IOSControlClient.State?)?
    var activeMirrorCountProvider: (() -> Int)?

    private let model = DevicesHubModel()
    private var timer: Timer?
    private var refreshing = false
    private var pairing: PairingController?

    var devices: [PhoneDevice] { model.devices }

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Mdroid"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(red: 0.067, green: 0.072, blue: 0.088, alpha: 1)
        window.minSize = NSSize(width: 740, height: 480)
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        super.init(window: window)
        window.delegate = self

        wireModelCallbacks()
        let host = NSHostingController(rootView: DevicesHubView(model: model))
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(NSSize(width: 840, height: 560))
        loadSigningTeams()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func wireModelCallbacks() {
        model.onMirror = { [weak self] in self?.onMirror?($0) }
        model.onStopMirror = { [weak self] in self?.onStopMirror?($0) }
        model.onMirrorAll = { [weak self] in self?.onMirrorAll?($0) }
        model.onTileMirrors = { [weak self] in self?.onTileMirrors?() }
        model.onPairWifi = { [weak self] in self?.showPairing() }
        model.onRefresh = { [weak self] in
            IOSDevices.refreshDeviceCtlIfNeeded(force: true)
            self?.refresh()
        }
        model.onShowWalkthrough = { [weak self] in self?.onShowWalkthrough?() }
        model.onPrefsChanged = { [weak self] in self?.onPrefsChanged?() }
        model.onAudioPrefChanged = { [weak self] in self?.onAudioPrefChanged?() }
    }

    private func loadSigningTeams() {
        DispatchQueue.global(qos: .utility).async {
            let teams = IOSDevices.availableSigningTeams()
            let hasXC = IOSDevices.hasXcode
            DispatchQueue.main.async {
                self.model.signingTeams = teams
                self.model.hasXcode = hasXC
                if let saved = Prefs.iosTeamID, teams.contains(where: { $0.teamID == saved }) {
                    self.model.selectedTeamID = saved
                } else if let first = teams.first {
                    Prefs.iosTeamID = first.teamID
                    self.model.selectedTeamID = first.teamID
                }
            }
        }
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        reloadDisplay()
        refresh()
        startPolling()
    }

    func startPolling() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func reloadDisplay() {
        model.syncPrefsFromDisk()
        var active = Set<String>()
        var states: [String: IOSControlClient.State] = [:]
        for d in model.devices {
            if isMirroringProvider?(d.id) == true { active.insert(d.id) }
            if let st = iosControlStateProvider?(d.id) { states[d.id] = st }
        }
        model.mirroringIDs = active
        model.iosControlStates = states
    }

    func refresh(completion: (([PhoneDevice]) -> Void)? = nil) {
        guard !refreshing else { return }
        refreshing = true
        DispatchQueue.global(qos: .userInitiated).async {
            var allADB: [ADB.Device] = []
            if ADB.path != nil {
                allADB = ADB.devices()
                if !allADB.contains(where: \.isReady) {
                    Wireless.reconnectKnown(present: allADB)
                    allADB = ADB.devices()
                }
            }
            let uniqueAndroid = Wireless.uniquePhones(allADB).filter { $0.isReady || !$0.isWireless }
            let usbAndroid = USBPhones.connected()
            let iosList = IOSDevices.discover()

            var combined: [PhoneDevice] = []
            combined.append(contentsOf: iosList.map { .ios($0) })
            combined.append(contentsOf: uniqueAndroid.map { .android($0) })

            DispatchQueue.main.async {
                self.refreshing = false
                let oldReadyIDs = Set(self.model.devices.filter(\.isReadyToMirror).map(\.id))
                self.model.usbAndroidPhones = usbAndroid
                self.model.adbDevices = allADB
                self.model.hasADB = ADB.path != nil
                if combined != self.model.devices {
                    self.model.devices = combined
                }
                self.reloadDisplay()

                if completion == nil {
                    for d in combined where d.isReadyToMirror && !oldReadyIDs.contains(d.id) {
                        self.onPhoneAppeared?(d)
                    }
                }
                completion?(combined)
            }
        }
    }

    @objc func showPairing() {
        showWindow(nil)
        let p = PairingController()
        p.onCancel = { [weak self] in self?.dismissPairing() }
        p.onConnected = { [weak self] d in
            self?.dismissPairing()
            self?.refresh()
            self?.onMirror?(.android(d))
        }
        pairing = p
        let sheet = NSWindow(contentViewController: p)
        sheet.styleMask = [.titled]
        window?.beginSheet(sheet)
    }

    private func dismissPairing() {
        if let sheet = window?.attachedSheet { window?.endSheet(sheet) }
        pairing = nil
    }
}
