import SwiftUI

enum MD3 {
    static let surface = Color(red: 0x11 / 255, green: 0x13 / 255, blue: 0x18 / 255)
    static let surfaceContainer = Color(red: 0x1D / 255, green: 0x20 / 255, blue: 0x26 / 255)
    static let surfaceContainerHigh = Color(red: 0x28 / 255, green: 0x2A / 255, blue: 0x30 / 255)
    static let outline = Color(red: 0x8E / 255, green: 0x90 / 255, blue: 0x99 / 255)
    static let onSurface = Color(red: 0xE2 / 255, green: 0xE2 / 255, blue: 0xE9 / 255)
    static let onSurfaceVariant = Color(red: 0xC4 / 255, green: 0xC6 / 255, blue: 0xD0 / 255)

    static let primary = Color(red: 0xA8 / 255, green: 0xC7 / 255, blue: 0xFA / 255)
    static let onPrimary = Color(red: 0x06 / 255, green: 0x2E / 255, blue: 0x6F / 255)
    static let primaryContainer = Color(red: 0x00 / 255, green: 0x4A / 255, blue: 0x77 / 255)
    static let onPrimaryContainer = Color(red: 0xD3 / 255, green: 0xE3 / 255, blue: 0xFD / 255)

    static let secondaryContainer = Color(red: 0x33 / 255, green: 0x44 / 255, blue: 0x59 / 255)
    static let tertiaryContainer = Color(red: 0x19 / 255, green: 0x4A / 255, blue: 0x27 / 255)
    static let onTertiaryContainer = Color(red: 0xB7 / 255, green: 0xF3 / 255, blue: 0xC2 / 255)
    static let errorContainer = Color(red: 0x69 / 255, green: 0x00 / 255, blue: 0x05 / 255)
    static let onErrorContainer = Color(red: 0xFF / 255, green: 0xDA / 255, blue: 0xD6 / 255)
}

struct MD3CardModifier: ViewModifier {
    var background: Color = MD3.surfaceContainer
    func body(content: Content) -> some View {
        content
            .padding(20)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(Color.white.opacity(0.06), lineWidth: 1)
            )
    }
}

extension View {
    func md3Card(background: Color = MD3.surfaceContainer) -> some View {
        modifier(MD3CardModifier(background: background))
    }
}
