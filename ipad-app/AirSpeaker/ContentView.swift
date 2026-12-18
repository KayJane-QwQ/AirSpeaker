import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var engine = AudioReceiverEngine()
    @StateObject private var discovery = ServerDiscovery()
    @StateObject private var pairing = PairingStore()

    @State private var manualIP: String = ""
    @State private var hasAutoConnected = false
    @State private var showDeskMode = false
    @State private var keepScreenAwake = false

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > 720

            ZStack {
                MD3.surface.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        topAppBar

                        if isLandscape {
                            HStack(alignment: .top, spacing: 18) {
                                VStack(spacing: 16) {
                                    heroCard
                                    deskModeLauncherCard
                                    tuningCard
                                }
                                .frame(maxWidth: .infinity)

                                VStack(spacing: 16) {
                                    pairedDevicesCard
                                    discoveredDevicesCard
                                    manualConnectCard
                                }
                                .frame(maxWidth: .infinity)
                            }
                        } else {
                            VStack(spacing: 16) {
                                heroCard
                                deskModeLauncherCard
                                pairedDevicesCard
                                discoveredDevicesCard
                                tuningCard
                                manualConnectCard
                            }
                            .frame(maxWidth: 680)
                        }
                    }
                    .padding(.horizontal, isLandscape ? 28 : 20)
                    .padding(.vertical, 16)
                    .frame(maxWidth: 1240)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(isPresented: $showDeskMode) {
            DeskModeView(engine: engine, isPresented: $showDeskMode)
        }
        .onAppear {
            discovery.start()
            UIApplication.shared.isIdleTimerDisabled = keepScreenAwake
        }
        .onDisappear {
            discovery.stop()
        }
        .onChange(of: keepScreenAwake) { awake in
            UIApplication.shared.isIdleTimerDisabled = awake || showDeskMode
        }
        .onChange(of: showDeskMode) { desk in
            UIApplication.shared.isIdleTimerDisabled = keepScreenAwake || desk
        }
        .onChange(of: discovery.servers) { servers in
            guard pairing.autoConnectPaired, !hasAutoConnected, !engine.isConnected else { return }
            if let match = servers.first(where: { pairing.isPaired(ip: $0.ip) }) {
                hasAutoConnected = true
                engine.connect(host: match.ip, port: match.udpPort, serverName: match.name)
            }
        }
    }

    // MARK: - MD3 Top App Bar
    private var topAppBar: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(MD3.primaryContainer)
                    .frame(width: 44, height: 44)
                Image(systemName: "hifispeaker.2.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(MD3.primary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("AirSpeaker")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundColor(MD3.onSurface)
                Text("Wi-Fi 低延迟无线音响 · 后台保活 & 拾音灯大屏时钟")
                    .font(.caption)
                    .foregroundColor(MD3.onSurfaceVariant)
            }

            Spacer()

            Button {
                showDeskMode = true
            } label: {
                Label("拾音灯时钟", systemImage: "clock.fill")
                    .font(.caption.bold())
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(MD3.primaryContainer)
                    .foregroundColor(MD3.onPrimaryContainer)
                    .clipShape(Capsule())
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(engine.isConnected ? MD3.onTertiaryContainer : MD3.outline)
                    .frame(width: 8, height: 8)
                Text(engine.isConnected ? (engine.isPaused ? "已静音" : "播放中") : "待机")
                    .font(.caption.bold())
                    .foregroundColor(engine.isConnected ? MD3.onTertiaryContainer : MD3.onSurfaceVariant)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(engine.isConnected ? MD3.tertiaryContainer : MD3.surfaceContainerHigh)
            .clipShape(Capsule())
        }
        .padding(.vertical, 4)
    }

    // MARK: - MD3 Hero Playing Card
    private var heroCard: some View {
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(engine.isConnected ? engine.connectedServerName : "未连接 Windows 设备")
                        .font(.title3.bold())
                        .foregroundColor(MD3.onSurface)
                    Text(engine.isConnected ? "48 kHz 立体声 · 后台与息屏保活运行中" : "请从设备列表选择局域网电脑进行配对连接")
                        .font(.caption)
                        .foregroundColor(engine.isConnected ? MD3.onPrimaryContainer : MD3.onSurfaceVariant)
                }

                Spacer()

                if engine.isConnected {
                    Button {
                        engine.togglePause()
                    } label: {
                        Image(systemName: engine.isPaused ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(MD3.onPrimaryContainer)
                            .frame(width: 48, height: 48)
                            .background(MD3.secondaryContainer)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }

                    Button {
                        engine.disconnect()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(MD3.onErrorContainer)
                            .frame(width: 48, height: 48)
                            .background(MD3.errorContainer)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
            }

            // Mini live pickup spectrum bar inside hero card
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(0..<engine.spectrumBands.count, id: \.self) { idx in
                    let h = max(0.08, CGFloat(engine.spectrumBands[idx]))
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(engine.isConnected ? MD3.primary : MD3.outline.opacity(0.35))
                        .frame(maxWidth: .infinity)
                        .frame(height: 36 * h)
                        .animation(.easeOut(duration: 0.08), value: h)
                }
            }
            .frame(height: 38, alignment: .bottom)
            .padding(.horizontal, 4)

            HStack(spacing: 10) {
                md3StatBox(title: "当前缓冲", value: "\(engine.bufferMs) ms")
                md3StatBox(title: "已收数据包", value: "\(engine.packetsReceived)")
                md3StatBox(title: "丢包", value: "\(engine.packetLossCount)")
            }
            HStack(spacing: 10) {
                md3StatBox(title: "缓冲见底", value: "\(engine.underrunCount)")
                md3StatBox(title: "积压裁剪", value: "\(engine.bufferTrimCount)")
                md3StatBox(title: "到包峰值", value: String(format: "%.1f ms", engine.recentMaxPacketGapMs))
            }
            Text(String(format: "实际音频 I/O 缓冲：%.1f ms · 到包峰值每 0.5 秒刷新", engine.actualIOBufferMs))
                .font(.caption)
                .foregroundColor(MD3.onSurfaceVariant)
        }
        .md3Card(background: engine.isConnected ? MD3.primaryContainer : MD3.surfaceContainer)
    }

    // MARK: - Desk Mode Launcher Card
    private var deskModeLauncherCard: some View {
        Button {
            showDeskMode = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(MD3.primary)
                        .frame(width: 44, height: 44)
                    Image(systemName: "waveform.and.magnifyingglass")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(MD3.onPrimary)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("进入桌面大屏时钟 & 24段拾音灯")
                        .font(.subheadline.bold())
                        .foregroundColor(MD3.onSurface)
                    Text("全屏横竖自适应 · 自动保持屏幕常亮不息屏 · 4套拾音灯主题")
                        .font(.caption)
                        .foregroundColor(MD3.onSurfaceVariant)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.subheadline.bold())
                    .foregroundColor(MD3.primary)
            }
            .md3Card()
        }
        .buttonStyle(.plain)
    }

    // MARK: - Paired Devices Card
    private var pairedDevicesCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("已配对的电脑")
                    .font(.subheadline.bold())
                    .foregroundColor(MD3.primary)
                Spacer()
                Toggle("自动重连", isOn: $pairing.autoConnectPaired)
                    .labelsHidden()
                    .tint(MD3.primary)
                Text("打开自动连")
                    .font(.caption)
                    .foregroundColor(MD3.onSurfaceVariant)
            }

            if pairing.pairedServers.isEmpty {
                Text("暂无已配对设备，点击下方扫描到的 Windows 电脑即可配对。")
                    .font(.footnote)
                    .foregroundColor(MD3.onSurfaceVariant)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MD3.surfaceContainerHigh)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                ForEach(pairing.pairedServers) { server in
                    let isOnline = discovery.servers.contains { $0.ip == server.ip }
                    let isCurrent = engine.isConnected && engine.connectedHost == server.ip

                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(isOnline ? MD3.tertiaryContainer : MD3.surfaceContainer)
                                .frame(width: 40, height: 40)
                            Image(systemName: "desktopcomputer")
                                .foregroundColor(isOnline ? MD3.onTertiaryContainer : MD3.outline)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(server.name).font(.subheadline.bold()).foregroundColor(MD3.onSurface)
                                if isOnline {
                                    Text("在线")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(MD3.tertiaryContainer)
                                        .foregroundColor(MD3.onTertiaryContainer)
                                        .clipShape(Capsule())
                                }
                            }
                            Text("\(server.ip):\(server.udpPort)")
                                .font(.caption)
                                .foregroundColor(MD3.onSurfaceVariant)
                        }

                        Spacer()

                        Button(isCurrent ? "断开" : "连接") {
                            if isCurrent {
                                engine.disconnect()
                            } else {
                                engine.connect(host: server.ip, port: server.udpPort, serverName: server.name)
                            }
                        }
                        .font(.caption.bold())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(isCurrent ? MD3.errorContainer : MD3.primary)
                        .foregroundColor(isCurrent ? MD3.onErrorContainer : MD3.onPrimary)
                        .clipShape(Capsule())

                        Button {
                            pairing.unpair(ip: server.ip)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundColor(MD3.onSurfaceVariant)
                                .padding(8)
                        }
                    }
                    .padding(12)
                    .background(MD3.surfaceContainerHigh)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
        }
        .md3Card()
    }

    // MARK: - Auto-Discovered LAN Devices Card
    private var discoveredDevicesCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("局域网自动发现")
                    .font(.subheadline.bold())
                    .foregroundColor(MD3.primary)
                Spacer()
                ProgressView()
                    .tint(MD3.primary)
                    .scaleEffect(0.8)
            }

            let newServers = discovery.servers.filter { !pairing.isPaired(ip: $0.ip) }

            if newServers.isEmpty {
                Text(discovery.servers.isEmpty
                     ? "正在同一 Wi-Fi 下搜索 WinAirAudio... 请确认 Windows 端已启动并允许防火墙访问。"
                     : "局域网内在线的 Windows 电脑均已配对。")
                    .font(.footnote)
                    .foregroundColor(MD3.onSurfaceVariant)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MD3.surfaceContainerHigh)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                ForEach(newServers) { server in
                    HStack(spacing: 12) {
                        Image(systemName: "wifi.router.fill")
                            .font(.title3)
                            .foregroundColor(MD3.primary)
                            .frame(width: 38, height: 38)
                            .background(MD3.primaryContainer)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(server.name).font(.subheadline.bold()).foregroundColor(MD3.onSurface)
                            Text("\(server.ip):\(server.udpPort)").font(.caption).foregroundColor(MD3.onSurfaceVariant)
                        }

                        Spacer()

                        Button("配对并连接") {
                            pairing.pair(name: server.name, ip: server.ip, udpPort: server.udpPort)
                            engine.connect(host: server.ip, port: server.udpPort, serverName: server.name)
                        }
                        .font(.caption.bold())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(MD3.primary)
                        .foregroundColor(MD3.onPrimary)
                        .clipShape(Capsule())
                    }
                    .padding(12)
                    .background(MD3.surfaceContainerHigh)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
            }
        }
        .md3Card()
    }

    // MARK: - Tuning & Display Card
    private var tuningCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("音频与显示设置")
                .font(.subheadline.bold())
                .foregroundColor(MD3.primary)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("目标缓冲延迟").font(.subheadline).foregroundColor(MD3.onSurface)
                    Spacer()
                    Text("\(Int(engine.targetLatencyMs)) ms").font(.subheadline.bold()).foregroundColor(MD3.primary)
                }
                Slider(value: $engine.targetLatencyMs, in: 15...200, step: 5)
                    .tint(MD3.primary)
                Text("看视频/游戏建议 25~45ms；纯听歌追求极致稳定可调至 100~200ms。")
                    .font(.caption)
                    .foregroundColor(MD3.onSurfaceVariant)
            }

            Divider().background(Color.white.opacity(0.08))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("音量增益").font(.subheadline).foregroundColor(MD3.onSurface)
                    Spacer()
                    Text("\(Int(engine.volume * 100))%").font(.subheadline.bold()).foregroundColor(MD3.primary)
                }
                Slider(value: $engine.volume, in: 0...1.5, step: 0.05)
                    .tint(MD3.primary)
            }

            Divider().background(Color.white.opacity(0.08))

            Toggle(isOn: $keepScreenAwake) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("主界面保持屏幕常亮")
                        .font(.subheadline)
                        .foregroundColor(MD3.onSurface)
                    Text("开启后长时间不自动息屏（大屏时钟模式默认已开启）")
                        .font(.caption)
                        .foregroundColor(MD3.onSurfaceVariant)
                }
            }
            .tint(MD3.primary)
        }
        .md3Card()
    }

    // MARK: - Manual IP Fallback Card
    private var manualConnectCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("手动配对 IP（备用）")
                .font(.subheadline.bold())
                .foregroundColor(MD3.primary)

            HStack(spacing: 10) {
                TextField("例如 192.168.1.95", text: $manualIP)
                    .keyboardType(.decimalPad)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(MD3.surfaceContainerHigh)
                    .foregroundColor(MD3.onSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                Button("配对") {
                    let ip = manualIP.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !ip.isEmpty else { return }
                    pairing.pair(name: "Windows (\(ip))", ip: ip, udpPort: 5555)
                    engine.connect(host: ip, port: 5555, serverName: "Windows (\(ip))")
                }
                .font(.subheadline.bold())
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(MD3.secondaryContainer)
                .foregroundColor(MD3.onPrimaryContainer)
                .clipShape(Capsule())
            }
        }
        .md3Card()
    }

    private func md3StatBox(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundColor(MD3.onSurfaceVariant)
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundColor(MD3.onSurface)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
