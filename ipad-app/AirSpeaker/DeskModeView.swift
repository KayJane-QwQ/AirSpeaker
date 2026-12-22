import SwiftUI

private enum PickupTheme: String, CaseIterable, Identifiable {
    case aurora = "极光蓝"
    case cyber = "赛博霓虹"
    case amber = "暖光琥珀"
    case emerald = "翡翠律动"

    var id: String { rawValue }
    var colors: [Color] {
        switch self {
        case .aurora: return [Color(rgb: 0x708EFE), MD3.primary, MD3.tertiary]
        case .cyber: return [Color(rgb: 0xB35BFF), Color(rgb: 0xFF7DBF), Color(rgb: 0x65F5FF)]
        case .amber: return [Color(rgb: 0xFF7137), Color(rgb: 0xFFBC60), Color(rgb: 0xFFE999)]
        case .emerald: return [Color(rgb: 0x19BB82), Color(rgb: 0x74E1AB), Color(rgb: 0xD9FF89)]
        }
    }

    var accent: Color { colors[1] }
    var hue: Angle {
        switch self {
        case .aurora: return .zero
        case .cyber: return .degrees(78)
        case .amber: return .degrees(165)
        case .emerald: return .degrees(-80)
        }
    }
}

struct DeskModeView: View {
    @ObservedObject var engine: AudioReceiverEngine
    @Binding var isPresented: Bool

    @State private var theme: PickupTheme = .aurora
    @State private var nightDim = false
    @State private var showControls = true
    @State private var peaks = Array(repeating: Float.zero, count: AudioSpectrumAnalyzer.bandCount)

    private var live: Bool { engine.isReceiving && !engine.isPaused && !engine.micActive }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let short = size.height < 500
            let inset: CGFloat = size.width > 700 && !short ? 36 : 16
            let energy = live ? Double(engine.spectrumBands.reduce(0, +)) / Double(max(1, engine.spectrumBands.count)) : 0
            ZStack {
                VStack(spacing: short ? 8 : 24) {
                    Spacer(minLength: 0)
                    clock(size: size)
                    if live {
                        PickupLight(bands: engine.spectrumBands, peaks: peaks, colors: theme.colors)
                            .padding(.horizontal, inset)
                            .frame(height: size.height * 0.25)
                    } else {
                        SoundWave(bands: [])
                            .hueRotation(theme.hue)
                            .frame(height: size.height * 0.25)
                            .scaleEffect(x: 1.15, y: 1, anchor: .trailing)
                            .opacity(0.78)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RadialGradient(colors: [theme.accent.opacity(0.18 + energy * 0.24), .clear],
                                   center: .bottom, startRadius: 0, endRadius: max(size.width, size.height) * 0.7)
                        .ignoresSafeArea()
                )
                .opacity(nightDim ? 0.42 : 1)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
                }
                .accessibilityAction(named: "切换控制栏") { showControls.toggle() }

                VStack {
                    HStack(spacing: 8) {
                        if engine.micActive {
                            Button { engine.toggleMicrophone() } label: {
                                Label("麦克风已开启 · 关闭", systemImage: "mic.fill")
                            }
                            .buttonStyle(TonalButton(background: MD3.errorContainer, foreground: MD3.error))
                            .accessibilityLabel("关闭电脑麦克风")
                        } else if showControls {
                            Image(systemName: "sun.max").foregroundColor(theme.accent)
                            Text("常亮 · 轻触隐藏控制栏")
                                .font(.footnote)
                                .foregroundColor(MD3.onSurfaceVariant)
                        }
                        Spacer()
                        if showControls {
                            Button { isPresented = false } label: {
                                Image(systemName: "xmark")
                                    .frame(width: 44, height: 44)
                                    .background(MD3.surfaceContainerHigh, in: Circle())
                            }
                            .accessibilityLabel("退出时钟")
                        }
                    }
                    Spacer()
                    if showControls { controls(compact: size.width < 700) }
                }
                .padding(.horizontal, inset)
                .padding(.vertical, short ? 4 : 18)
            }
            .foregroundColor(MD3.onSurface)
            .background(Color.black.ignoresSafeArea())
        }
        .statusBar(hidden: true)
        .onChange(of: live) { enabled in
            if !enabled { peaks = Array(repeating: 0, count: peaks.count) }
        }
        .onChange(of: engine.spectrumBands) { bands in
            if live { peaks = zip(peaks, bands).map { max($0 - 0.025, $1) } }
        }
    }

    private func clock(size: CGSize) -> some View {
        let fontSize = min(size.width * 0.24, size.height * 0.23)
        return TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(spacing: size.height < 500 ? 4 : 16) {
                HStack(alignment: .firstTextBaseline, spacing: fontSize * 0.08) {
                    Text(Self.time.string(from: context.date))
                        .font(.system(size: fontSize, weight: .semibold, design: .rounded))
                    Text(Self.seconds.string(from: context.date))
                        .font(.system(size: fontSize * 0.35, weight: .medium, design: .rounded))
                        .foregroundColor(theme.accent)
                }
                .monospacedDigit()
                HStack(spacing: 12) {
                    Text(Self.date.string(from: context.date))
                    if engine.isConnected {
                        Circle().fill(live ? theme.accent : MD3.outline).frame(width: 7, height: 7)
                        Text(engine.micActive ? "扬声器已暂停" : (engine.isPaused ? "已静音" : engine.statusText))
                    }
                }
                .font(.system(size: min(23, max(14, fontSize * 0.12)), weight: .medium))
                .foregroundColor(MD3.onSurfaceVariant)
            }
            .padding(.horizontal, 16)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
    }

    private static let time = formatter("HH:mm")
    private static let seconds = formatter("ss")
    private static let date = formatter("M月d日  EEEE")

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = format
        return formatter
    }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: compact ? 2 : 12) {
            ForEach(PickupTheme.allCases) { item in
                Button { theme = item } label: {
                    HStack(spacing: 8) {
                        Circle().fill(item.accent).frame(width: 16, height: 16)
                        if !compact { Text(item.rawValue).font(.subheadline.weight(.medium)) }
                    }
                    .padding(.horizontal, compact ? 0 : 14)
                    .frame(minWidth: 44, minHeight: 44)
                    .background(theme == item ? item.accent.opacity(0.21) : MD3.surfaceContainer, in: Capsule())
                    .overlay(Capsule().stroke(theme == item ? item.accent : Color.clear, lineWidth: 1.5))
                }
                .accessibilityLabel(item.rawValue)
                .accessibilityAddTraits(theme == item ? .isSelected : [])
            }
            Spacer(minLength: 0)
            Button { nightDim.toggle() } label: {
                Image(systemName: nightDim ? "moon.fill" : "moon")
                    .frame(width: 44, height: 44)
                    .background(MD3.surfaceContainerHigh, in: Circle())
            }
            .accessibilityLabel(nightDim ? "恢复亮度" : "夜间调暗")
            if engine.isConnected && !engine.micActive {
                Button { engine.togglePause() } label: {
                    Image(systemName: engine.isPaused ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 44, height: 44)
                        .background(MD3.primaryContainer, in: Circle())
                }
                .accessibilityLabel(engine.isPaused ? "取消静音" : "静音")
            }
        }
    }
}

private struct PickupLight: View {
    let bands: [Float]
    let peaks: [Float]
    let colors: [Color]

    var body: some View {
        Canvas { context, size in
            let segments = 14
            let width = size.width / CGFloat(max(1, bands.count))
            let height = size.height / CGFloat(segments)
            for (index, band) in bands.enumerated() {
                let level = Int((band * Float(segments)).rounded())
                let peak = Int((peaks[index] * Float(segments)).rounded()) - 1
                for row in 0..<segments {
                    let rect = CGRect(x: CGFloat(index) * width, y: CGFloat(segments - row - 1) * height,
                                      width: width, height: height)
                        .insetBy(dx: width * 0.09, dy: height * 0.12)
                    let color = colors[row < 6 ? 0 : row < 11 ? 1 : 2]
                    context.fill(Path(roundedRect: rect, cornerRadius: min(4, height * 0.22)),
                                 with: .color(row < level || row == peak ? color : Color.white.opacity(0.07)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
