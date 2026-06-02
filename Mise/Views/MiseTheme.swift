import SwiftUI

/// Design tokens for Mise's light-only UI.
enum MiseTheme {
    // Colours
    static let background    = Color(hex: "#FFFFFF")
    static let surface       = Color(hex: "#F7F7F5")   // off-white card/section bg
    static let border        = Color(hex: "#EBEBEB")
    static let textPrimary   = Color(hex: "#111111")
    static let textSecondary = Color(hex: "#888888")
    static let accent        = Color(hex: "#E8622A")   // warm orange — swap if you want

    // Typography
    static func displayTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 32, weight: .bold, design: .default))
            .foregroundStyle(textPrimary)
    }

    static func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 20, weight: .bold, design: .default))
            .foregroundStyle(textPrimary)
    }

    // Card shadow
    static let cardShadow = Color.black.opacity(0.06)

    // Corner radii
    static let cardRadius: CGFloat = 14
    static let pillRadius: CGFloat = 100
}

// MARK: - Pill button style
struct PillButtonStyle: ButtonStyle {
    var isSelected: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(isSelected ? .white : MiseTheme.textPrimary)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(isSelected ? MiseTheme.accent : MiseTheme.surface)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(isSelected ? Color.clear : MiseTheme.border, lineWidth: 1))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
    }
}

// MARK: - Force light mode modifier
struct LightModeModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.preferredColorScheme(.light)
    }
}

extension View {
    func miseStyle() -> some View { modifier(LightModeModifier()) }
}

// MARK: - Stars (read-only)
struct StarsView: View {
    let rating: Int
    var size: CGFloat = 12
    var color: Color = MiseTheme.accent

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { i in
                Image(systemName: i <= rating ? "star.fill" : "star")
                    .font(.system(size: size))
                    .foregroundStyle(i <= rating ? color : color.opacity(0.25))
            }
        }
    }
}

// MARK: - Rating picker (interactive)
//
// Tap a star to set rating to that value. Tap the currently-selected star
// again to clear back to nil.
struct RatingPicker: View {
    @Binding var rating: Int?
    var size: CGFloat = 22

    var body: some View {
        HStack(spacing: 4) {
            ForEach(1...5, id: \.self) { i in
                Button {
                    rating = (rating == i) ? nil : i
                } label: {
                    Image(systemName: i <= (rating ?? 0) ? "star.fill" : "star")
                        .font(.system(size: size, weight: .medium))
                        .foregroundStyle(i <= (rating ?? 0) ? MiseTheme.accent : MiseTheme.textSecondary.opacity(0.4))
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}
