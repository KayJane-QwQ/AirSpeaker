import Foundation
import AVFoundation
import Network
import MediaPlayer
import UIKit

/// Receives 48kHz stereo Int16 PCM over UDP and plays via AVAudioEngine + AVAudioSourceNode.
/// Supports background & lock-screen playback, Now Playing info, remote controls, and interruption recovery.
final class AudioReceiverEngine: ObservableObject {
    @Published var isConnected: Bool = false
    @Published var isPaused: Bool = false
    @Published var connectedServerName: String = ""
    @Published var connectedHost: String = ""
    @Published var statusText: String = "未连接"
    @Published var bufferMs: Int = 0
    @Published var packetLossCount: Int = 0
    @Published var packetsReceived: Int = 0
    @Published var targetLatencyMs: Double = 30 {
        didSet { ringBuffer.configure(targetMs: targetLatencyMs, volume: isPaused ? 0 : volume) }
    }
    @Published var volume: Float = 1.0 {
        didSet { ringBuffer.configure(targetMs: targetLatencyMs, volume: isPaused ? 0 : volume) }
    }

    private let ringBuffer = AudioRingBuffer()
    private var audioEngine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var connection: NWConnection?
    private let netQueue = DispatchQueue(label: "airspeaker.udp", qos: .userInteractive)

    private var keepAliveTimer: Timer?
    private var statsTimer: Timer?
    private var lastSeq: UInt32?
    private var lastPort: UInt16 = 5555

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
        guard !trimmed.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else {
            statusText = "无效的 IP 地址"
            return
        }

        lastPort = port
        connectedHost = trimmed
        connectedServerName = serverName?.isEmpty == false ? serverName! : trimmed
        isPaused = false
        ringBuffer.reset()
        ringBuffer.configure(targetMs: targetLatencyMs, volume: volume)
        lastSeq = nil
        packetLossCount = 0
        packetsReceived = 0

        do {
            try startAudioEngine()
        } catch {
            statusText = "音频引擎启动失败: \(error.localizedDescription)"
            return
        }

        let conn = NWConnection(host: NWEndpoint.Host(trimmed), port: nwPort, using: .udp)
        connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                guard let self else { return }
                switch state {
                case .ready:
                    self.isConnected = true
                    self.statusText = "已连接 · \(self.connectedServerName)"
                    self.sendHello()
                    self.startReceiveLoop()
                    self.updateNowPlayingInfo()
                case .failed(let err):
                    self.statusText = "连接失败: \(err.localizedDescription)"
                    self.disconnect()
                case .cancelled:
                    self.isConnected = false
                default:
                    break
                }
            }
        }

        statusText = "正在连接 \(connectedServerName)..."
        conn.start(queue: netQueue)

        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.sendHello()
        }

        statsTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.bufferMs = self.ringBuffer.currentBufferMs()
        }
    }

    func togglePause() {
        guard isConnected else { return }
        isPaused.toggle()
        ringBuffer.configure(targetMs: targetLatencyMs, volume: isPaused ? 0 : volume)
        updateNowPlayingInfo()
    }

    func disconnect() {
        keepAliveTimer?.invalidate()
        keepAliveTimer = nil
        statsTimer?.invalidate()
        statsTimer = nil

        if connection != nil {
            sendControl("BYE")
            connection?.cancel()
            connection = nil
        }

        audioEngine?.stop()
        audioEngine = nil
        sourceNode = nil
        ringBuffer.reset()

        isConnected = false
        isPaused = false
        bufferMs = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil

        if statusText.hasPrefix("已连接") || statusText.hasPrefix("正在连接") {
            statusText = "已断开"
        }
    }

    private func startAudioEngine() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [])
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
        try engine.start()

        self.audioEngine = engine
        self.sourceNode = node
    }

    private func setupAudioSessionObservers() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self, self.isConnected,
                  let info = notification.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }

            if type == .ended {
                try? AVAudioSession.sharedInstance().setActive(true)
                try? self.audioEngine?.start()
                self.updateNowPlayingInfo()
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isConnected else { return }
            if self.audioEngine?.isRunning == false {
                try? AVAudioSession.sharedInstance().setActive(true)
                try? self.audioEngine?.start()
            }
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

    private func sendHello() {
        let deviceName = UIDevice.current.name
        sendControl("HELLO|\(deviceName)")
    }

    private func sendControl(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        connection?.send(content: data, completion: .idempotent)
    }

    private func startReceiveLoop() {
        connection?.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, data.count > 16 {
                self.handleAudioPacket(data)
            }
            if error == nil, self.connection != nil {
                self.startReceiveLoop()
            }
        }
    }

    private func handleAudioPacket(_ data: Data) {
        guard data[0] == 0x57, data[1] == 0x41, data[2] == 0x41, data[3] == 0x31 else { return }

        let seq = data.subdata(in: 4..<8).withUnsafeBytes {
            UInt32(littleEndian: $0.load(as: UInt32.self))
        }

        var lost = 0
        if let prev = lastSeq, seq > prev + 1 {
            lost = Int(seq - prev - 1)
        }
        lastSeq = seq

        let pcmPayload = data.subdata(in: 16..<data.count)
        ringBuffer.pushPCM16(pcmPayload)

        DispatchQueue.main.async {
            self.packetsReceived += 1
            if lost > 0 && lost < 500 {
                self.packetLossCount += lost
            }
        }
    }
}
