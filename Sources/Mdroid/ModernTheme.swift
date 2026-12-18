import SwiftUI
import AppKit

/// Shared modern macOS visual tokens & reusable SwiftUI micro-components for Mdroid 2.0.
enum Theme {
    // Rich dark graphite palette (linear / studio feel that makes phone hardware pop)
    static let canvasBG = Color(red: 0.067, green: 0.072, blue: 0.088)
    static let sidebarBG = Color(red: 0.052, green: 0.056, blue: 0.070)
    static let cardBG = Color(red: 0.102, green: 0.109, blue: 0.132)
    static let cardHoverBG = Color(red: 0.125, green: 0.134, blue: 0.162)
    static let stageBGTop = Color(red: 0.085, green: 0.095, blue: 0.130)
    static let stageBGBottom = Color(red: 0.048, green: 0.053, blue: 0.072)

    static let border = Color.white.opacity(0.085)
    static let borderStrong = Color.white.opacity(0.15)
    static let textPrimary = Color.white.opacity(0.95)
    static let textSecondary = Color.white.opacity(0.62)
    static let textTertiary = Color.white.opacity(0.40)

    static let iosBlue = Color(red: 0.24, green: 0.56, blue: 1.00)
    static let indigo = Color(red: 0.48, green: 0.42, blue: 1.00)
    static let androidGreen = Color(red: 0.16, green: 0.80, blue: 0.52)
    static let amber = Color(red: 1.00, green: 0.68, blue: 0.22)
    static let accentGradient = LinearGradient(
        colors: [Color(red: 0.22, green: 0.54, blue: 1.00), Color(red: 0.44, green: 0.36, blue: 1.00)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

/// Modern pill button with smooth hover highlight and tactile press scale.
struct ModernButtonStyle: ButtonStyle {
    enum Variant { case primary, secondary, subtle, danger }
    let variant: Variant
    var compact: Bool = false

    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        ModernButtonBody(configuration: configuration, variant: variant, compact: compact)
    }
}

private struct ModernButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let variant: ModernButtonStyle.Variant
    let compact: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .font(.system(size: compact ? 12 : 12.5, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 11 : 14)
            .padding(.vertical, compact ? 6 : 8)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: compact ? 8 : 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: compact ? 8 : 9, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .opacity(isEnabled ? (configuration.isPressed ? 0.88 : 1.0) : 0.42)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.2, dampingFraction: 0.78), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.15), value: hovered)
            .onHover { hovered = $0 }
    }

    private var foreground: Color {
        switch variant {
        case .primary: return .white
        case .secondary: return Theme.textPrimary
        case .subtle: return hovered ? Theme.textPrimary : Theme.textSecondary
        case .danger: return Color(red: 1.0, green: 0.46, blue: 0.46)
        }
    }

    @ViewBuilder
    private var background: some View {
        switch variant {
        case .primary:
            Theme.accentGradient
                .brightness(hovered && isEnabled ? 0.06 : 0)
        case .secondary:
            Color.white.opacity(hovered && isEnabled ? 0.13 : 0.08)
        case .subtle:
            Color.white.opacity(hovered && isEnabled ? 0.08 : 0.0)
        case .danger:
            Color.red.opacity(hovered && isEnabled ? 0.22 : 0.13)
        }
    }

    private var borderColor: Color {
        switch variant {
        case .primary: return Color.white.opacity(0.18)
        case .secondary: return Color.white.opacity(hovered ? 0.18 : 0.10)
        case .subtle: return .clear
        case .danger: return Color.red.opacity(0.28)
        }
    }
}

/// Crisp status pill with optional live glowing indicator dot (zero idle CPU redraws).
struct StatusBadge: View {
    let text: String
    let color: Color
    var pulsing: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            if pulsing {
                ZStack {
                    Circle()
                        .fill(color.opacity(0.28))
                        .frame(width: 10, height: 10)
                    Circle()
                        .fill(color)
                        .frame(width: 6, height: 6)
                }
            }
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(color.opacity(0.14))
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.25), lineWidth: 0.75))
    }
}

/// Sleek custom switch row used in the sidebar settings.
struct ModernToggleRow: View {
    let title: String
    let subtitle: String?
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            Spacer(minLength: 4)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(Theme.iosBlue)
        }
        .padding(.vertical, 3)
    }
}

/// Custom dropdown selector with generous right chevron inset & smooth popover (never cramped native select).
struct ModernTeamPicker: View {
    let teams: [IOSDevices.SigningTeam]
    @Binding var selectedTeamID: String
    @State private var open = false
    @State private var hovered = false

    private var selectedLabel: String {
        teams.first(where: { $0.teamID == selectedTeamID })?.displayName
            ?? teams.first?.displayName
            ?? "Select Team"
    }

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "person.badge.key.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.iosBlue)
                Text(selectedLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .animation(.spring(response: 0.25, dampingFraction: 0.8), value: open)
            }
            .padding(.leading, 10)
            .padding(.trailing, 12)
            .padding(.vertical, 7)
            .background(Color.white.opacity(hovered ? 0.10 : 0.06))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(hovered ? 0.18 : 0.10), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .popover(isPresented: $open, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Xcode Signing Team")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 2)

                ForEach(teams, id: \.teamID) { team in
                    let active = team.teamID == selectedTeamID
                    Button {
                        selectedTeamID = team.teamID
                        open = false
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: active ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 12))
                                .foregroundStyle(active ? Theme.iosBlue : Theme.textTertiary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(team.teamName.isEmpty ? team.teamID : team.teamName)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.textPrimary)
                                Text(team.teamID)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(active ? Theme.iosBlue.opacity(0.16) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
            .frame(minWidth: 240)
            .background(Theme.cardBG)
            .preferredColorScheme(.dark)
        }
    }
}
