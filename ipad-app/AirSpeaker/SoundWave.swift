import SwiftUI

/// The ribbons are static artwork. Only the center meter represents live audio.
struct SoundWave: View {
    let bands: [Float]

    var body: some View {
        ZStack {
            RibbonArtwork().equatable()
            if !bands.isEmpty {
                GeometryReader { proxy in
                    HStack(spacing: 0) {
                        ForEach(bands.indices, id: \.self) { index in
                            Capsule()
                                .fill(Color.white)
                                .frame(width: proxy.size.width * 0.017,
                                       height: max(3, proxy.size.height * CGFloat(bands[index])))
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(height: proxy.size.height)
                    .shadow(color: MD3.primary, radius: 8)
                }
                .frame(maxWidth: 300)
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct RibbonArtwork: View, Equatable {
    var body: some View {
        Canvas { context, size in
            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: x * size.width, y: y * size.height)
            }

            let bounds = Path(CGRect(origin: .zero, size: size))
            for (x, y, color) in [(0.48, 0.48, Color(rgb: 0x665CFF)), (0.83, 0.55, MD3.tertiary)] {
                context.fill(bounds, with: .radialGradient(
                    Gradient(colors: [color.opacity(0.25), .clear]),
                    center: point(x, y), startRadius: 0, endRadius: size.width * 0.43
                ))
            }

            // Fixed positions keep the fine specks still between audio updates.
            for i in 1...95 {
                let x = Double(i * 73 % 97) / 97
                let y = Double(i * i * 57 % 101) / 101
                let radius = i.isMultiple(of: 8) ? 1.5 : 0.8
                let dot = CGRect(origin: point(x, y), size: CGSize(width: radius * 2, height: radius * 2))
                context.fill(Path(ellipseIn: dot), with: .color(MD3.primary.opacity(0.24 + x * 0.28)))
            }

            let violet = Color(rgb: 0x8E7DFF)
            let blue = Color(rgb: 0x78AEFF)
            let aqua = Color(rgb: 0x94FFF0)
            let palettes: [[Color]] = [
                [violet, MD3.primary, violet, blue, aqua],
                [MD3.primary, blue, aqua, blue, violet],
                [blue, violet, MD3.primary, aqua, MD3.tertiary]
            ]
            for (layer, palette) in palettes.enumerated() {
                let ink = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: palette), startPoint: point(0.15, 0.5), endPoint: point(0.96, 0.5)
                )
                for index in 0...30 {
                    let t = Double(index) / 30
                    var path = Path()
                    path.move(to: point(0, 0.53))
                    switch layer {
                    case 0:
                        path.addCurve(to: point(0.43, 0.54 - t * 0.28),
                                      control1: point(0.18, 0.53), control2: point(0.24, 1.18 - t * 0.26))
                        path.addCurve(to: point(0.87, 0.59 - t * 0.22),
                                      control1: point(0.61, -0.08 - t * 0.21), control2: point(0.68, 1.16 - t * 0.36))
                        path.addCurve(to: point(1.1, 0.58), control1: point(0.98, 0.23 - t * 0.1),
                                      control2: point(1, 0.38))
                    case 1:
                        path.addCurve(to: point(0.44, 0.47 + t * 0.23),
                                      control1: point(0.24, 0.56), control2: point(0.2, -0.06 + t * 0.3))
                        path.addCurve(to: point(1.05, 0.45 + t * 0.14),
                                      control1: point(0.68, 1.05 + t * 0.4), control2: point(0.68, -0.26 + t * 0.38))
                    default:
                        path.addCurve(to: point(0.4, 0.52 + t * 0.09),
                                      control1: point(0.22, 0.5), control2: point(0.22, 0.82 - t * 0.5))
                        path.addCurve(to: point(0.8, 0.56 - t * 0.23),
                                      control1: point(0.61, 0.16 + t * 1.09), control2: point(0.64, 0.25 - t * 0.12))
                        path.addCurve(to: point(1.06, 0.41), control1: point(0.89, 0.75 - t * 0.31),
                                      control2: point(0.97, 0.62))
                    }
                    context.opacity = 0.15 + 0.64 * pow(t, 3)
                    context.stroke(path, with: ink, lineWidth: 0.8 + 0.75 * t)
                }
            }
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                     .init(color: .white, location: 0.27)],
                             startPoint: .leading, endPoint: .trailing))
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                     .init(color: .white, location: 0.10),
                                     .init(color: .white, location: 0.93),
                                     .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
    }
}
