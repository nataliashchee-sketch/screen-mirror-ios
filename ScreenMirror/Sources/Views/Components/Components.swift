import SwiftUI

/// A colored rounded-square icon like the ones in iOS Settings.
struct IconBadge: View {
    let systemName: String
    var color: Color = .accentColor
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A large tappable card on the home screen.
struct FeatureTile: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let systemName: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            IconBadge(systemName: systemName, color: color, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// A full-width card with a big icon, for a row of features.
struct WideFeatureTile: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let systemName: String
    let color: Color

    var body: some View {
        HStack(spacing: 14) {
            IconBadge(systemName: systemName, color: color, size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// Card container used across screens.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// A tip shown at the top of screens when "Show tips" is on.
struct TipCard: View {
    @Environment(AppSettings.self) private var settings
    let systemName: String
    let text: LocalizedStringKey

    var body: some View {
        if settings.showTips {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: systemName)
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .symbolRenderingMode(.hierarchical)
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

/// Primary full-width button.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(Color.accentColor.opacity(isEnabled ? 1 : 0.4), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

extension Double {
    /// "1:05" or "1:02:03"
    var timeText: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let total = Int(self)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Picks how long until the TV stops by itself.
/// Menu for picking the sleep timer length.
struct SleepTimerMenu: View {
    @Binding var minutes: Int
    static let options = [0, 15, 30, 45, 60, 90, 120]

    var body: some View {
        Menu {
            Picker("Sleep timer", selection: $minutes) {
                ForEach(SleepTimerMenu.options, id: \.self) { value in
                    Text(SleepTimerMenu.label(value)).tag(value)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(SleepTimerMenu.label(minutes))
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
        }
    }

    static func label(_ minutes: Int) -> String {
        if minutes == 0 { return String(localized: "Off") }
        if minutes < 60 { return String(localized: "\(minutes) min") }
        let hours = Double(minutes) / 60
        return hours == hours.rounded() ? String(localized: "\(Int(hours)) h") : String(localized: "\(minutes) min")
    }
}
