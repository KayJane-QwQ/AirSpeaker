import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var engine = AudioReceiverEngine()
    @StateObject private var discovery = ServerDiscovery()
    @StateObject private var pairing = PairingStore()

    @State private var hasAutoConnected = false
    @State private var showDeskMode = false
    @State private var showManualPairing = false
    @State private var keepScreenAwake = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 740 && typeSize <= .xLarge
            let inset: CGFloat = wide ? 32 : 16
            let gap: CGFloat = wide ? 24 : 16
            let available = proxy.size.height - (engine.isConnected ? 146 : 0)
            let bannerHeight = wide ? min(460, max(284, available * 0.37)) : 230
            let bannerWidth = min(proxy.size.width, wide ? 1280 : 680) - 2 * inset
            let panelHeight = wide ? min(540, max(348, available - bannerHeight - 174)) : 330

            ScrollView(showsIndicators: false) {
                VStack(spacing: gap) {
                    topBar(wide: wide)
                    banner(wide: wide, width: bannerWidth, height: bannerHeight)
                    if engine.isConnected {
                        microphonePanel
                    }
                    if wide {
                        HStack(alignment: .top, spacing: gap) {
                            devices(height: panelHeight)
                            settings(height: panelHeight)
                        }
                    } else {
                        devices(height: panelHeight)
                        settings(height: panelHeight)
                    }
                }
                .padding(.horizontal, inset)
                .padding(.vertical, wide ? 30 : 16)
                .frame(maxWidth: wide ? 1280 : 680)
                .frame(maxWidth: .infinity)
            }
            .accessibilityHidden(showManualPairing)
        }
        .background(MD3.surface.ignoresSafeArea())
        .overlay {
            if showManualPairing {
                ManualPairingDialog(isPresented: $showManualPairing) { ip in
                    let server = discovery.servers.first { $0.ip == ip }
                    pairAndConnect(name: server?.name ?? "Windows", ip: ip, port: server?.udpPort ?? 5555)
                }
            }
        }
        .foregroundColor(MD3.onSurface)
        .tint(MD3.primary)
        .preferredColorScheme(.dark)
        .fullScreenCover(isPresented: $showDeskMode) {
            DeskModeView(engine: engine, isPresented: $showDeskMode)
        }
        .onAppear {
            discovery.start()
            updateIdleTimer()
        }
        .onDisappear { discovery.stop() }
        .onChange(of: keepScreenAwake) { _ in updateIdleTimer() }
        .onChange(of: showDeskMode) { _ in updateIdleTimer() }
        .onChange(of: discovery.servers) { _ in autoConnect() }
        .onChange(of: pairing.autoConnectPaired) { enabled in
            if enabled {
                hasAutoConnected = false
                autoConnect()
            }
        }
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = keepScreenAwake || showDeskMode
    }

    private func autoConnect() {
        guard pairing.autoConnectPaired, !hasAutoConnected, !engine.isConnected, !showManualPairing,
              let server = discovery.servers.first(where: { pairing.isPaired(ip: $0.ip) }) else { return }
        connect(name: server.name, ip: server.ip, port: server.udpPort)
    }

    private func connect(name: String, ip: String, port: UInt16) {
        // A deliberate disconnect must not be undone by the next discovery beacon.
        hasAutoConnected = true
        engine.connect(host: ip, port: port, serverName: name)
    }

    private func pairAndConnect(name: String, ip: String, port: UInt16) {
        pairing.pair(name: name, ip: ip, udpPort: port)
        connect(name: name, ip: ip, port: port)
    }

    private func topBar(wide: Bool) -> some View {
        HStack(spacing: wide ? 14 : 10) {
            HStack(spacing: 2.5) {
                ForEach([9, 19, 27, 15, 7], id: \.self) { height in
                    Capsule()
                        .fill(MD3.onPrimary)
                        .frame(width: 3.5, height: CGFloat(height))
                }
            }
            .frame(width: wide ? 48 : 40, height: wide ? 48 : 40)
            .background(MD3.primary, in: RoundedRectangle(cornerRadius: wide ? 16 : 14))
            .accessibilityHidden(true)

            Text("AirSpeaker")
                .font(.system(size: wide ? 30 : 23, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button {
                showDeskMode = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "clock")
                    if !typeSize.isAccessibilitySize {
                        Text("拾音灯时钟").lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
            }
            .buttonStyle(TonalButton(background: MD3.surfaceContainerHigh, foreground: MD3.primary))
            .accessibilityLabel("拾音灯时钟")
        }
    }

    private func banner(wide: Bool, width: CGFloat, height: CGFloat) -> some View {
        let receiving = engine.isReceiving && !engine.isPaused && !engine.micActive
        let inset: CGFloat = wide ? 38 : 22
        let compactSession = engine.isConnected && !wide
        let waveWidth = max(0, min(width * 0.70, width - (wide ? 270 : 130)))
        let textWidth = max(0, min(430, width - waveWidth * 0.77))
        return VStack(alignment: .leading, spacing: wide ? 22 : 15) {
            HStack(spacing: 8) {
                Circle()
                    .fill(receiving ? MD3.tertiary : MD3.onSurfaceVariant)
                    .frame(width: 8, height: 8)
                Text(engine.statusText)
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundColor(receiving ? MD3.tertiary : MD3.onSurfaceVariant)
            .background(Color.white.opacity(0.08), in: Capsule())
            .frame(maxWidth: textWidth - inset, alignment: .leading)

            VStack(alignment: .leading, spacing: 10) {
                Text(engine.isConnected ? engine.connectedServerName : "无线音响")
                    .font(.system(size: wide ? 44 : 29, weight: .bold))
                    .foregroundColor(MD3.onSurface)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .frame(maxWidth: textWidth - inset, alignment: .leading)
                if engine.isConnected {
                    Text("缓冲 \(engine.bufferMs) ms   ·   收包 \(engine.packetsReceived)   ·   丢包 \(engine.packetLossCount)")
                        .monospacedDigit()
                } else {
                    Text(wide ? "48 kHz  ·  立体声  ·  支持后台播放" : "48 kHz  ·  立体声")
                }
            }
            .font(wide ? .body : .footnote)
            .foregroundColor(MD3.onSurfaceVariant)

            if engine.isConnected {
                HStack(spacing: 12) {
                    if engine.micActive {
                        Label("扬声器已暂停", systemImage: "speaker.slash.fill")
                            .font(.subheadline)
                            .foregroundColor(MD3.onSurfaceVariant)
                    } else {
                        Button {
                            engine.togglePause()
                        } label: {
                            Label(engine.isPaused ? "取消静音" : "静音",
                                  systemImage: engine.isPaused ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        }
                        .buttonStyle(TonalButton(background: MD3.primary, foreground: MD3.onPrimary))
                    }
                    Button("断开") { engine.disconnect() }
                        .buttonStyle(TonalButton(background: MD3.errorContainer, foreground: MD3.error))
                }
            } else {
                Button {
                    showManualPairing = true
                } label: {
                    Label("手动配对", systemImage: "plus")
                        .padding(.horizontal, wide ? 8 : 0)
                        .frame(minHeight: wide ? 50 : 44)
                }
                .buttonStyle(TonalButton(background: MD3.primary, foreground: MD3.onPrimary))
            }
        }
        .padding(inset)
        .frame(maxWidth: wide ? textWidth + inset : .infinity, minHeight: height, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            GeometryReader { proxy in
                SoundWave(bands: receiving ? engine.spectrumBands : [])
                    .frame(width: waveWidth, height: min(compactSession ? 116 : proxy.size.height, waveWidth * 0.68))
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: compactSession ? .topTrailing : .trailing)
            }
        }
        .background(LinearGradient(colors: [Color(rgb: 0x252E4B), Color(rgb: 0x1D253B), Color(rgb: 0x172536)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: wide ? 32 : 26, style: .continuous))
    }

    private var microphonePanel: some View {
        let active = engine.micActive
        return VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { engine.micRequest != nil }, set: { enabled in
                if (engine.micRequest != nil) != enabled { engine.toggleMicrophone() }
            })) {
                Label(active ? "电脑麦克风已开启" : (engine.micRequest != nil ? "正在连接麦克风" : "用作电脑麦克风"), systemImage: active ? "mic.fill" : "mic")
                    .font(.headline)
                    .foregroundColor(active ? MD3.error : MD3.onSurface)
            }
            .tint(Color(rgb: 0xE23F50))
            if !engine.micMessage.isEmpty {
                Text(engine.micMessage)
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(active ? MD3.error : MD3.primary)
            }
            Text("仅限可信 Wi-Fi。请先在电脑端选择虚拟音频线；开启后将暂停本机扬声器，避免回声。")
                .font(.footnote)
                .foregroundColor(MD3.onSurfaceVariant)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
        .background(active ? MD3.errorContainer : MD3.surfaceContainer,
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func devices(height: CGFloat) -> some View {
        let nearby = discovery.servers.filter { !pairing.isPaired(ip: $0.ip) }
        return VStack(alignment: .leading, spacing: 18) {
            HStack {
                SectionHeading(title: "电脑设备", icon: "desktopcomputer")
                Spacer()
                if engine.isConnected {
                    Button("手动配对") { showManualPairing = true }
                        .font(.subheadline.bold())
                        .frame(minHeight: 44)
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "wifi")
                        Text("搜索中")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundColor(MD3.tertiary)
                }
            }
            if nearby.isEmpty && pairing.pairedServers.isEmpty {
                Spacer(minLength: 0)
                VStack(spacing: 8) {
                    DiscoveryArtwork()
                        .frame(height: min(148, height * 0.26))
                    Text("暂未发现电脑")
                        .font(.headline)
                    Text("请在同一局域网的电脑上启动 WinAirAudio")
                        .font(.subheadline)
                        .foregroundColor(MD3.onSurfaceVariant)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
            } else {
                if !nearby.isEmpty {
                    Text("附近的电脑").font(.subheadline).foregroundColor(MD3.onSurfaceVariant)
                    ForEach(nearby) { server in
                        deviceRow(name: server.name, ip: server.ip, port: server.udpPort, paired: false)
                    }
                }
                if !pairing.pairedServers.isEmpty {
                    Text("已配对").font(.subheadline).foregroundColor(MD3.onSurfaceVariant)
                    ForEach(pairing.pairedServers) { server in
                        let online = discovery.servers.first { $0.ip == server.ip }
                        deviceRow(name: online?.name ?? server.name, ip: server.ip,
                                  port: online?.udpPort ?? server.udpPort, paired: true)
                    }
                }
            }
            Spacer(minLength: 0)
            Divider().background(MD3.divider)
            Toggle("自动连接已配对设备", isOn: $pairing.autoConnectPaired)
        }
        .panel(height: height)
    }

    private func deviceRow(name: String, ip: String, port: UInt16, paired: Bool) -> some View {
        let current = engine.isConnected && engine.connectedHost == ip
        let online = discovery.servers.contains { $0.ip == ip }
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(online || (current && engine.isReceiving) ? MD3.tertiary : MD3.outline)
                        .frame(width: 7, height: 7)
                    Text(name).font(.headline).lineLimit(1)
                }
                Text("\(ip):\(String(port))")
                    .font(.caption)
                    .foregroundColor(MD3.onSurfaceVariant)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
            Button(current ? "断开" : (paired ? "连接" : "配对并连接")) {
                if current {
                    engine.disconnect()
                } else {
                    pairAndConnect(name: name, ip: ip, port: port)
                }
            }
            .buttonStyle(TonalButton(
                background: current ? MD3.errorContainer : MD3.primary,
                foreground: current ? MD3.error : MD3.onPrimary
            ))
            .layoutPriority(1)
            if paired {
                Menu {
                    Button(role: .destructive) {
                        if current { engine.disconnect() }
                        pairing.unpair(ip: ip)
                    } label: {
                        Label("取消配对", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }
                .accessibilityLabel("管理 \(name)")
            }
        }
    }

    private func settings(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionHeading(title: "音频与显示", icon: "slider.horizontal.3")
            Spacer(minLength: 0)
            VStack(spacing: 10) {
                settingLabel("音量增益", icon: "speaker.wave.2", value: "\(Int((engine.volume * 100).rounded()))%")
                Slider(value: $engine.volume, in: 0...1.5, step: 0.05)
                    .accessibilityLabel("音量增益")
                    .accessibilityValue("\(Int((engine.volume * 100).rounded()))%")
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 10) {
                settingLabel("目标缓冲", icon: "timer", value: "\(Int(engine.targetLatencyMs)) ms")
                Slider(value: $engine.targetLatencyMs, in: 15...200, step: 5)
                    .accessibilityLabel("目标缓冲")
                    .accessibilityValue("\(Int(engine.targetLatencyMs)) 毫秒")
                HStack {
                    Text("低延迟")
                    Spacer()
                    Text("更稳定")
                }
                .font(.caption)
                .foregroundColor(MD3.onSurfaceVariant)
            }
            Spacer(minLength: 0)
            Divider().background(MD3.divider)
            Toggle("保持屏幕常亮", isOn: $keepScreenAwake)
        }
        .panel(height: height)
    }

    private func settingLabel(_ title: String, icon: String, value: String) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            Text(value)
                .font(.body.weight(.semibold).monospacedDigit())
                .foregroundColor(MD3.primary)
        }
    }
}

private extension View {
    func panel(height: CGFloat) -> some View {
        padding(height > 340 ? 28 : 20)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .top)
            .background(MD3.surfaceContainer, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}
