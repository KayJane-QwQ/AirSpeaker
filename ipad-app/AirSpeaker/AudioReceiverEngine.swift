import Foundation
import AVFoundation
import Network
import MediaPlayer
import UIKit

/// Receives 48kHz stereo Int16 PCM over UDP and plays via AVAudioEngine + AVAudioSourceNode.
/// Engineered for rock-solid background & lock-screen playback on iPadOS 15/16+:
/// - Uses AVAudioSession .longFormAudio policy + UIBackgroundModes audio
/// - Uses DispatchSourceTimer on a background queue for UDP keepalive (never throttled by Main RunLoop)
/// - Never spams Main Thread / SwiftUI on every UDP packet
/// - Automatically heals UDP connection & AVAudioEngine across screen lock / interruptions / route changes
final class AudioReceiverEngine: ObservableObject {
    @Published var isConnected: Bool = false
    @Published var isPaused: Bool = false
    @Published var connectedServerName: String = ""
    @Published var connectedHost: String = ""
    @Published var statusText: String = "未连接"
    @Published var bufferMs: Int = 0
    @Published var packetLossCount: Int = 0
    @Published var packetsReceived: Int = 0
    @Published var underrunCount = 0
    @Published var bufferTrimCount = 0
    @Published var recentMaxPacketGapMs: Double = 0
    @Published var actualIOBufferMs: Double = 0
    @Published var spectrumBands: [Float] = Array(repeating: 0, count: AudioSpectrumAnalyzer.bandCount)
    @Published var targetLatencyMs: Double = 30 {
        didSet { ringBuffer.configure(targetMs: targetLatencyMs, volume: isPaused ? 0 : volume) }
    }
    @Published var volume: Float = 1.0 {
        didSet { ringBuffer.configure(targetMs: targetLatencyMs, volume: isPaused ? 0 : volume) }
    }

    private let ringBuffer = AudioRingBuffer()
    private let spectrumAnalyzer = AudioSpectrumAnalyzer()
    private var audioEngine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var connection: NWConnection?
    private let netQueue = DispatchQueue(label: "airspeaker.udp", qos: .userInteractive)

    private var keepAliveSource: DispatchSourceTimer?
    private var statsTimer: Timer?
    private var spectrumTimer: Timer?
    private var isInBackground: Bool = false
    private var shouldStayConnected: Bool = false
    private var isReconnecting: Bool = false

    private var lastSeq: UInt32?
    private var rawPacketsReceived: Int = 0
    private var rawPacketLossCount: Int = 0
    private var lastPacketArrival: UInt64?
    private var intervalMaxGapMs: Double = 0
    private var activeHost: String = ""
    private var activePort: UInt16 = 5555
    private var localDeviceName: String = "iPad"

    init() {
        setupAudioSessionObservers()
        setupRemoteCommands()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func connect(host: String, port: UInt16 = 5555, serverName: String? = nil) {
        disconnect()

        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, NWEndpoint.Port(rawValue: port) != nil else {
            statusText = "无效的 IP 地址"
            return
        }

        shouldStayConnected = true
        localDeviceName = UIDevice.current.name
        activeHost = trimmed
        activePort = port
        connectedHost = trimmed
        connectedServerName = serverName?.isEmpty == false ? serverName! : trimmed
        isPaused = false
        ringBuffer.reset()
        ringBuffer.resetDiagnostics()
        ringBuffer.configure(targetMs: targetLatencyMs, volume: volume)
        underrunCount = 0
        bufferTrimCount = 0
        recentMaxPacketGapMs = 0

        netQueue.async {
            self.lastSeq = nil
            self.rawPacketsReceived = 0
            self.rawPacketLossCount = 0
            self.lastPacketArrival = nil
            self.intervalMaxGapMs = 0
        }
        packetLossCount = 0
        packetsReceived = 0

        do {
            try startAudioEngine()
        } catch {
            shouldStayConnected = false
            statusText = "音频引擎启动失败: \(error.localizedDescription)"
            return
        }

        UIApplication.shared.beginReceivingRemoteControlEvents()
        statusText = "正在连接 \(connectedServerName)..."
        isConnected = true
        updateNowPlayingInfo()

        startKeepAliveTimer()
        openUdpConnection()

        statsTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, !self.isInBackground else { return }
            let stats = self.ringBuffer.diagnostics()
            self.bufferMs = stats.bufferMs
            self.underrunCount = stats.underruns
            self.bufferTrimCount = stats.trims
            self.netQueue.async {
                let rx = self.rawPacketsReceived
                let loss = self.rawPacketLossCount
                let maxGap = self.intervalMaxGapMs
                self.intervalMaxGapMs = 0
                DispatchQueue.main.async {
                    self.packetsReceived = rx
                    self.packetLossCount = loss
                    self.recentMaxPacketGapMs = maxGap
                }
            }
        }

        spectrumTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self, !self.isInBackground else { return }
            if self.isPaused {
                self.spectrumBands = Array(repeating: 0, count: AudioSpectrumAnalyzer.bandCount)
            } else {
                self.spectrumBands = self.spectrumAnalyzer.currentBands()
            }
        }
    }

    func togglePause() {
        guard isConnected else { return }
        isPaused.toggle()
        ringBuffer.configure(targetMs: targetLatencyMs, volume: isPaused ? 0 : volume)
        if !isPaused {
            ringBuffer.reset()
            ensureAudioEngineRunning()
            netQueue.async { self.sendHelloOnNetQueue() }
        }
        updateNowPlayingInfo()
    }

    func disconnect() {
        shouldStayConnected = false
        isReconnecting = false

        keepAliveSource?.cancel()
        keepAliveSource = nil

        statsTimer?.invalidate()
        statsTimer = nil
        spectrumTimer?.invalidate()
        spectrumTimer = nil
        spectrumAnalyzer.reset()
        spectrumBands = Array(repeating: 0, count: AudioSpectrumAnalyzer.bandCount)

        netQueue.async { [weak self] in
            guard let self else { return }
            if let conn = self.connection {
                if let data = "BYE".data(using: .utf8) {
                    conn.send(content: data, completion: .idempotent)
                }
                conn.stateUpdateHandler = nil
                conn.cancel()
                self.connection = nil
            }
        }

        audioEngine?.stop()
        audioEngine = nil
        sourceNode = nil
        ringBuffer.reset()

        UIApplication.shared.endReceivingRemoteControlEvents()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil

        isConnected = false
        isPaused = false
        bufferMs = 0
        if statusText.hasPrefix("已连接") || statusText.hasPrefix("正在连接") || statusText.hasPrefix("后台重连") {
            statusText = "已断开"
        }
    }

    private func openUdpConnection() {
        netQueue.async { [weak self] in
            guard let self, self.shouldStayConnected else { return }
            guard let nwPort = NWEndpoint.Port(rawValue: self.activePort) else { return }

            if let old = self.connection {
                old.stateUpdateHandler = nil
                old.cancel()
                self.connection = nil
            }

            let params = NWParameters.udp
            params.serviceClass = .interactiveVoice
            let conn = NWConnection(host: NWEndpoint.Host(self.activeHost), port: nwPort, using: params)
            self.connection = conn
            self.lastSeq = nil
            self.lastPacketArrival = nil
            self.intervalMaxGapMs = 0

            conn.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isReconnecting = false
                    self.sendHelloOnNetQueue()
                    self.startReceiveLoop(on: conn)
                    DispatchQueue.main.async {
                        self.isConnected = true
                        self.statusText = "已连接 · \(self.connectedServerName)"
                        self.updateNowPlayingInfo()
                    }
                case .failed, .waiting:
                    if self.shouldStayConnected {
                        self.scheduleReconnect()
                    }
                default:
                    break
                }
            }

            conn.start(queue: self.netQueue)
        }
    }

    private func scheduleReconnect() {
        netQueue.async { [weak self] in
            guard let self, self.shouldStayConnected, !self.isReconnecting else { return }
            self.isReconnecting = true
            DispatchQueue.main.async {
                self.statusText = "后台重连中..."
            }
            self.netQueue.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, self.shouldStayConnected else { return }
                self.isReconnecting = false
                self.openUdpConnection()
            }
        }
    }

    private func startKeepAliveTimer() {
        keepAliveSource?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: netQueue)
        timer.schedule(deadline: .now() + 0.5, repeating: 2.0, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            guard let self, self.shouldStayConnected else { return }
            self.sendHelloOnNetQueue()
        }
        timer.resume()
        keepAliveSource = timer
    }

    private func startAudioEngine() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
        try session.setPreferredSampleRate(48000)
        try session.setPreferredIOBufferDuration(0.005)
        try session.setActive(true)
        actualIOBufferMs = session.ioBufferDuration * 1000

        let engine = AVAudioEngine()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2) else {
            throw NSError(domain: "AirSpeaker", code: -1, userInfo: [NSLocalizedDescriptionKey: "无法创建 48kHz 立体声格式"])
        }

        let buffer = ringBuffer
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  let leftPtr = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let rightPtr = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            buffer.pull(leftOut: leftPtr, rightOut: rightPtr, frameCount: Int(frameCount))
            return noErr
        }

        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try engine.start()

        self.audioEngine = engine
        self.sourceNode = node
    }

    private func ensureAudioEngineRunning() {
        guard shouldStayConnected else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try session.setActive(true)
            actualIOBufferMs = session.ioBufferDuration * 1000
            if let engine = audioEngine {
                if !engine.isRunning {
                    engine.prepare()
                    try engine.start()
                }
            } else {
                try startAudioEngine()
            }
        } catch {
            // Recreate engine from scratch if hardware configuration changed while backgrounded
            audioEngine?.stop()
            audioEngine = nil
            sourceNode = nil
            try? startAudioEngine()
        }
    }

    private func setupAudioSessionObservers() {
        let nc = NotificationCenter.default

        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            guard let self, self.shouldStayConnected,
                  let info = notification.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }

            if type == .ended {
                self.ensureAudioEngineRunning()
                self.updateNowPlayingInfo()
            }
        }

        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.ensureAudioEngineRunning()
        }

        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            self?.ensureAudioEngineRunning()
        }

        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isInBackground = true
            guard self.shouldStayConnected else { return }
            self.ensureAudioEngineRunning()
            self.updateNowPlayingInfo()
            self.netQueue.async { self.sendHelloOnNetQueue() }
        }

        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isInBackground = false
            guard self.shouldStayConnected else { return }
            self.ensureAudioEngineRunning()
            self.netQueue.async { self.sendHelloOnNetQueue() }
        }
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            guard let self, self.isConnected else { return .commandFailed }
            if self.isPaused { self.togglePause() }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            guard let self, self.isConnected else { return .commandFailed }
            if !self.isPaused { self.togglePause() }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self, self.isConnected else { return .commandFailed }
            self.togglePause()
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard isConnected else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: connectedServerName,
            MPMediaItemPropertyArtist: "AirSpeaker · Windows 低延迟无线音响",
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: isPaused ? 0.0 : 1.0
        ]
        if let image = UIImage(systemName: "hifispeaker.2.fill") {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func sendHelloOnNetQueue() {
        guard let conn = connection else { return }
        if let data = "HELLO|\(localDeviceName)".data(using: .utf8) {
            conn.send(content: data, completion: .idempotent)
        }
    }

    private func startReceiveLoop(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self, self.shouldStayConnected, self.connection === conn else { return }

            if let data, data.count > 16 {
                self.handleAudioPacket(data)
            }

            if error != nil {
                // Transient socket error on background transition -> heal connection instead of stopping
                self.scheduleReconnect()
                return
            }

            self.startReceiveLoop(on: conn)
        }
    }

    private func handleAudioPacket(_ data: Data) {
        guard (data.count - 16).isMultiple(of: 4),
              data[0] == 0x57, data[1] == 0x41, data[2] == 0x41, data[3] == 0x31 else { return }

        // Decode without assuming the UDP Data buffer is aligned for UInt32.
        let seq = UInt32(data[4]) | (UInt32(data[5]) << 8) |
            (UInt32(data[6]) << 16) | (UInt32(data[7]) << 24)
        let arrival = DispatchTime.now().uptimeNanoseconds
        if let prev = lastSeq {
            let step = Int32(bitPattern: seq &- prev)
            // Drop duplicates and briefly reordered packets rather than playing old audio.
            // After a long gap, accept a new sender sequence (e.g. Windows restarted).
            let canResync = lastPacketArrival.map { arrival - $0 > 500_000_000 } ?? false
            if step <= 0 && !canResync { return }
            if step > 1 && step <= 500 { rawPacketLossCount += Int(step - 1) }
        }
        if let previousArrival = lastPacketArrival {
            intervalMaxGapMs = max(intervalMaxGapMs, Double(arrival - previousArrival) / 1_000_000)
        }
        lastPacketArrival = arrival
        lastSeq = seq
        rawPacketsReceived += 1

        let pcmPayload = data.subdata(in: 16..<data.count)
        ringBuffer.pushPCM16(pcmPayload)
        if !isInBackground {
            spectrumAnalyzer.pushPCM16(pcmPayload)
        }
    }
}
