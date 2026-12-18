import SwiftUI
import AppKit
import AVFoundation

final class OnboardingModel: ObservableObject {
    @Published var step: Int = 0
    @Published var devices: [PhoneDevice] = []
    @Published var signingTeams: [IOSDevices.SigningTeam] = []
    @Published var cameraStatus: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @Published var hasXcode: Bool = false
    @Published var adbPath: String? = ADB.path

    func refreshEnvironment(devices: [PhoneDevice]) {
        self.devices = devices
        self.cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
        self.adbPath = ADB.path
        DispatchQueue.global(qos: .userInitiated).async {
            let teams = IOSDevices.availableSigningTeams()
            let xcode = IOSDevices.hasXcode
            DispatchQueue.main.async {
                self.signingTeams = teams
                self.hasXcode = xcode
                if Prefs.iosTeamID == nil, let first = teams.first {
                    Prefs.iosTeamID = first.teamID
                }
            }
        }
    }

    func requestCamera() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .denied || status == .restricted {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { _ in
            DispatchQueue.main.async {
                self.cameraStatus = AVCaptureDevice.authorizationStatus(for: .video)
            }
        }
    }
}

/// Modern, fluid SwiftUI onboarding & user guide walkthrough with interactive animated stages.
struct OnboardingView: View {
    @ObservedObject var model: OnboardingModel
    var onFinish: (_ mirrorAllNow: Bool) -> Void

    @Namespace private var dotNS
    @State private var slideOffset: CGFloat = 0
    @State private var contentOpacity: Double = 1
    private let totalSteps = 5

    var body: some View {
        VStack(spacing: 0) {
            // Main animated stage + content (stable container bounds — never shifts window/hosting size)
            ZStack(alignment: .top) {
                Group {
                    switch model.step {
                    case 0: welcomeStep
                    case 1: iosStep
                    case 2: androidStep
                    case 3: controlsStep
                    default: readyStep
                    }
                }
                .id(model.step)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .offset(x: slideOffset)
                .opacity(contentOpacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 32)
            .padding(.horizontal, 28)
            .padding(.bottom, 14)
            .clipped()

            Divider().overlay(Theme.border)

            // Footer navigation bar
            HStack(spacing: 10) {
                // Clickable spring-morphing progress dots
                HStack(spacing: 6) {
                    ForEach(0..<totalSteps, id: \.self) { idx in
                        Button {
                            go(to: idx)
                        } label: {
                            ZStack {
                                if model.step == idx {
                                    Capsule()
                                        .fill(Theme.accentGradient)
                                        .frame(width: 24, height: 7)
                                        .matchedGeometryEffect(id: "activeDot", in: dotNS)
                                } else {
                                    Capsule()
                                        .fill(Color.white.opacity(0.20))
                                        .frame(width: 7, height: 7)
                                }
                            }
                            .frame(height: 16)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Text("\(model.step + 1) / \(totalSteps)")
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.leading, 4)

                Spacer()

                if model.step < totalSteps - 1 {
                    Button("Skip") {
                        onFinish(false)
                    }
                    .buttonStyle(ModernButtonStyle(variant: .subtle))
                }

                if model.step > 0 {
                    Button("Back") {
                        go(to: model.step - 1)
                    }
                    .buttonStyle(ModernButtonStyle(variant: .secondary))
                }

                if model.step == totalSteps - 1 {
                    let readyCount = model.devices.filter(\.isReadyToMirror).count
                    if readyCount > 0 {
                        Button("Open Hub") {
                            onFinish(false)
                        }
                        .buttonStyle(ModernButtonStyle(variant: .secondary))

                        Button {
                            onFinish(true)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "play.fill").font(.system(size: 10.5))
                                Text(readyCount >= 2 ? "Mirror All (\(readyCount))" : "Start Mirroring")
                            }
                        }
                        .buttonStyle(ModernButtonStyle(variant: .primary))
                        .keyboardShortcut(.defaultAction)
                    } else {
                        Button("Open Devices Hub") {
                            onFinish(false)
                        }
                        .buttonStyle(ModernButtonStyle(variant: .primary))
                        .keyboardShortcut(.defaultAction)
                    }
                } else {
                    Button {
                        go(to: model.step + 1)
                    } label: {
                        HStack(spacing: 5) {
                            Text("Continue")
                            Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .buttonStyle(ModernButtonStyle(variant: .primary))
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .background(Theme.sidebarBG)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvasBG)
        .preferredColorScheme(.dark)
    }

    private func go(to index: Int) {
        guard index >= 0, index < totalSteps, index != model.step else { return }
        let forward = index > model.step
        slideOffset = forward ? 28 : -28
        contentOpacity = 0
        withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
            model.step = index
        }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            slideOffset = 0
            contentOpacity = 1
        }
    }

    // MARK: - Step 1: Welcome

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            DualPhoneInteractiveStage()

            VStack(alignment: .leading, spacing: 5) {
                Text("Every phone on your Mac. Side by side.")
                    .font(.system(size: 23, weight: .bold))
                    .foregroundStyle(Theme.textPrimary)
                Text("Live 60fps mirroring, phone audio, and direct mouse & keyboard control for iPhone and Android — in one fast native app.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                FeatureTile(
                    icon: "rectangle.split.2x1.fill",
                    color: Theme.iosBlue,
                    title: "Multi-Device",
                    detail: "Mirror 2+ iPhones or Androids simultaneously, auto-tiled side-by-side."
                )
                FeatureTile(
                    icon: "bolt.fill",
                    color: Theme.indigo,
                    title: "60fps & Audio",
                    detail: "Hardware GPU video & low-latency sound over USB or Android Wi-Fi."
                )
                FeatureTile(
                    icon: "hand.tap.fill",
                    color: Theme.androidGreen,
                    title: "Full Control",
                    detail: "Click, drag, scroll, type, sync clipboard, and drop .apk / .ipa builds."
                )
            }
        }
    }

    // MARK: - Step 2: iOS

    private var iosStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            DualIPhoneStage()

            stepHeading(
                badge: "iOS · iPhone & iPad",
                badgeColor: Theme.iosBlue,
                title: "Mirror & Control iPhone and iPad",
                subtitle: "Works over USB with any iPhone or iPad — no Apple ID pairing required for screen & audio mirroring."
            )

            VStack(spacing: 8) {
                NumberedStepCard(
                    number: 1, color: Theme.iosBlue,
                    title: "Plug in via USB and tap “Trust”",
                    detail: "60fps video, sound, and instant screenshots start right away with nothing installed on the device."
                )
                NumberedStepCard(
                    number: 2, color: Theme.indigo,
                    title: "Optional: Developer Mode for Touch & Keyboard",
                    detail: "Enable Settings › Privacy & Security › Developer Mode once per device. Without it, mirroring runs in View-Only mode."
                )
            }

            // Live system checks
            VStack(spacing: 7) {
                let camOK = model.cameraStatus == .authorized
                ReadinessRow(
                    ok: camOK,
                    text: camOK ? "macOS Video Capture Permission granted" : "macOS Video Capture Permission needed for USB iOS video",
                    actionLabel: camOK ? nil : (model.cameraStatus == .denied ? "Open Settings" : "Grant Access"),
                    action: { model.requestCamera() }
                )
                let teamOK = model.hasXcode && !model.signingTeams.isEmpty
                let teamDesc: String = {
                    if !model.hasXcode { return "Xcode not found — mirroring works; install Xcode to enable Touch Control" }
                    if let t = model.signingTeams.first { return "Xcode & Signing Ready · \(t.displayName)" }
                    return "Xcode installed — sign in once at Xcode › Settings › Accounts for Touch Control"
                }()
                ReadinessRow(ok: teamOK, text: teamDesc, actionLabel: nil, action: nil)
            }
            .padding(12)
            .background(Theme.cardBG)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
        }
    }

    // MARK: - Step 3: Android

    private var androidStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            AndroidWirelessStage()

            stepHeading(
                badge: "Android · USB & Wi-Fi",
                badgeColor: Theme.androidGreen,
                title: "Mirror & Control Android",
                subtitle: "Nothing is permanently installed — stream screen, sound, touch, and keyboard over USB or automatic Wi-Fi."
            )

            VStack(spacing: 8) {
                NumberedStepCard(
                    number: 1, color: Theme.androidGreen,
                    title: "Enable USB Debugging once",
                    detail: "Turn on Developer options › USB debugging. Mdroid includes tailored setup steps for Pixel, Samsung, Xiaomi, Oppo, and more."
                )
                NumberedStepCard(
                    number: 2, color: Theme.androidGreen,
                    title: "Automatic Wi-Fi Handoff & QR Pairing",
                    detail: "Unplug the cable anytime to keep mirroring on the same Wi-Fi — or pair completely cable-free with Android 11+ QR codes."
                )
            }

            ReadinessRow(
                ok: model.adbPath != nil,
                text: model.adbPath != nil ? "adb ready · \(model.adbPath!)" : "adb not found — install with: brew install --cask android-platform-tools",
                actionLabel: nil, action: nil
            )
            .padding(12)
            .background(Theme.cardBG)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
        }
    }

    // MARK: - Step 4: Interactive Controls Playground

    private var controlsStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            stepHeading(
                badge: "Interactive Playground",
                badgeColor: Theme.indigo,
                title: "Try the Controls & Demo Shortcuts",
                subtitle: "Click, drag, scroll, or right-click the mini phone below — both Android and iOS use the exact same controls."
            )

            HStack(alignment: .top, spacing: 14) {
                GesturePlaygroundStage()
                    .frame(width: 245, height: 340)

                VStack(spacing: 10) {
                    ShortcutGroupCard(title: "Mouse & Keyboard", rows: [
                        ("Click / Drag", "Tap / Swipe"),
                        ("Hold Click", "Long Press"),
                        ("Two-Finger Scroll", "Smooth Scroll"),
                        ("Right-Click · ⌘B", "Back"),
                        ("Middle · ⇧⌘H", "Home"),
                        ("⌘C / ⌘V", "Sync Clipboard"),
                        ("Drop .apk / .ipa", "Install Build"),
                    ])
                    ShortcutGroupCard(title: "Multi-Phone Demo", rows: [
                        ("⇧⌘M", "Mirror All Ready"),
                        ("⌥⌘T", "Tile Side-by-Side"),
                        ("⌥⌘P", "Float on Top"),
                        ("⌥⌘M", "Mute Window Audio"),
                        ("⇧⌘T", "Toggle iOS Control"),
                        ("⌘S", "Screenshot to Desktop"),
                    ])
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Step 5: Ready

    private var readyStep: some View {
        let readyCount = model.devices.filter(\.isReadyToMirror).count
        return VStack(alignment: .leading, spacing: 16) {
            LiveRadarStage(readyCount: readyCount)

            stepHeading(
                badge: "All Set",
                badgeColor: Theme.androidGreen,
                title: "Ready to Mirror",
                subtitle: "Connect one or multiple phones anytime — Mdroid discovers them automatically in the Devices Hub."
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(model.devices.isEmpty ? "Connected Devices" : "Detected Right Now (\(model.devices.count))")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    if readyCount >= 2 {
                        StatusBadge(text: "Multi-Phone Ready", color: Theme.androidGreen, pulsing: true)
                    }
                }

                if model.devices.isEmpty {
                    Text("No phones connected yet. Plug in an iPhone or Android via USB — or pair Android over Wi-Fi — and it will appear right away.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.vertical, 6)
                } else {
                    ForEach(model.devices.prefix(4), id: \.id) { d in
                        HStack(spacing: 10) {
                            Image(systemName: d.platform == .ios ? "iphone" : "smartphone")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(d.platform == .ios ? Theme.iosBlue : Theme.androidGreen)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(d.displayName)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.textPrimary)
                                Text(d.modelSubtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                            Spacer()
                            StatusBadge(
                                text: d.isReadyToMirror ? "Ready" : (d.warningMessage ?? "Waiting"),
                                color: d.isReadyToMirror ? Theme.androidGreen : Theme.amber,
                                pulsing: d.isReadyToMirror
                            )
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .padding(14)
            .background(Theme.cardBG)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))

            HStack(spacing: 8) {
                Image(systemName: "book.closed.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                Text("Reopen this walkthrough anytime from Help › Welcome & User Guide (⇧⌘?).")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }

    private func stepHeading(badge: String, badgeColor: Color, title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            StatusBadge(text: badge, color: badgeColor)
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Interactive Animated Stages

private struct StageContainer<Content: View>: View {
    let hint: String
    let accent: Color
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            LinearGradient(colors: [Theme.stageBGTop, Theme.stageBGBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [accent.opacity(0.22), .clear], center: .center, startRadius: 10, endRadius: 210)
            content()
                .padding(.bottom, 22)
            VStack {
                Spacer()
                Text(hint)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.76))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Capsule())
                    .padding(.bottom, 10)
            }
        }
        .frame(height: 180)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.borderStrong, lineWidth: 1))
    }
}

private struct MiniPhoneMockup: View {
    let title: String
    let accent: Color
    let dynamicIsland: Bool
    var showPulse: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.10, green: 0.11, blue: 0.15))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(accent.opacity(0.75), lineWidth: 1.5)
                )
                .shadow(color: accent.opacity(0.30), radius: 14, x: 0, y: 6)

            VStack(spacing: 6) {
                // Notch / punch hole
                Capsule()
                    .fill(Color.black.opacity(0.75))
                    .frame(width: dynamicIsland ? 24 : 8, height: 5)
                    .padding(.top, 7)

                // Stylized live UI bars inside screen
                VStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [accent.opacity(0.34), accent.opacity(0.16)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(height: 22)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.10))
                        .frame(height: 12)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                        .frame(height: 12)
                }
                .padding(.horizontal, 7)

                Spacer()

                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.85))
                    .padding(.bottom, 7)
            }
        }
        .frame(width: 70, height: 122)
    }
}

/// Step 1: Clickable Dual-Phone Side-by-Side Spring Animation
private struct DualPhoneInteractiveStage: View {
    @State private var tiled = true

    var body: some View {
        StageContainer(
            hint: tiled ? "Tiled side-by-side (⌥⌘T) · Click to toggle stack" : "Stacked · Click to tile side-by-side",
            accent: Theme.iosBlue
        ) {
            ZStack {
                MiniPhoneMockup(title: "iPhone", accent: Theme.iosBlue, dynamicIsland: true, showPulse: true)
                    .offset(x: tiled ? -48 : -16, y: tiled ? 0 : -5)
                    .rotationEffect(.degrees(tiled ? 0 : -4))
                MiniPhoneMockup(title: "Android", accent: Theme.androidGreen, dynamicIsland: false, showPulse: true)
                    .offset(x: tiled ? 48 : 16, y: tiled ? 0 : 6)
                    .rotationEffect(.degrees(tiled ? 0 : 4))
            }
            .animation(.spring(response: 0.45, dampingFraction: 0.72), value: tiled)
        }
        .contentShape(Rectangle())
        .onTapGesture { tiled.toggle() }
    }
}

/// Step 2: Dual iPhone Live Ripple Stage
private struct DualIPhoneStage: View {
    @State private var ripple1 = false
    @State private var ripple2 = false
    @State private var hint = "Click either iPhone to preview independent touch control"

    var body: some View {
        StageContainer(hint: hint, accent: Theme.iosBlue) {
            HStack(spacing: 34) {
                ZStack {
                    MiniPhoneMockup(title: "iPhone 1", accent: Theme.iosBlue, dynamicIsland: true, showPulse: true)
                    Circle()
                        .stroke(Theme.iosBlue, lineWidth: 2)
                        .frame(width: 24, height: 24)
                        .scaleEffect(ripple1 ? 2.2 : 0.4)
                        .opacity(ripple1 ? 0 : 0.9)
                }
                .onTapGesture {
                    hint = "iPhone 1 · Independent 60fps stream & touch tunnel"
                    ripple1 = false
                    withAnimation(.easeOut(duration: 0.45)) { ripple1 = true }
                }

                ZStack {
                    MiniPhoneMockup(title: "iPhone 2", accent: Theme.indigo, dynamicIsland: true, showPulse: true)
                    Circle()
                        .stroke(Theme.indigo, lineWidth: 2)
                        .frame(width: 24, height: 24)
                        .scaleEffect(ripple2 ? 2.2 : 0.4)
                        .opacity(ripple2 ? 0 : 0.9)
                }
                .onTapGesture {
                    hint = "iPhone 2 · Runs side-by-side over USB simultaneously"
                    ripple2 = false
                    withAnimation(.easeOut(duration: 0.45)) { ripple2 = true }
                }
            }
        }
    }
}

/// Step 3: Android USB ↔ Wi-Fi Animated Handoff Stage
private struct AndroidWirelessStage: View {
    @State private var wireless = false

    var body: some View {
        StageContainer(
            hint: wireless ? "Unplugged · Continuing wirelessly over Wi-Fi (click to plug in)" : "USB connected · Click to preview Wi-Fi handoff",
            accent: Theme.androidGreen
        ) {
            HStack(spacing: 18) {
                HStack(spacing: 6) {
                    Image(systemName: "cable.connector")
                        .font(.system(size: 16, weight: .medium))
                    Text("USB")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(wireless ? Theme.textTertiary.opacity(0.4) : Theme.androidGreen)
                .offset(x: wireless ? -14 : 0)

                MiniPhoneMockup(title: "Android", accent: Theme.androidGreen, dynamicIsland: false, showPulse: true)

                HStack(spacing: 6) {
                    Image(systemName: "wifi")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Wi-Fi")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(wireless ? Theme.androidGreen : Theme.textTertiary.opacity(0.35))
                .scaleEffect(wireless ? 1.08 : 0.92)
            }
            .animation(.spring(response: 0.42, dampingFraction: 0.78), value: wireless)
        }
        .contentShape(Rectangle())
        .onTapGesture { wireless.toggle() }
    }
}

/// Step 4: Interactive Mini-Phone Gesture Playground
private struct GesturePlaygroundStage: View {
    @State private var scrollOffset: CGFloat = 0
    @State private var feedback = "Click, Drag, or Scroll"
    @State private var ripplePos: CGPoint = .zero
    @State private var showRipple = false

    private let cardColors: [(String, Color)] = [
        ("Messages", Theme.iosBlue),
        ("Photos", Theme.indigo),
        ("Maps", Theme.androidGreen),
        ("Music", Theme.amber),
        ("Settings", .pink),
    ]

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                LinearGradient(colors: [Theme.stageBGTop, Theme.stageBGBottom], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Theme.indigo.opacity(0.22), .clear], center: .center, startRadius: 5, endRadius: 140)

                // Interactive Phone Frame
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color(red: 0.08, green: 0.09, blue: 0.13))
                        .overlay(
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .strokeBorder(Theme.indigo.opacity(0.75), lineWidth: 1.8)
                        )
                        .shadow(color: Theme.indigo.opacity(0.28), radius: 18, y: 8)

                    VStack(spacing: 8) {
                        Capsule()
                            .fill(Color.black)
                            .frame(width: 44, height: 8)
                            .padding(.top, 10)

                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: 7) {
                                ForEach(cardColors, id: \.0) { item in
                                    HStack(spacing: 8) {
                                        Circle()
                                            .fill(item.1.opacity(0.85))
                                            .frame(width: 14, height: 14)
                                        Text(item.0)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.white.opacity(0.9))
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 9))
                                            .foregroundStyle(.white.opacity(0.35))
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 10)
                                    .background(item.1.opacity(0.16))
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(item.1.opacity(0.32), lineWidth: 0.75))
                                }
                            }
                            .padding(.horizontal, 10)
                            .offset(y: scrollOffset)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(.bottom, 10)
                    }

                    if showRipple {
                        Circle()
                            .stroke(Color.white.opacity(0.85), lineWidth: 2)
                            .fill(Theme.indigo.opacity(0.28))
                            .frame(width: 28, height: 28)
                            .position(ripplePos)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(width: 158, height: 274)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            if abs(v.translation.height) > 6 || abs(v.translation.width) > 6 {
                                scrollOffset = min(max(v.translation.height * 0.55, -54), 32)
                                feedback = "Dragging / Swiping"
                            }
                        }
                        .onEnded { v in
                            if hypot(v.translation.width, v.translation.height) < 6 {
                                ripplePos = v.location
                                feedback = "Tap registered!"
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.7)) { showRipple = true }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                    withAnimation(.easeOut(duration: 0.2)) { showRipple = false }
                                }
                            } else {
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                                    scrollOffset = 0
                                }
                            }
                        }
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.borderStrong, lineWidth: 1))

            Text(feedback)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.indigo)
        }
    }
}

/// Step 5: Device Ready Stage (tap to emit sonar ring — zero idle CPU burn)
private struct LiveRadarStage: View {
    let readyCount: Int
    @State private var ringScale: CGFloat = 0.9
    @State private var ringOpacity: Double = 0.0

    var body: some View {
        let color = readyCount > 0 ? Theme.androidGreen : Theme.iosBlue
        StageContainer(
            hint: readyCount > 0 ? "\(readyCount) device(s) ready to mirror right now" : "Plug in a phone anytime — detected automatically",
            accent: color
        ) {
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .stroke(color.opacity(0.28 - Double(i) * 0.07), lineWidth: 1.2)
                        .frame(width: CGFloat(82 + i * 34), height: CGFloat(82 + i * 34))
                }
                Circle()
                    .stroke(color.opacity(ringOpacity), lineWidth: 2)
                    .frame(width: 68, height: 68)
                    .scaleEffect(ringScale)
                ZStack {
                    Circle()
                        .fill(color.opacity(0.18))
                        .frame(width: 64, height: 64)
                        .overlay(Circle().strokeBorder(color.opacity(0.6), lineWidth: 1.5))
                    Image(systemName: readyCount > 0 ? "checkmark" : "iphone.radiowaves.left.and.right")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(color)
                }
            }
            .onAppear { triggerPing() }
            .onTapGesture { triggerPing() }
        }
    }

    private func triggerPing() {
        ringScale = 0.9
        ringOpacity = 0.8
        withAnimation(.easeOut(duration: 0.9)) {
            ringScale = 2.4
            ringOpacity = 0
        }
    }
}

// MARK: - Supporting Cards

private struct FeatureTile: View {
    let icon: String
    let color: Color
    let title: String
    let detail: String
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(color.opacity(0.16))
                    .frame(width: 34, height: 34)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(color)
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(detail)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovered ? Theme.cardHoverBG : Theme.cardBG)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(hovered ? Theme.borderStrong : Theme.border, lineWidth: 1))
        .animation(.easeOut(duration: 0.15), value: hovered)
        .onHover { hovered = $0 }
    }
}

private struct NumberedStepCard: View {
    let number: Int
    let color: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Text("\(number)")
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(color)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(Theme.cardBG)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
    }
}

private struct ReadinessRow: View {
    let ok: Bool
    let text: String
    let actionLabel: String?
    let action: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(ok ? Theme.androidGreen : Theme.amber)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 4)
            if let actionLabel, let action {
                Button(actionLabel, action: action)
                    .buttonStyle(ModernButtonStyle(variant: .secondary, compact: true))
            }
        }
    }
}

private struct ShortcutGroupCard: View {
    let title: String
    let rows: [(String, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
                .textCase(.uppercase)
            ForEach(rows, id: \.0) { row in
                HStack {
                    Text(row.0)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                    Text(row.1)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.cardBG)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
    }
}
