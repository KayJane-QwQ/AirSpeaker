import SwiftUI

enum MD3 {
    static let surface = Color(rgb: 0x10141C)
    static let surfaceContainer = Color(rgb: 0x1B202C)
    static let surfaceContainerHigh = Color(rgb: 0x292F40)
    static let onSurface = Color(rgb: 0xF1F2FB)
    static let onSurfaceVariant = Color(rgb: 0xB4BCCD)
    static let outline = Color(rgb: 0x8A94A9)
    static let divider = Color(rgb: 0x343B4C)

    static let primary = Color(rgb: 0xB8C4FF)
    static let onPrimary = Color(rgb: 0x152654)
    static let primaryContainer = Color(rgb: 0x2A3659)
    static let tertiary = Color(rgb: 0x74E1CD)
    static let error = Color(rgb: 0xFFB4AB)
    static let errorContainer = Color(rgb: 0x542D36)
}

extension Color {
    init(rgb: UInt32) {
        self.init(
            red: Double(rgb >> 16) / 255,
            green: Double((rgb >> 8) & 0xff) / 255,
            blue: Double(rgb & 0xff) / 255
        )
    }
}

struct TonalButton: ButtonStyle {
    var background = MD3.primaryContainer
    var foreground = MD3.primary

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .foregroundColor(foreground)
            .background(background, in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

struct SectionHeading: View {
    let title: String
    let icon: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundColor(MD3.primary)
            Text(title)
                .foregroundColor(MD3.onSurface)
        }
        .font(.title3.weight(.semibold))
        .accessibilityAddTraits(.isHeader)
    }
}
