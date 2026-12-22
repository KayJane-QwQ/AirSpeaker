import AVFoundation
import Network

/// Foreground only. The microphone never goes through the local speaker mixer.
final class MicrophoneStream {
    let engine = AVAudioEngine()
    private let transport: MicTransport

    init(connection: NWConnection) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement)
        try session.setPreferredSampleRate(48_000)
        try session.setPreferredIOBufferDuration(0.01)
        try session.setActive(true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0, format.commonFormat == .pcmFormatFloat32 else {
            throw NSError(domain: "AirSpeaker", code: 2, userInfo: [NSLocalizedDescriptionKey: "没有可用的音频输入"])
        }

        let transport = MicTransport(connection: connection)
        self.transport = transport
        let encoder = MicEncoder(sampleRate: format.sampleRate)
        let stride = format.isInterleaved ? Int(format.channelCount) : 1
        let sink = AVAudioSinkNode { _, frames, buffers in
            guard let samples = buffers.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            encoder.consume(samples, frames: Int(frames), stride: stride) { transport.enqueue($0) }
            return noErr
        }
        engine.attach(sink)
        engine.connect(input, to: sink, format: format)
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.stop()
        transport.stop()
    }
}

/// Bound queued microphone audio to 40 ms. The render callback never waits for the network.
private final class MicTransport {
    private let lock = NSLock()
    private let ready = DispatchSource.makeUserDataAddSource(queue: DispatchQueue(label: "airspeaker.mic"))
    private var pool = [UInt8](repeating: 0, count: 4 * 968)
    private var read = 0
    private var count = 0

    init(connection: NWConnection) {
        ready.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            while self.count > 0 {
                let start = self.read * 968
                connection.send(content: Data(self.pool[start..<(start + 968)]), completion: .idempotent)
                self.read = (self.read + 1) % 4
                self.count -= 1
            }
        }
        ready.resume()
    }

    func enqueue(_ packet: [UInt8]) {
        guard lock.try() else { return }
        if count < 4 {
            let start = ((read + count) % 4) * 968
            pool.replaceSubrange(start..<(start + 968), with: packet)
            count += 1
        }
        lock.unlock()
        ready.add(data: 1)
    }

    func stop() {
        ready.cancel()
        lock.lock()
        count = 0
        lock.unlock()
    }
}
