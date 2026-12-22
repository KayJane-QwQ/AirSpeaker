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
    @Published private(set) var isReceiving = false
    @Published private(set) var micActive = false
    @Published private(set) var micMessage = ""
    @Published private(set) var micRequest: UUID?
    private var micTimer: Timer?
    private var micReplyTime: TimeInterval = 0
    private var microphone: MicrophoneStream?
    @Published var isPaused: Bool = false
    @Published var connectedServerName: String = ""
    @Published var connectedHost: String = ""
    @Published var statusText: String = "未连接"
    @Published var bufferMs: Int = 0
    @Published var packetLossCount: Int = 0
    @Published var packetsReceived: Int = 0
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
    private var lastAudioTime: TimeInterval?
    private var sessionID = UUID()
    private var rawPacketsReceived: Int = 0
    private var rawPacketLossCount: Int = 0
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
        let session = sessionID
        localDeviceName = UIDevice.current.name
        activeHost = trimmed
        activePort = port
        connectedHost = trimmed
        connectedServerName = serverName?.isEmpty == false ? serverName! : trimmed
        isPaused = false
        ringBuffer.reset()
        ringBuffer.configure(targetMs: targetLatencyMs, volume: volume)

        netQueue.async {
            self.lastSeq = nil
            self.lastAudioTime = nil
            self.rawPacketsReceived = 0
            self.rawPacketLossCount = 0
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
            self.bufferMs = self.ringBuffer.currentBufferMs()
            self.netQueue.async {
                let rx = self.rawPacketsReceived
                let loss = self.rawPacketLossCount
                let receiving = self.lastAudioTime.map { ProcessInfo.processInfo.systemUptime - $0 < 1.5 } ?? false
                DispatchQueue.main.async {
                    guard self.sessionID == session, self.isConnected else { return }
                    self.isReceiving = receiving
                    if !self.isReconnecting {
                        self.statusText = receiving ? "正在接收音频" : "等待电脑播放音频"
                    }
                    self.packetsReceived = rx
                    self.packetLossCount = loss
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
        guard isConnected, !micActive else { return }
        isPaused.toggle()
        ringBuffer.configure(targetMs: targetLatencyMs, volume: isPaused ? 0 : volume)
        if !isPaused {
            ringBuffer.reset()
            ensureAudioEngineRunning()
            netQueue.async { self.sendHelloOnNetQueue() }
        }
        updateNowPlayingInfo()
    }

    func toggleMicrophone() {
        guard isConnected, !isInBackground else { return }
        if micRequest != nil {
            stopMic()
            return
        }
        let request = UUID()
        micRequest = request
        micMessage = "正在请求麦克风权限…"
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                guard let self, self.micRequest == request else { return }
                guard granted else {
                    self.stopMic("请在系统设置中允许 AirSpeaker 使用麦克风")
                    return
                }
                self.micMessage = "正在确认电脑端的虚拟音频线…"
                self.micReplyTime = ProcessInfo.processInfo.systemUptime
                self.askForMic()
                let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                    guard let self, self.micRequest == request else { return }
                    if ProcessInfo.processInfo.systemUptime - self.micReplyTime > 3 {
                        self.stopMic("电脑未响应，请检查连接及 Windows 端版本")
                    } else {
                        self.askForMic()
                    }
                }
                self.micTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        }
    }

    private func askForMic() {
        netQueue.async { [weak self] in
            self?.connection?.send(content: Data("MIC?".utf8), completion: .idempotent)
        }
    }

    private func micReply(accepted: Bool, on conn: NWConnection) {
        guard micRequest != nil, micTimer != nil, isConnected, !isInBackground else { return }
        guard accepted else {
            stopMic("请在电脑上选择空闲的虚拟音频线")
            return
        }
        micReplyTime = ProcessInfo.processInfo.systemUptime
        guard !micActive else { return }
        audioEngine?.stop()
        audioEngine = nil
        sourceNode = nil
        micActive = true
        do {
            microphone = try MicrophoneStream(connection: conn)
            micMessage = "正在向 \(connectedServerName) 发送语音"
            updateNowPlayingInfo()
        } catch {
            stopMic("无法启动麦克风：\(error.localizedDescription)")
        }
    }

    private func stopMic(_ message: String = "") {
        micMessage = message
        guard micRequest != nil else { return }
        micRequest = nil
        micTimer?.invalidate()
        micTimer = nil
        microphone?.stop()
        microphone = nil
        netQueue.async { [weak self] in
            self?.connection?.send(content: Data("MIC!".utf8), completion: .idempotent)
        }
        guard micActive else { return }
        micActive = false
        ringBuffer.reset()
        if shouldStayConnected {
            ensureAudioEngineRunning()
            updateNowPlayingInfo()
        } else {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func disconnect() {
        sessionID = UUID()
        isReceiving = false
        shouldStayConnected = false
        stopMic()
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
        statusText = "已断开"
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

            conn.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isReconnecting = false
                    self.sendHelloOnNetQueue()
                    self.startReceiveLoop(on: conn)
                    DispatchQueue.main.async {
                        guard self.isConnected else { return }
                        self.statusText = "等待电脑播放音频"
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
                if self.micRequest != nil { self.stopMic("连接中断，麦克风已关闭") }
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
        guard shouldStayConnected, !micActive else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try session.setActive(true)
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

            if type == .began && self.micRequest != nil {
                self.stopMic("录音中断，麦克风已关闭")
            } else if type == .ended {
                self.ensureAudioEngineRunning()
                self.updateNowPlayingInfo()
            }
        }

        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.ensureAudioEngineRunning()
        }

        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
            if let self, self.micActive, let engine = note.object as? AVAudioEngine,
               self.microphone?.engine === engine, !engine.isRunning {
                self.stopMic("音频设备已变化，麦克风已关闭")
            }
            self?.ensureAudioEngineRunning()
        }

        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.isInBackground = true
            if self.micRequest != nil { self.stopMic("进入后台，麦克风已关闭") }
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
            MPNowPlayingInfoPropertyPlaybackRate: isPaused || micActive ? 0.0 : 1.0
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

            if let data, data.count == 4, data == Data("MIC+".utf8) || data == Data("MIC-".utf8) {
                DispatchQueue.main.async { [weak self] in
                    self?.micReply(accepted: data.last == 0x2B, on: conn)
                }
            } else if let data, data.count > 16 {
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
        guard data.count == 16 + 240 * 4, data.starts(with: [0x57, 0x41, 0x41, 0x31]) else { return }
        let seq = data.withUnsafeBytes {
            UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let prev = lastSeq, let lastAudioTime, now - lastAudioTime < 0.5 {
            let distance = seq &- prev
            // Ignore duplicates and late packets, including across UInt32 wrap.
            if distance == 0 || distance > UInt32.max / 2 { return }
            if distance > 1 && distance <= 500 { rawPacketLossCount += Int(distance - 1) }
        }
        lastAudioTime = now
        lastSeq = seq
        rawPacketsReceived += 1

        let pcmPayload = data.subdata(in: 16..<data.count)
        ringBuffer.pushPCM16(pcmPayload)
        if !isInBackground {
            spectrumAnalyzer.pushPCM16(pcmPayload)
        }
    }
}
