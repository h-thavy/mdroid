import SwiftUI
import AppKit

final class DevicesHubModel: ObservableObject {
    enum Section: String, CaseIterable {
        case all = "All Devices"
        case ios = "iPhone & iPad"
        case android = "Android"
        case guide = "Setup Guide"
    }

    @Published var section: Section = .all
    @Published var devices: [PhoneDevice] = []
    @Published var mirroringIDs: Set<String> = []
    @Published var iosControlStates: [String: IOSControlClient.State] = [:]
    @Published var signingTeams: [IOSDevices.SigningTeam] = []
    @Published var hasXcode: Bool = true
    @Published var hasADB: Bool = ADB.path != nil
    @Published var usbAndroidPhones: [USBPhones.Phone] = []
    @Published var adbDevices: [ADB.Device] = []
    @Published var guideTab: PhoneDevice.Platform = .ios

    @Published var autoIOSControl: Bool = Prefs.autoIOSControl {
        didSet { if Prefs.autoIOSControl != autoIOSControl { Prefs.autoIOSControl = autoIOSControl; onPrefsChanged?() } }
    }
    @Published var alwaysOnTop: Bool = Prefs.alwaysOnTop {
        didSet { if Prefs.alwaysOnTop != alwaysOnTop { Prefs.alwaysOnTop = alwaysOnTop; onPrefsChanged?() } }
    }
    @Published var stickWindows: Bool = Prefs.stickWindows {
        didSet { if Prefs.stickWindows != stickWindows { Prefs.stickWindows = stickWindows; onPrefsChanged?() } }
    }
    @Published var audioEnabled: Bool = Prefs.audio {
        didSet { if Prefs.audio != audioEnabled { Prefs.audio = audioEnabled; onAudioPrefChanged?() } }
    }
    @Published var selectedTeamID: String = Prefs.iosTeamID ?? "" {
        didSet { if !selectedTeamID.isEmpty && Prefs.iosTeamID != selectedTeamID { Prefs.iosTeamID = selectedTeamID; onPrefsChanged?() } }
    }

    var onMirror: ((PhoneDevice) -> Void)?
    var onStopMirror: ((String) -> Void)?
    var onMirrorAll: (([PhoneDevice]) -> Void)?
    var onTileMirrors: (() -> Void)?
    var onPairWifi: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onShowWalkthrough: (() -> Void)?
    var onPrefsChanged: (() -> Void)?
    var onAudioPrefChanged: (() -> Void)?

    func syncPrefsFromDisk() {
        if autoIOSControl != Prefs.autoIOSControl { autoIOSControl = Prefs.autoIOSControl }
        if alwaysOnTop != Prefs.alwaysOnTop { alwaysOnTop = Prefs.alwaysOnTop }
        if stickWindows != Prefs.stickWindows { stickWindows = Prefs.stickWindows }
        if audioEnabled != Prefs.audio { audioEnabled = Prefs.audio }
        if let saved = Prefs.iosTeamID, saved != selectedTeamID { selectedTeamID = saved }
    }

    var readyDevices: [PhoneDevice] { devices.filter(\.isReadyToMirror) }
    var iosCount: Int { devices.filter { $0.platform == .ios }.count }
    var androidCount: Int { devices.filter { $0.platform == .android }.count }
}

/// Modern SwiftUI Devices Hub — translucent sidebar navigation + spacious dark workspace cards.
struct DevicesHubView: View {
    @ObservedObject var model: DevicesHubModel
    @Namespace private var navNS
    @State private var spinRefresh = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider().overlay(Theme.border)
            mainWorkspace
        }
        .frame(minWidth: 740, minHeight: 480)
        .background(Theme.canvasBG)
        .preferredColorScheme(.dark)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Brand header (below traffic lights)
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 30, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text("Mdroid")
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("2.0")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(Theme.iosBlue)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Theme.iosBlue.opacity(0.16))
                            .clipShape(Capsule())
                    }
                    Text("iOS & Android Studio")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.top, 36)
            .padding(.horizontal, 16)
            .padding(.bottom, 18)

            // Navigation items
            VStack(spacing: 3) {
                navItem(.all, icon: "square.grid.2x2.fill", count: model.devices.count, tint: Theme.textPrimary)
                navItem(.ios, icon: "iphone", count: model.iosCount, tint: Theme.iosBlue)
                navItem(.android, icon: "smartphone", count: model.androidCount, tint: Theme.androidGreen)

                Divider()
                    .overlay(Theme.border)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)

                navItem(.guide, icon: "checklist", count: nil, tint: Theme.amber)

                Button {
                    model.onShowWalkthrough?()
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(Theme.indigo)
                            .frame(width: 18)
                        Text("Walkthrough")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Text("⇧⌘?")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)

            Spacer()

            // Quick settings block at bottom of sidebar
            VStack(alignment: .leading, spacing: 8) {
                Text("QUICK SETTINGS")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.textTertiary)
                    .tracking(0.6)

                ModernToggleRow(title: "Auto iOS Control", subtitle: nil, isOn: $model.autoIOSControl)
                ModernToggleRow(title: "Stick Windows", subtitle: nil, isOn: $model.stickWindows)
                ModernToggleRow(title: "Float on Top", subtitle: nil, isOn: $model.alwaysOnTop)
                ModernToggleRow(title: "Play Phone Audio", subtitle: nil, isOn: $model.audioEnabled)

                if !model.signingTeams.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("iOS Signing Team")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                        ModernTeamPicker(teams: model.signingTeams, selectedTeamID: $model.selectedTeamID)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(14)
            .background(Color.white.opacity(0.025))
            .overlay(alignment: .top) { Divider().overlay(Theme.border) }
        }
        .frame(width: 224)
        .background(Theme.sidebarBG)
    }

    private func navItem(_ sec: DevicesHubModel.Section, icon: String, count: Int?, tint: Color) -> some View {
        let active = model.section == sec
        return Button {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                model.section = sec
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(active ? tint : Theme.textSecondary)
                    .frame(width: 18)
                Text(sec.rawValue)
                    .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
                Spacer()
                if let count {
                    Text("\(count)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(active ? Theme.textPrimary : Theme.textTertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(active ? 0.14 : 0.06))
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.10))
                        .matchedGeometryEffect(id: "navPill", in: navNS)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Main Workspace

    private var mainWorkspace: some View {
        VStack(spacing: 0) {
            workspaceHeader
            Divider().overlay(Theme.border)

            if model.section == .guide {
                setupGuideWorkspace
            } else {
                deviceListWorkspace
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var workspaceHeader: some View {
        let ready = model.readyDevices
        let unmirroredReady = ready.filter { !model.mirroringIDs.contains($0.id) }
        let activeCount = model.mirroringIDs.count

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.section.rawValue)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)

                HStack(spacing: 6) {
                    Circle()
                        .fill(activeCount > 0 ? Theme.androidGreen : (ready.isEmpty ? Theme.textTertiary : Theme.iosBlue))
                        .frame(width: 6.5, height: 6.5)
                    Text(headerSubtitle(readyCount: ready.count, activeCount: activeCount))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                }
            }

            Spacer()

            HStack(spacing: 7) {
                Button {
                    model.onPairWifi?()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "qrcode").font(.system(size: 11.5))
                        Text("Wi-Fi Pair")
                    }
                }
                .buttonStyle(ModernButtonStyle(variant: .secondary, compact: true))
                .help("Pair an Android 11+ phone over Wi-Fi via QR code")

                Button {
                    model.onTileMirrors?()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "rectangle.split.2x1").font(.system(size: 11.5))
                        Text("Tile")
                    }
                }
                .buttonStyle(ModernButtonStyle(variant: .secondary, compact: true))
                .disabled(activeCount < 2)
                .help("Arrange all open phone windows side-by-side (⌥⌘T)")

                Button {
                    withAnimation(.easeInOut(duration: 0.45)) { spinRefresh.toggle() }
                    model.onRefresh?()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .semibold))
                        .rotationEffect(.degrees(spinRefresh ? 360 : 0))
                }
                .buttonStyle(ModernButtonStyle(variant: .secondary, compact: true))
                .help("Refresh devices")

                Button {
                    model.onMirrorAll?(ready)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill").font(.system(size: 10))
                        Text(ready.count >= 2 ? "Mirror All (\(ready.count))" : "Mirror All")
                    }
                }
                .buttonStyle(ModernButtonStyle(variant: .primary, compact: true))
                .disabled(unmirroredReady.isEmpty)
                .help("Open all ready phones side-by-side (⇧⌘M)")
            }
        }
        .padding(.top, 26)
        .padding(.horizontal, 22)
        .padding(.bottom, 16)
    }

    private func headerSubtitle(readyCount: Int, activeCount: Int) -> String {
        if model.devices.isEmpty { return "Plug in iPhones or Android phones to get started" }
        let base = readyCount == 1 ? "1 device ready" : "\(readyCount) devices ready"
        return activeCount > 0 ? "\(base) · \(activeCount) mirroring live" : base
    }

    // MARK: - Device List

    private var filteredDevices: [PhoneDevice] {
        model.devices.filter { d in
            switch model.section {
            case .ios: return d.platform == .ios
            case .android: return d.platform == .android
            default: return true
            }
        }
    }

    private var deviceListWorkspace: some View {
        Group {
            if filteredDevices.isEmpty {
                emptyWorkspace
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filteredDevices, id: \.id) { device in
                            DeviceCardView(
                                device: device,
                                isMirroring: model.mirroringIDs.contains(device.id),
                                iosControlState: model.iosControlStates[device.id],
                                hasXcodeAndTeam: model.hasXcode && !model.signingTeams.isEmpty,
                                onMirror: { model.onMirror?(device) },
                                onStop: { model.onStopMirror?(device.id) }
                            )
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    private var emptyWorkspace: some View {
        VStack(spacing: 18) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Theme.iosBlue.opacity(0.10))
                    .frame(width: 72, height: 72)
                Image(systemName: model.section == .android ? "smartphone" : "iphone.and.arrow.forward")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(model.section == .android ? Theme.androidGreen : Theme.iosBlue)
            }
            VStack(spacing: 5) {
                Text(model.section == .ios ? "No iPhones connected"
                     : (model.section == .android ? "No Android phones connected" : "No devices connected yet"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text("Plug in one or multiple phones over USB — or pair Android over Wi-Fi — and they'll appear here automatically.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
            HStack(spacing: 10) {
                Button("Open Setup Guide") {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        model.section = .guide
                    }
                }
                .buttonStyle(ModernButtonStyle(variant: .secondary))

                Button {
                    model.onPairWifi?()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "qrcode")
                        Text("Pair Android via Wi-Fi")
                    }
                }
                .buttonStyle(ModernButtonStyle(variant: .primary))
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // MARK: - Setup Guide Workspace

    private var setupGuideWorkspace: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Modern pill segmented switcher
                HStack(spacing: 6) {
                    guideTabPill("iPhone & iPad", platform: .ios, icon: "iphone", color: Theme.iosBlue)
                    guideTabPill("Android", platform: .android, icon: "smartphone", color: Theme.androidGreen)
                    Spacer()
                }

                if model.guideTab == .ios {
                    VStack(alignment: .leading, spacing: 10) {
                        GuideStepCard(step: 1, color: Theme.iosBlue,
                                      title: "Connect via USB cable",
                                      bodyText: "Plug in one or more iPhones or iPads — side-by-side with each other or alongside Android devices.")
                        GuideStepCard(step: 2, color: Theme.iosBlue,
                                      title: "Unlock & tap “Trust This Computer”",
                                      bodyText: "60fps hardware screen mirroring, phone audio, and screenshots work immediately with nothing installed and no Apple ID pairing required.")
                        GuideStepCard(step: 3, color: Theme.indigo,
                                      title: "Optional: Enable Touch & Keyboard Control",
                                      bodyText: "Turn on Settings › Privacy & Security › Developer Mode once per device. Mdroid signs and launches its lightweight control helper with your Xcode signing team.")
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        let detectedBrand = model.usbAndroidPhones.first
                        GuideStepCard(step: 1, color: Theme.androidGreen,
                                      title: detectedBrand != nil ? "\(detectedBrand!.name) is plugged in" : "Connect via USB data cable",
                                      bodyText: "Use a USB cable that transfers data (some charging-only cables won't show up).")
                        GuideStepCard(step: 2, color: Theme.androidGreen,
                                      title: "Turn on USB Debugging",
                                      bodyText: (detectedBrand?.brand.steps ?? USBPhones.Brand.other.steps)
                                        .enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n"))
                        GuideStepCard(step: 3, color: Theme.androidGreen,
                                      title: "Tap “Allow” on your phone",
                                      bodyText: "Check “Always allow from this computer”. Unplug anytime afterwards to continue wirelessly over Wi-Fi.")
                    }
                }
            }
            .padding(22)
        }
    }

    private func guideTabPill(_ label: String, platform: PhoneDevice.Platform, icon: String, color: Color) -> some View {
        let active = model.guideTab == platform
        return Button {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                model.guideTab = platform
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 11.5, weight: .semibold))
                Text(label).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(active ? .white : Theme.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6.5)
            .background(active ? color.opacity(0.24) : Color.white.opacity(0.05))
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(active ? color.opacity(0.55) : Theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Device Card

private struct DeviceCardView: View {
    let device: PhoneDevice
    let isMirroring: Bool
    let iosControlState: IOSControlClient.State?
    let hasXcodeAndTeam: Bool
    let onMirror: () -> Void
    let onStop: () -> Void

    @State private var hovered = false

    private var accent: Color {
        device.platform == .ios ? Theme.iosBlue : Theme.androidGreen
    }

    var body: some View {
        HStack(spacing: 14) {
            // Platform Icon Squircle with soft glow
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(accent.opacity(isMirroring ? 0.22 : 0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(accent.opacity(isMirroring ? 0.50 : 0.25), lineWidth: 1)
                    )
                Image(systemName: device.platform == .ios ? "iphone" : "smartphone")
                    .font(.system(size: 21, weight: .medium))
                    .foregroundStyle(accent)
            }
            .frame(width: 48, height: 48)

            // Metadata Column
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(device.displayName)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)

                    if isMirroring {
                        StatusBadge(text: "Mirroring", color: Theme.androidGreen, pulsing: true)
                    } else if let warn = device.warningMessage {
                        StatusBadge(text: warn, color: Theme.amber)
                    } else {
                        StatusBadge(text: "Ready", color: Theme.textSecondary)
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: device.isWireless ? "wifi" : "cable.connector")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textTertiary)
                    Text(device.modelSubtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                }

                if case .ios(let iosDev) = device {
                    iosCapabilityRow(iosDev)
                }
            }

            Spacer(minLength: 8)

            // Right Action Buttons
            HStack(spacing: 7) {
                if isMirroring {
                    Button("Focus", action: onMirror)
                        .buttonStyle(ModernButtonStyle(variant: .secondary, compact: true))
                    Button("Stop", action: onStop)
                        .buttonStyle(ModernButtonStyle(variant: .danger, compact: true))
                } else {
                    Button {
                        onMirror()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill").font(.system(size: 9.5))
                            Text("Mirror")
                        }
                    }
                    .buttonStyle(ModernButtonStyle(variant: .primary, compact: true))
                    .disabled(!device.isReadyToMirror)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(hovered ? Theme.cardHoverBG : Theme.cardBG)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isMirroring ? Theme.androidGreen.opacity(0.45) : (hovered ? Theme.borderStrong : Theme.border),
                    lineWidth: 1
                )
        )
        .shadow(color: Color.black.opacity(hovered ? 0.25 : 0.12), radius: hovered ? 12 : 6, y: 4)
        .animation(.easeOut(duration: 0.16), value: hovered)
        .onHover { hovered = $0 }
    }

    @ViewBuilder
    private func iosCapabilityRow(_ iosDev: IOSDevices.Device) -> some View {
        let info: (String, Color, String) = {
            if let s = iosControlState {
                switch s {
                case .ready: return ("Touch & Keyboard Active", Theme.androidGreen, "hand.tap.fill")
                case .starting: return ("Starting Touch Control…", Theme.iosBlue, "hourglass")
                case .failed: return ("View-Only · Click hand icon to retry", Theme.amber, "exclamationmark.triangle.fill")
                case .idle: return ("60fps GPU Video & Audio · View-Only", Theme.textTertiary, "eye")
                }
            } else if !iosDev.developerModeEnabled {
                return ("60fps Video · Enable Developer Mode for Touch", Theme.amber, "lock.shield")
            } else if hasXcodeAndTeam {
                return ("60fps GPU Video & Audio · Touch Control Ready", Theme.textTertiary, "hand.tap")
            } else {
                return ("60fps GPU Video & Audio · View-Only", Theme.textTertiary, "eye")
            }
        }()

        HStack(spacing: 5) {
            Image(systemName: info.2).font(.system(size: 10))
            Text(info.0).font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(info.1)
        .padding(.top, 1)
    }
}

private struct GuideStepCard: View {
    let step: Int
    let color: Color
    let title: String
    let bodyText: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(step)")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(color)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(bodyText)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Theme.cardBG)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
    }
}
