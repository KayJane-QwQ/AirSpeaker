import SwiftUI
import UIKit

enum PickupTheme: String, CaseIterable, Identifiable {
    case aurora = "极光蓝"
    case cyber = "赛博霓虹"
    case amber = "暖光琥珀"
    case emerald = "翡翠律动"

    var id: String { rawValue }

    var colors: [Color] {
        switch self {
        case .aurora:
            return [Color(red: 0.25, green: 0.55, blue: 1.0), Color(red: 0.45, green: 0.85, blue: 1.0), Color(red: 0.82, green: 0.94, blue: 1.0)]
        case .cyber:
            return [Color(red: 0.65, green: 0.25, blue: 1.0), Color(red: 1.0, green: 0.28, blue: 0.68), Color(red: 0.25, green: 0.95, blue: 1.0)]
        case .amber:
            return [Color(red: 1.0, green: 0.42, blue: 0.15), Color(red: 1.0, green: 0.68, blue: 0.20), Color(red: 1.0, green: 0.92, blue: 0.55)]
        case .emerald:
            return [Color(red: 0.08, green: 0.72, blue: 0.45), Color(red: 0.35, green: 0.92, blue: 0.62), Color(red: 0.85, green: 1.0, blue: 0.55)]
        }
    }

    var accent: Color { colors[1] }
}

/// Full-screen Desk Clock + 24-band LED Pickup Light (拾音灯) with always-on screen lock prevention.
struct DeskModeView: View {
    @ObservedObject var engine: AudioReceiverEngine
    @Binding var isPresented: Bool

    @State private var theme: PickupTheme = .aurora
    @State private var nightDim: Bool = false
    @State private var showControls: Bool = true
    @State private var peakHolds: [Float] = Array(repeating: 0, count: AudioSpectrumAnalyzer.bandCount)

    private static let hmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let secFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "ss"
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            let avgEnergy = Double(engine.spectrumBands.reduce(0, +)) / Double(max(1, engine.spectrumBands.count))

            ZStack {
                Color.black.ignoresSafeArea()

                // Ambient glow reactive to audio energy
                RadialGradient(
                    colors: [theme.accent.opacity(0.14 + avgEnergy * 0.22), Color.clear],
                    center: .bottom,
                    startRadius: 20,
                    endRadius: max(geo.size.width, geo.size.height) * 0.75
                )
                .ignoresSafeArea()
                .animation(.easeOut(duration: 0.12), value: avgEnergy)

                VStack(spacing: isLandscape ? 20 : 32) {
                    Spacer(minLength: 8)

                    // Giant Clock Section (TimelineView updates reliably even at 30fps visualizer redraws)
                    TimelineView(.periodic(from: .now, by: 1.0)) { context in
                        let current = context.date
                        VStack(spacing: 8) {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(Self.hmFormatter.string(from: current))
                                    .font(.system(size: isLandscape ? min(geo.size.width * 0.17, 168) : min(geo.size.width * 0.24, 118), weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundColor(MD3.onSurface)

                                Text(Self.secFormatter.string(from: current))
                                    .font(.system(size: isLandscape ? min(geo.size.width * 0.055, 52) : min(geo.size.width * 0.08, 38), weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundColor(theme.accent)
                            }

                            HStack(spacing: 14) {
                                Text(Self.dateFormatter.string(from: current))
                                    .font(.system(size: isLandscape ? 20 : 16, weight: .medium))
                                    .foregroundColor(MD3.onSurfaceVariant)

                                if engine.isConnected {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(engine.isPaused ? MD3.outline : theme.accent)
                                            .frame(width: 8, height: 8)
                                        Text(engine.connectedServerName)
                                            .font(.system(size: isLandscape ? 16 : 14, weight: .semibold))
                                            .foregroundColor(MD3.onPrimaryContainer)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 5)
                                    .background(Color.white.opacity(0.08))
                                    .clipShape(Capsule())
                                }
                            }
                        }
                    }

                    // 24-Band Segmented LED Pickup Light (拾音灯)
                    PickupLightBarView(
                        bands: engine.spectrumBands,
                        peaks: peakHolds,
                        theme: theme
                    )
                    .frame(height: isLandscape ? min(geo.size.height * 0.34, 220) : min(geo.size.height * 0.26, 200))
                    .padding(.horizontal, isLandscape ? 44 : 20)

                    Spacer(minLength: 10)
                }

                // Night dim overlay
                if nightDim {
                    Color.black.opacity(0.55)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }

                // Floating MD3 Controls
                if showControls {
                    VStack {
                        HStack {
                            HStack(spacing: 8) {
                                Image(systemName: "sun.max.fill")
                                    .foregroundColor(theme.accent)
                                Text("防息屏常亮已开启 · 轻触屏幕隐藏按钮")
                                    .font(.caption)
                                    .foregroundColor(MD3.onSurfaceVariant)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(MD3.surfaceContainer.opacity(0.88))
                            .clipShape(Capsule())

                            Spacer()

                            Button {
                                isPresented = false
                            } label: {
                                Label("退出大屏", systemImage: "xmark")
                                    .font(.subheadline.bold())
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                                    .background(MD3.surfaceContainerHigh.opacity(0.92))
                                    .foregroundColor(MD3.onSurface)
                                    .clipShape(Capsule())
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.top, 20)

                        Spacer()

                        HStack(spacing: 12) {
                            ForEach(PickupTheme.allCases) { item in
                                Button(item.rawValue) {
                                    theme = item
                                }
                                .font(.caption.bold())
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(theme == item ? item.accent : MD3.surfaceContainerHigh.opacity(0.9))
                                .foregroundColor(theme == item ? .black : MD3.onSurface)
                                .clipShape(Capsule())
                            }

                            Spacer(minLength: 8)

                            Button {
                                nightDim.toggle()
                            } label: {
                                Image(systemName: nightDim ? "moon.fill" : "moon")
                                    .font(.system(size: 16, weight: .semibold))
                                    .frame(width: 42, height: 42)
                                    .background(nightDim ? MD3.primaryContainer : MD3.surfaceContainerHigh.opacity(0.9))
                                    .foregroundColor(nightDim ? MD3.primary : MD3.onSurface)
                                    .clipShape(Circle())
                            }

                            if engine.isConnected {
                                Button {
                                    engine.togglePause()
                                } label: {
                                    Image(systemName: engine.isPaused ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                        .font(.system(size: 16, weight: .semibold))
                                        .frame(width: 42, height: 42)
                                        .background(engine.isPaused ? MD3.errorContainer : MD3.primaryContainer)
                                        .foregroundColor(engine.isPaused ? MD3.onErrorContainer : MD3.primary)
                                        .clipShape(Circle())
                                }
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, 22)
                    }
                    .transition(.opacity)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showControls.toggle()
                }
            }
        }
        .statusBar(hidden: true)
        .onChange(of: engine.spectrumBands) { bands in
            for i in 0..<min(bands.count, peakHolds.count) {
                if bands[i] >= peakHolds[i] {
                    peakHolds[i] = bands[i]
                } else {
                    peakHolds[i] = max(0, peakHolds[i] - 0.025)
                }
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}

private struct PickupLightBarView: View {
    let bands: [Float]
    let peaks: [Float]
    let theme: PickupTheme
    private let segments = 14

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(0..<bands.count, id: \.self) { idx in
                let level = bands[idx]
                let peak = idx < peaks.count ? peaks[idx] : 0
                let litCount = Int(round(level * Float(segments)))
                let peakSeg = Int(round(peak * Float(segments))) - 1

                VStack(spacing: 4) {
                    ForEach((0..<segments).reversed(), id: \.self) { seg in
                        let isLit = seg < litCount
                        let isPeak = seg == peakSeg && peakSeg >= 0
                        let segRatio = Double(seg) / Double(segments - 1)
                        let color = segmentColor(ratio: segRatio)

                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(isLit || isPeak ? color : Color.white.opacity(0.06))
                            .shadow(color: isLit ? color.opacity(0.45) : .clear, radius: 4)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func segmentColor(ratio: Double) -> Color {
        if ratio < 0.45 { return theme.colors[0] }
        if ratio < 0.80 { return theme.colors[1] }
        return theme.colors[2]
    }
}
